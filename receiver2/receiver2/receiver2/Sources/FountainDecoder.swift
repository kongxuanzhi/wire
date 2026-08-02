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
    var ready = false

    private var sid: UInt16 = 0
    private var seen = Set<UInt32>()
    private var solved = [[UInt8]?]()
    private var byBlock = [[PFrame]]()
    private var cdf = [Double]()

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

        var idx = Set(frameIndices(k: k, cdf: cdf, sid: sid, seq: seq))
        var data = payload
        for b in idx where solved[b] != nil { xor(&data, solved[b]!); idx.remove(b) }
        guard !idx.isEmpty else { return false }
        if idx.count == 1 { peel(idx.first!, data); return true }
        let pf = PFrame(idx, data)
        for b in idx { byBlock[b].append(pf) }
        return true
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
        cdf = solitonCdf(k); ready = true
    }
}

private func xor(_ a: inout [UInt8], _ b: [UInt8]) {
    for i in 0..<a.count { a[i] ^= b[i] }
}
