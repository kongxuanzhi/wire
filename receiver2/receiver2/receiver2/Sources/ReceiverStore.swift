import Combine
import Foundation

// MARK: - Payload (帧格式，与 Python 发送端一致)

let MAGIC_LT: UInt8 = 0xA3
let HEADER_LEN = 19

struct Payload {
    let sessionId: UInt16; let seq: UInt32; let k: Int; let blockLen: Int
    let totalLen: Int; let fileHash4: UInt32; let data: Data

    init(fromFrame f: Data) throws {
        guard f.count >= HEADER_LEN, f[0] == MAGIC_LT else { throw PayloadError.invalid }
        sessionId = f.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 1, as: UInt16.self).bigEndian }
        seq       = f.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 3, as: UInt32.self).bigEndian }
        k         = Int(f.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 7, as: UInt16.self).bigEndian })
        blockLen  = Int(f.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 9, as: UInt16.self).bigEndian })
        totalLen  = Int(f.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 11, as: UInt32.self).bigEndian })
        fileHash4 = f.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 15, as: UInt32.self).bigEndian }
        data = f.subdata(in: HEADER_LEN..<f.count)
    }
}
enum PayloadError: Error { case invalid }

// MARK: - ReceiverStore

final class ReceiverStore: ObservableObject {
    let decoder = LTDecoder()
    @Published var restoredFiles = [String: Data]()
    @Published var hint = ""

    private var metaURL: URL?
    private var symURL: URL?
    private var buf = Data()
    private var bufCount = 0

    init() {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("aircache2")
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        metaURL = base.appendingPathComponent("meta.json")
        symURL  = base.appendingPathComponent("symbols.bin")
    }

    var k: Int { decoder.k }
    var rank: Int { decoder.solvedCount }
    var progress: Double { decoder.isComplete ? 1 : (k > 0 ? Double(rank) / Double(k) : 0) }
    var isComplete: Bool { decoder.isComplete }

    func add(_ p: Payload) -> Bool {
        let first = !decoder.ready
        let before = decoder.solvedCount
        decoder.addFrame(seq: p.seq, kk: p.k, blen: p.blockLen, sid: p.sessionId, tlen: p.totalLen, payload: Array(p.data))
        let inc = decoder.solvedCount > before || first

        if first, let m = metaURL {
            let meta: [String: Any] = ["k": p.k, "blockLen": p.blockLen, "sessionId": Int(p.sessionId), "totalLen": p.totalLen]
            try? JSONSerialization.data(withJSONObject: meta).write(to: m)
        }

        if inc || (first && decoder.solvedCount > 0) {
            var h = Data(); h.append(u16be: p.sessionId); h.append(u32be: p.seq)
            h.append(u16be: UInt16(p.k)); h.append(u16be: UInt16(p.blockLen))
            h.append(u32be: UInt32(p.totalLen))
            buf.append(h); buf.append(p.data); bufCount += 1
            if bufCount >= 200 { flush() }
        }
        return inc
    }

    func flush() {
        guard !buf.isEmpty, let s = symURL else { return }
        if let fh = try? FileHandle(forWritingTo: s) {
            _ = try? fh.seekToEnd(); _ = try? fh.write(contentsOf: buf); _ = try? fh.close()
        } else { try? buf.write(to: s) }
        buf.removeAll(); bufCount = 0
    }

    func finalize() throws -> [String: Data] {
        flush()
        let tarGz = Data(decoder.assemble())
        let tar = try CryptoService.gunzip(tarGz)
        let files = CryptoService.untar(tar)
        restoredFiles = files
        return files
    }

    func clear() {
        decoder.reset()
        buf.removeAll(); bufCount = 0
        if let base = metaURL?.deletingLastPathComponent() {
            try? FileManager.default.removeItem(at: base)
            try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        }
        restoredFiles.removeAll(); hint = ""
    }
}

private extension Data {
    mutating func append(u16be v: UInt16) { var b = v.bigEndian; append(Data(bytes: &b, count: 2)) }
    mutating func append(u32be v: UInt32) { var b = v.bigEndian; append(Data(bytes: &b, count: 4)) }
}
