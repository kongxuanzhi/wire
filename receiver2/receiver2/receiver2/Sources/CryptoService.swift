import Compression
import Foundation

// AES-CBC / MD5 via CommonCrypto (BridgingHeader.h: #import <CommonCrypto/CommonCrypto.h>)

enum CryptoService {
    static func decryptFrame(_ ciphertext: Data, key: String, iv: String) throws -> Data {
        let k = Array(key.utf8), i = Array(iv.utf8)
        guard k.count == 32 else { throw CryptoError.badKey }
        guard i.count == 16 else { throw CryptoError.badIV }

        var out = [UInt8](repeating: 0, count: ciphertext.count + 16)
        var moved: Int32 = 0
        let ok = k.withUnsafeBytes { kp in
            i.withUnsafeBytes { ip in
                ciphertext.withUnsafeBytes { cp in
                    aes_cbc_decrypt(
                        kp.baseAddress!.assumingMemoryBound(to: UInt8.self), Int32(k.count),
                        ip.baseAddress!.assumingMemoryBound(to: UInt8.self),
                        cp.baseAddress!.assumingMemoryBound(to: UInt8.self), Int32(ciphertext.count),
                        &out, Int32(out.count), &moved)
                }
            }
        }
        guard ok == 0 else { throw CryptoError.decryptFailed }
        return Data(out.prefix(Int(moved)))
    }

    static func md5(_ data: Data) -> String {
        var d = [UInt8](repeating: 0, count: 16)
        data.withUnsafeBytes { p in _ = md5Hash(p.baseAddress!, Int32(data.count), &d) }
        return d.map { String(format: "%02x", $0) }.joined()
    }

    /// 解压发送端 Python tarfile 生成的 gzip(.tar.gz)。
    /// 注意：`NSData.decompressed(using: .zlib)` 只能解 zlib 流，直接喂 gzip 会报 5377；
    /// 这里按 RFC 1952 去掉 gzip 头尾，再用 Compression 框架的 COMPRESSION_ZLIB 解 raw deflate。
    static func gunzip(_ data: Data) throws -> Data {
        let bytes = [UInt8](data)
        guard bytes.count >= 18, bytes[0] == 0x1f, bytes[1] == 0x8b, bytes[2] == 0x08 else {
            // 兼容纯 zlib 流输入
            return try (data as NSData).decompressed(using: .zlib) as Data
        }
        var o = 10   // 固定 10 字节头
        let flg = bytes[3]
        if flg & 0x04 != 0 {   // FEXTRA
            guard o + 2 <= bytes.count else { throw CryptoError.gunzipFailed }
            let xlen = Int(bytes[o]) | (Int(bytes[o + 1]) << 8)
            o += 2 + xlen
        }
        if flg & 0x08 != 0 {   // FNAME
            while o < bytes.count, bytes[o] != 0 { o += 1 }
            o += 1
        }
        if flg & 0x10 != 0 {   // FCOMMENT
            while o < bytes.count, bytes[o] != 0 { o += 1 }
            o += 1
        }
        if flg & 0x02 != 0 { o += 2 }   // FHCRC
        guard o < bytes.count - 8 else { throw CryptoError.gunzipFailed }
        let raw = Array(bytes[o..<(bytes.count - 8)])   // 去掉 8 字节 CRC32 + ISIZE
        guard let out = inflateRaw(raw) else { throw CryptoError.gunzipFailed }
        return Data(out)
    }

    /// Compression 框架解 raw deflate（COMPRESSION_ZLIB 在流式 API 下按 raw deflate 处理）。
    private static func inflateRaw(_ input: [UInt8]) -> [UInt8]? {
        let stp = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { stp.deallocate() }
        guard compression_stream_init(stp, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else { return nil }
        defer { compression_stream_destroy(stp) }
        let chunk = 64 * 1024
        let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: chunk)
        defer { buf.deallocate() }
        var out = [UInt8]()
        var ok = false
        input.withUnsafeBufferPointer { sp in
            guard let base = sp.baseAddress else { ok = input.isEmpty; return }
            stp.pointee.src_ptr = base
            stp.pointee.src_size = sp.count
            while true {
                stp.pointee.dst_ptr = buf
                stp.pointee.dst_size = chunk
                let s = compression_stream_process(stp, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                let produced = chunk - stp.pointee.dst_size
                if produced > 0 { out.append(contentsOf: UnsafeBufferPointer(start: buf, count: produced)) }
                if s == COMPRESSION_STATUS_END { ok = true; break }
                if s != COMPRESSION_STATUS_OK { break }
                if stp.pointee.src_size == 0 && produced == 0 { break }
            }
        }
        return ok ? out : nil
    }

    /// 从 CIQRCodeDescriptor.errorCorrectedPayload 提取纯数据字节。
    /// QR byte mode: [4bit mode][8/16bit count][N bytes data][terminator][padding]
    static func extractQRData(_ payload: Data, version: Int) -> Data? {
        guard payload.count > 2 else { return nil }
        let countBits = version <= 9 ? 8 : 16
        let headerBits = 4 + countBits
        let headerBytes = (headerBits + 7) / 8
        guard payload.count > headerBytes else { return nil }
        var count = 0, bitPos = 4
        for _ in 0..<countBits {
            let bi = bitPos / 8, bj = 7 - (bitPos % 8)
            count = (count << 1) | (Int(payload[bi]) >> bj & 1)
            bitPos += 1
        }
        guard count > 0, headerBytes + count <= payload.count else { return nil }
        var result = Data(), dp = headerBits
        for _ in 0..<count {
            var byte: UInt8 = 0
            for _ in 0..<8 {
                let bi = dp / 8, bj = 7 - (dp % 8)
                byte = (byte << 1) | (payload[bi] >> bj & 1)
                dp += 1
            }
            result.append(byte)
        }
        return result
    }

    static func untar(_ data: Data) -> [String: Data] {
        var r = [String: Data]()
        var off = 0; let bs = 512
        while off + bs <= data.count {
            let h = data.subdata(in: off..<off + bs)
            if h.allSatisfy({ $0 == 0 }) {
                let n = off + bs
                if n + bs <= data.count, data.subdata(in: n..<n + bs).allSatisfy({ $0 == 0 }) { break }
            }
            guard let ne = h[0..<100].firstIndex(of: 0),
                  let nm = String(data: h[0..<ne], encoding: .utf8) else { break }
            let sf = h[124..<136]
            guard let se = sf.firstIndex(of: 0),
                  let ss = String(data: h[124..<se], encoding: .ascii),
                  let sz = Int(ss.trimmingCharacters(in: .whitespaces), radix: 8) else { break }
            let pad = ((sz + bs - 1) / bs) * bs
            if h[156] == 0 || h[156] == 0x30 {
                let fd = sz > 0 ? data.subdata(in: off + bs..<off + bs + sz) : Data()
                r[nm.replacingOccurrences(of: "^\\./", with: "", options: .regularExpression)] = fd
            }
            off += bs + (sz > 0 ? pad : 0)
        }
        return r
    }
}

enum CryptoError: Error { case badKey, badIV, decryptFailed, gunzipFailed }

// MARK: - CommonCrypto bridge

@_silgen_name("CC_MD5")
private func md5Hash(
    _ data: UnsafeRawPointer, _ len: Int32,
    _ out: UnsafeMutablePointer<UInt8>
) -> UnsafeMutablePointer<UInt8>?
