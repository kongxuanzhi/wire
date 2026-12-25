import Foundation

// LT fountain decoder — matches Python qr_sender / qr_window bit-for-bit

private let SOLITON_C = 1.0, SOLITON_D = 0.5, LN2 = 0.6931471805599453

private func dlog(_ x: Double) -> Double {
    var e = 0.0, m = x
    while m >= 1.5 { m /= 2; e += 1 }
    while m < 0.75 { m *= 2; e -= 1 }
    let z = (m - 1) / (m + 1), z2 = z * z
    var t = z, s = 0.0
    for n in stride(from: 1, through: 21, by: 2) { s += t / Double(n); t *= z2 }
    return e * LN2 + 2 * s
}

private struct RNG { var s: UInt32
    init(_ seed: UInt32) { s = seed }
    mutating func next() -> UInt32 {
        s = s &+ 0x9E3779B9
        var t = s ^ (s >> 16)
        t = t &* 0x21F0AAAD; t ^= t >> 15
        t = t &* 0x735A2D97; t ^= t >> 15
        return t
    }
}

private func fseed(_ sid: UInt16, _ seq: UInt32) -> UInt32 {
    var h = (UInt32(sid + 1) &* 0x9E3779B1) ^ (seq &+ 0x85EBCA6B)
    h = ((h ^ (h >> 13)) &* 0xC2B2AE35)
    return h ^ (h >> 16)
}

private func solitonCdf(_ k: Int) -> [Double] {
    guard k > 1 else { return [1] }
    let rr = SOLITON_C * dlog(Double(k) / SOLITON_D) * sqrt(Double(k))
    let r = max(1, rr), spike = min(k, Int(ceil(Double(k) / r)))
    var c = [Double](repeating: 0, count: k), total = 0.0
    for d in 1...k {
        total += (d == 1 ? 1/Double(k) : 1/(Double(d)*Double(d-1)))
        if d < spike     { total += r / (Double(d) * Double(k)) }
        else if d == spike { total += r * max(0, dlog(r/SOLITON_D)) / Double(k) }
        c[d-1] = total
    }
    for i in 0..<k { c[i] /= total }; c[k-1] = 1; return c
}

func frameIndices(k: Int, cdf: [Double], sid: UInt16, seq: UInt32) -> [Int] {
    let si = Int(seq)
    if si < k        { return [si] }
    if si < 2 * k    { return [si - k] }
    var rng = RNG(fseed(sid, seq))
    let u = Double(rng.next()) * pow(2, -32)
    var lo = 0, hi = k - 1
    while lo < hi { let m = (lo+hi)>>1; cdf[m] >= u ? (hi=m) : (lo=m+1) }
    let d = min(k, lo + 1)
    if d > (k>>3) {
        var s = Array(0..<k); var o = [Int]()
        for i in 0..<d {
            let j = i + Int(rng.next()) % (k - i)
            s.swapAt(i, j); o.append(s[i])
        }
        return o
    }
    var seen = Set<Int>()
    while seen.count < d { seen.insert(Int(rng.next()) % k) }
    return Array(seen)
}

// --- Decoder ---

private class PFrame { var idx: Set<Int>; var data: [UInt8]; init(_ i: Set<Int>, _ d: [UInt8]) { idx = i; data = d } }

final class LTDecoder {
    private(set) var k = 0, blockLen = 0, totalLen = 0, solvedCount = 0
    private(set) var framesNew = 0, framesDup = 0
    /// 高斯消元是否启用过成功解出（调试/展示用）
    private(set) var geSolved = false
    var ready = false

    private var sid: UInt16 = 0
    private var seen = Set<UInt32>()
    private var solved = [[UInt8]?]()
    private var byBlock = [[PFrame]]()
    private var cdf = [Double]()

    // 高斯消元兜底：保存所有已收帧的原始 (未知块索引, 载荷)，剥离解码卡住时用 GF(2) 消元
    private var rawFrames = [(idx: [Int], data: [UInt8])]()
    private var stallCount = 0

    var isComplete: Bool { ready && solvedCount >= k }

    /// 返回尚未解出的源块索引（用于定向补传）。
    var missingIndices: [Int] {
        guard ready else { return [] }
        return (0..<k).filter { solved[$0] == nil }
    }

    func addFrame(seq: UInt32, kk: Int, blen: Int, sid ss: UInt16, tlen: Int, payload: [UInt8]) -> Bool {
        if !ready || ss != sid { reset(kk, blen, ss, tlen) }
        guard kk == k, blen == blockLen, tlen == totalLen else { return false }
        if seen.contains(seq) { framesDup += 1; return false }
        seen.insert(seq); framesNew += 1
        guard !isComplete else { return false }

        let origIdx = frameIndices(k: k, cdf: cdf, sid: sid, seq: seq)
        var idx = Set(origIdx)
        var data = payload
        for b in idx where solved[b] != nil { xor(&data, solved[b]!); idx.remove(b) }
        // 留存原始方程供高斯消元兜底（每帧只留一份）
        rawFrames.append((origIdx, payload))
        guard !idx.isEmpty else { return false }
        let before = solvedCount
        if idx.count == 1 {
            peel(idx.first!, data)
        } else {
            let pf = PFrame(idx, data)
            for b in idx { byBlock[b].append(pf) }
        }
        if solvedCount > before {
            stallCount = 0
        } else {
            // 剥离没有推进：连续卡住时尝试高斯消元兜底
            stallCount += 1
            if stallCount >= 8 && (stallCount % 2 == 0 || remainingCount <= 48) {
                attemptGaussian()
            }
        }
        return true
    }

    private var remainingCount: Int { max(0, k - solvedCount) }

    /// GF(2) 高斯消元兜底：把所有已收帧看作「未知块」上的线性方程组，
    /// 若秩达到未知块数则回代解出全部剩余块。剥离解码卡住时调用。
    private func attemptGaussian() {
        guard !isComplete else { return }
        let unsolved = (0..<k).filter { solved[$0] == nil }
        let u = unsolved.count
        guard u > 0, rawFrames.count >= u else { return }

        var colOf = [Int](repeating: -1, count: k)
        for (i, b) in unsolved.enumerated() { colOf[b] = i }
        let words = (u + 63) / 64

        var pivotRow = [Int](repeating: -1, count: u)   // 列 -> basis 行号
        var basisMask = [[UInt64]]()
        var basisData = [[UInt8]]()
        var rank = 0

        for (origIdx, payload) in rawFrames {
            var data = payload
            for b in origIdx { if let sb = solved[b] { xor(&data, sb) } }
            var mask = [UInt64](repeating: 0, count: words)
            var any = false
            for b in origIdx where solved[b] == nil {
                let c = colOf[b]
                if c >= 0 { mask[c >> 6] |= (1 << UInt64(c & 63)); any = true }
            }
            if !any { continue }
            while true {
                var p = -1
                for w in 0..<words where mask[w] != 0 {
                    p = (w << 6) + mask[w].trailingZeroBitCount
                    break
                }
                if p < 0 { break }
                if pivotRow[p] >= 0 {
                    let r = pivotRow[p]
                    for w in 0..<words { mask[w] ^= basisMask[r][w] }
                    xor(&data, basisData[r])
                } else {
                    pivotRow[p] = rank
                    basisMask.append(mask)
                    basisData.append(data)
                    rank += 1
                    break
                }
            }
            if rank == u { break }
        }
        guard rank == u else { return }

        // 回代：basis 行已按最低位主元消元，每行其余位都 > 主元，从高到低求解
        var sol = [[UInt8]?](repeating: nil, count: u)
        for p in stride(from: u - 1, through: 0, by: -1) {
            let r = pivotRow[p]
            guard r >= 0 else { continue }
            var val = basisData[r]
            let mask = basisMask[r]
            for w in 0..<words {
                var m = mask[w]
                while m != 0 {
                    let bit = (w << 6) + m.trailingZeroBitCount
                    m &= m &- 1
                    if bit != p, bit < u, let sb = sol[bit] { xor(&val, sb) }
                }
            }
            sol[p] = val
        }
        // 写回解码器状态
        var all = true
        for (i, b) in unsolved.enumerated() {
            if let blk = sol[i] {
                if solved[b] == nil { solved[b] = blk; solvedCount += 1 }
            } else { all = false }
        }
        if all {
            geSolved = true
            stallCount = 0
        }
    }

    private func peel(_ b0: Int, _ w0: [UInt8]) {
        var q = [(b0, w0)]
        while !q.isEmpty {
            let (b, w) = q.removeFirst()
            guard solved[b] == nil else { continue }
            solved[b] = w; solvedCount += 1
            for pf in byBlock[b] where pf.idx.contains(b) {
                xor(&pf.data, w); pf.idx.remove(b)
                if pf.idx.count == 1, solved[pf.idx.first!] == nil { q.append((pf.idx.first!, pf.data)) }
            }
        }
    }

    func assemble() -> [UInt8] {
        var out = [UInt8](repeating: 0, count: totalLen)
        for b in 0..<k {
            let s = b * blockLen, l = min(blockLen, totalLen - s)
            if l > 0, let blk = solved[b] { out[s..<s+l] = blk[0..<l] }
        }
        return out
    }

    func reset(_ kk: Int = 0, _ blen: Int = 0, _ ss: UInt16 = 0, _ tlen: Int = 0) {
        k = kk; blockLen = blen; sid = ss; totalLen = tlen; solvedCount = 0; framesNew = 0; framesDup = 0
        seen.removeAll(); solved = [[UInt8]?](repeating: nil, count: k); byBlock = (0..<k).map { _ in [] }
        rawFrames.removeAll(); stallCount = 0; geSolved = false
        cdf = solitonCdf(k); ready = true
    }
}

private func xor(_ a: inout [UInt8], _ b: [UInt8]) {
    for i in 0..<a.count { a[i] ^= b[i] }
}
