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

    /// 还原文件落盘目录（可在「文件」App → 我的 iPhone → receiver2 → 导出 中直接看到）
    private var exportDir: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("导出", isDirectory: true)
    }

    init() {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("aircache2")
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        metaURL = base.appendingPathComponent("meta.json")
        symURL  = base.appendingPathComponent("symbols.bin")
        loadPersisted()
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
        _ = persistFiles(files)   // 接收完成立即落盘，App 重启后仍可导出
        return files
    }

    /// 把还原的文件按原目录结构写入 Documents/导出/，返回文件 URL 列表。
    @discardableResult
    func persistFiles(_ files: [String: Data]) -> [URL] {
        let fm = FileManager.default
        try? fm.createDirectory(at: exportDir, withIntermediateDirectories: true)
        var urls: [URL] = []
        for (name, data) in files.sorted(by: { $0.key < $1.key }) {
            let clean = name.replacingOccurrences(of: "^\\./", with: "", options: .regularExpression)
            guard !clean.isEmpty else { continue }
            let dest = exportDir.appendingPathComponent(clean)
            try? fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            do { try data.write(to: dest); urls.append(dest) } catch { }
        }
        return urls
    }

    /// 从 Documents/导出/ 读回已落盘的文件，供 App 重启后显示与导出。
    func loadPersisted() {
        let fm = FileManager.default
        guard let e = fm.enumerator(at: exportDir, includingPropertiesForKeys: [.isRegularFileKey]) else { return }
        var out = [String: Data]()
        for case let url as URL in e {
            guard let vals = try? url.resourceValues(forKeys: [.isRegularFileKey]), vals.isRegularFile == true else { continue }
            let rel = String(url.path.dropFirst(exportDir.path.count + 1))
            if let d = try? Data(contentsOf: url), !rel.isEmpty { out[rel] = d }
        }
        if !out.isEmpty { restoredFiles = out }
    }

    /// 已落盘文件的 URL（用于系统分享面板）。
    func exportedURLs() -> [URL] {
        let fm = FileManager.default
        guard let e = fm.enumerator(at: exportDir, includingPropertiesForKeys: [.isRegularFileKey]) else { return [] }
        var urls: [URL] = []
        for case let url as URL in e {
            guard let vals = try? url.resourceValues(forKeys: [.isRegularFileKey]), vals.isRegularFile == true else { continue }
            urls.append(url)
        }
        return urls.sorted { $0.lastPathComponent < $1.lastPathComponent }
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
