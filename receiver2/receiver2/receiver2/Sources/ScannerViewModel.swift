import AVFoundation
import Combine
import SwiftUI

final class ScannerViewModel: NSObject, ObservableObject, AVCaptureMetadataOutputObjectsDelegate {
    @Published var isScanning = false
    @Published var fps: Double = 0
    @Published var elapsed: Double = 0
    @Published var rateKBs: Double = 0
    @Published var frameCount = 0
    @Published var error: String?
    let store = ReceiverStore()

    let session = AVCaptureSession()
    var seenSeqs = Set<UInt32>()
    private var lastFps = Date(), fpsCnt = 0, startTime: Date?
    private let dq = DispatchQueue(label: "cam")

    func requestAndStart() {
        // 确保默认密钥已写入 UserDefaults
        if UserDefaults.standard.string(forKey: "qr_key")?.count != 32 {
            UserDefaults.standard.set("0123456789abcdef0123456789abcdef", forKey: "qr_key")
        }
        if UserDefaults.standard.string(forKey: "qr_iv")?.count != 16 {
            UserDefaults.standard.set("abcdef9876543210", forKey: "qr_iv")
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            dq.async { self.boot() }
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { ok in
                if ok { self.dq.async { self.boot() } }
                else { DispatchQueue.main.async { self.error = "需要相机权限" } }
            }
        default:
            error = "请在系统设置中允许相机权限"
        }
    }

    func stop() {
        dq.async { self.session.stopRunning() }
        DispatchQueue.main.async { self.isScanning = false }
    }

    private func boot() {
        guard let d = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let i = try? AVCaptureDeviceInput(device: d) else {
            DispatchQueue.main.async { self.error = "无法访问摄像头" }; return
        }
        session.beginConfiguration()
        session.sessionPreset = .high
        guard session.canAddInput(i) else { session.commitConfiguration(); return }
        session.addInput(i)
        let o = AVCaptureMetadataOutput()
        guard session.canAddOutput(o) else { session.commitConfiguration(); return }
        session.addOutput(o)
        o.setMetadataObjectsDelegate(self, queue: dq)
        o.metadataObjectTypes = [.qr]
        session.commitConfiguration()

        DispatchQueue.main.async {
            self.startTime = Date(); self.lastFps = Date()
            self.seenSeqs.removeAll(); self.store.clear()
            self.error = nil
        }
        session.startRunning()
        DispatchQueue.main.async { self.isScanning = true }
    }

    func metadataOutput(_: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from: AVCaptureConnection) {
        var k = UserDefaults.standard.string(forKey: "qr_key") ?? ""
        var v = UserDefaults.standard.string(forKey: "qr_iv") ?? ""
        // fallback to defaults if not saved yet
        if k.count != 32 { k = "0123456789abcdef0123456789abcdef" }
        if v.count != 16 { v = "abcdef9876543210" }
        var dbg = "detect:\(objects.count) k=\(k.prefix(4)).. iv=\(v.prefix(4)).."
        guard k.count == 32, v.count == 16 else { DispatchQueue.main.async { self.error = "KEY/IV error" }; return }
        for obj in objects {
            guard let m = obj as? AVMetadataMachineReadableCodeObject, m.type == .qr,
                  let b64 = m.stringValue,
                  let ct = Data(base64Encoded: b64) else { dbg += " !b64"; continue }
            guard let f = try? CryptoService.decryptFrame(ct, key: k, iv: v) else { dbg += " !decrypt"; continue }
            if f.count < 19 || f[0] != 0xA3 {
                dbg += " !p:\(f.count)B[0]=\(String(format:"%02X", f.first ?? 0))"
                continue
            }
            guard let p = try? Payload(fromFrame: f) else { dbg += " !p2"; continue }
            dbg += " ok:\(p.seq)"
            dbg += " ok:\(p.seq)"
            let seq = p.seq
            DispatchQueue.main.async { self.ingest(p, seq) }
        }
        DispatchQueue.main.async { self.error = dbg }
    }

    private func ingest(_ p: Payload, _ seq: UInt32) {
        guard !seenSeqs.contains(seq) else { return }
        seenSeqs.insert(seq); frameCount += 1
        _ = store.add(p)
        let n = Date(); fpsCnt += 1
        if n.timeIntervalSince(lastFps) > 1 { fps = Double(fpsCnt) / n.timeIntervalSince(lastFps); fpsCnt = 0; lastFps = n }
        if let s = startTime {
            elapsed = n.timeIntervalSince(s)
            rateKBs = elapsed > 0.1 ? (Double(store.rank * store.decoder.blockLen) / 1024) / elapsed : 0
        }
        if store.isComplete {
            session.stopRunning(); isScanning = false
            dq.async {
                if let files = try? self.store.finalize() {
                    DispatchQueue.main.async { self.store.restoredFiles = files; self.store.hint = "完成: \(files.count) 个文件" }
                }
            }
        }
    }
}
