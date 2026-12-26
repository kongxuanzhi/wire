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

// MARK: - 历史接收记录

struct ReceivedFileInfo: Codable, Hashable, Identifiable {
    var id: String { name }
    let name: String
    let size: Int
}

struct ReceiveRecord: Codable, Hashable, Identifiable {
    let id: UUID
    let date: Date
    let folder: String              // 相对 Documents 的子文件夹名
    let files: [ReceivedFileInfo]

    var totalSize: Int { files.reduce(0) { $0 + $1.size } }
}

// MARK: - ReceiverStore

final class ReceiverStore: ObservableObject {
    let decoder = LTDecoder()
    @Published var restoredFiles = [String: Data]()
    @Published var history = [ReceiveRecord]()
    @Published var hint = ""

    private var metaURL: URL?
    private var symURL: URL?
    private var historyURL: URL
    private var buf = Data()
    private var bufCount = 0

    /// 接收文件按次保存到 Documents/接收_<时间>/（「文件」App → 我的 iPhone → receiver2 可见）
    private var exportDir: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    init() {
        // 解码分片缓存放 Application Support（不暴露给「文件」App，避免和接收文件混在一起）
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("aircache2", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        metaURL = base.appendingPathComponent("meta.json")
        symURL  = base.appendingPathComponent("symbols.bin")

        // 历史记录元数据单独存放，不受「清空解码缓存」影响
        let metaDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("receiver2", isDirectory: true)
        try? FileManager.default.createDirectory(at: metaDir, withIntermediateDirectories: true)
        historyURL = metaDir.appendingPathComponent("history.json")

        // 清理旧版本留在 Documents 里的解码缓存，避免出现在「文件」App
        let oldCache = exportDir.appendingPathComponent("aircache2", isDirectory: true)
        try? FileManager.default.removeItem(at: oldCache)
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
        _ = persistFiles(files)   // 接收完成立即按次建文件夹落盘，并写入历史记录
        return files
    }

    /// 把还原的文件写入 Documents/接收_<时间>/ 子目录，并追加一条历史记录。
    @discardableResult
    func persistFiles(_ files: [String: Data]) -> ReceiveRecord? {
        let fm = FileManager.default
        let dir = makeUniqueFolder()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var infos: [ReceivedFileInfo] = []
        for (name, data) in files.sorted(by: { $0.key < $1.key }) {
            let clean = name.replacingOccurrences(of: "^\\./", with: "", options: .regularExpression)
            guard !clean.isEmpty, !clean.contains("..") else { continue }
            let dest = dir.appendingPathComponent(clean)
            try? fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            if (try? data.write(to: dest)) != nil {
                infos.append(ReceivedFileInfo(name: clean, size: data.count))
            }
        }
        let rec = ReceiveRecord(id: UUID(), date: Date(), folder: dir.lastPathComponent, files: infos)
        // persistFiles 在后台队列调用，@Published history 与 history.json 必须回到主线程更新
        DispatchQueue.main.async {
            self.history.insert(rec, at: 0)
            if self.history.count > 100 { self.history = Array(self.history.prefix(100)) }
            self.saveHistory()
        }
        return rec
    }

    /// 某条历史记录对应的磁盘文件夹 URL。
    func folderURL(for record: ReceiveRecord) -> URL {
        exportDir.appendingPathComponent(record.folder, isDirectory: true)
    }

    /// 删除一条历史记录及对应文件夹。
    func deleteRecord(_ record: ReceiveRecord) {
        try? FileManager.default.removeItem(at: folderURL(for: record))
        history.removeAll { $0.id == record.id }
        saveHistory()
        if let first = history.first { restoredFiles = readFiles(folder: first.folder) } else { restoredFiles = [:] }
    }

    /// 从历史记录与磁盘恢复（App 重启后仍可看到历史与最近一次结果）。
    func loadPersisted() {
        loadHistory()
        if history.isEmpty { migrateLegacyDocuments() }
        if let first = history.first { restoredFiles = readFiles(folder: first.folder) }
    }

    private func makeUniqueFolder() -> URL {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let stamp = df.string(from: Date())
        var name = "接收_\(stamp)"
        var dir = exportDir.appendingPathComponent(name, isDirectory: true)
        var n = 2
        while FileManager.default.fileExists(atPath: dir.path) {
            name = "接收_\(stamp)_\(n)"
            dir = exportDir.appendingPathComponent(name, isDirectory: true)
            n += 1
        }
        return dir
    }

    private func readFiles(folder: String) -> [String: Data] {
        let fm = FileManager.default
        let dir = exportDir.appendingPathComponent(folder, isDirectory: true)
        guard let e = fm.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey]) else { return [:] }
        var out = [String: Data]()
        let prefix = dir.path.count + 1
        for case let url as URL in e {
            guard let vals = try? url.resourceValues(forKeys: [.isRegularFileKey]), vals.isRegularFile == true else { continue }
            let rel = String(url.path.dropFirst(prefix))
            if let d = try? Data(contentsOf: url), !rel.isEmpty { out[rel] = d }
        }
        return out
    }

    private func loadHistory() {
        guard let d = try? Data(contentsOf: historyURL),
              let list = try? JSONDecoder().decode([ReceiveRecord].self, from: d) else { return }
        history = list
    }

    private func saveHistory() {
        if let d = try? JSONEncoder().encode(history) { try? d.write(to: historyURL, options: .atomic) }
    }

    /// 旧版本把接收文件直接写在 Documents 根目录，这里把它们收进一个历史文件夹，统一走历史记录。
    private func migrateLegacyDocuments() {
        let fm = FileManager.default
        let items = (try? fm.contentsOfDirectory(at: exportDir, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])) ?? []
        guard !items.isEmpty else { return }
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let dir = exportDir.appendingPathComponent("接收_历史_\(df.string(from: Date()))", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var latest = Date.distantPast
        let prefix = dir.path.count + 1
        for item in items {
            let dest = dir.appendingPathComponent(item.lastPathComponent)
            if (try? fm.moveItem(at: item, to: dest)) == nil {
                // 移动失败保留原位置，不丢文件
                continue
            }
            let mod = (try? dest.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
            if mod > latest { latest = mod }
        }
        if latest == .distantPast { latest = Date() }
        var infos: [ReceivedFileInfo] = []
        if let e = fm.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) {
            for case let url as URL in e {
                guard let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), vals.isRegularFile == true else { continue }
                let rel = String(url.path.dropFirst(prefix))
                infos.append(ReceivedFileInfo(name: rel, size: vals.fileSize ?? 0))
            }
        }
        let rec = ReceiveRecord(id: UUID(), date: latest, folder: dir.lastPathComponent, files: infos.sorted { $0.name < $1.name })
        history = [rec]
        saveHistory()
    }

    func clear() {
        decoder.reset()
        buf.removeAll(); bufCount = 0
        if let base = metaURL?.deletingLastPathComponent() {
            try? FileManager.default.removeItem(at: base)
            try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        }
        // 只清解码缓存；已保存到 Documents 的接收文件与文件列表保留
        hint = ""
    }
}

private extension Data {
    mutating func append(u16be v: UInt16) { var b = v.bigEndian; append(Data(bytes: &b, count: 2)) }
    mutating func append(u32be v: UInt32) { var b = v.bigEndian; append(Data(bytes: &b, count: 4)) }
}
