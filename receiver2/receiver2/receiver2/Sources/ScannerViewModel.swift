import AVFoundation
import Combine
import SwiftUI
import Vision

/// Vision 框架 QR 扫描器 — VNDetectBarcodesRequest 替代 AVCaptureMetadataOutput，预期 15+fps。
final class ScannerViewModel: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    @Published var isScanning = false
    @Published var fps: Double = 0
    @Published var elapsed: Double = 0
    @Published var rateKBs: Double = 0       // 全程平均
    @Published var instantKBs: Double = 0     // 最近 2 秒瞬时
    @Published var lastBlock: Int? = nil       // 最近解码的块号
    @Published var frameCount = 0
    @Published var error: String?
    let store = ReceiverStore()

    let session = AVCaptureSession()
    var seenSeqs = Set<UInt32>()
    private var lastFps = Date(), fpsCnt = 0, startTime: Date?
    private var lastInstSample = Date(), lastInstRank = 0
    private let dq = DispatchQueue(label: "cam")
    private var barcodeRequest: VNDetectBarcodesRequest!
    private lazy var seqHandler = VNSequenceRequestHandler()

    func requestAndStart() {
        if UserDefaults.standard.string(forKey: "qr_key")?.count != 32 {
            UserDefaults.standard.set("0123456789abcdef0123456789abcdef", forKey: "qr_key")
        }
        if UserDefaults.standard.string(forKey: "qr_iv")?.count != 16 {
            UserDefaults.standard.set("abcdef9876543210", forKey: "qr_iv")
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: dq.async { self.boot() }
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { ok in
                if ok { self.dq.async { self.boot() } }
                else { DispatchQueue.main.async { self.error = "需要相机权限" } }
            }
        default: error = "请在系统设置中允许相机权限"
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
        // Vision 模式：用 AVCaptureVideoDataOutput 代替 AVCaptureMetadataOutput
        let videoOut = AVCaptureVideoDataOutput()
        videoOut.alwaysDiscardsLateVideoFrames = true
        videoOut.setSampleBufferDelegate(self, queue: dq)
        guard session.canAddOutput(videoOut) else { session.commitConfiguration(); return }
        session.addOutput(videoOut)
        session.commitConfiguration()

        // 创建可复用的 Vision barcode 检测请求
        barcodeRequest = VNDetectBarcodesRequest { [weak self] req, _ in
            guard let results = req.results as? [VNBarcodeObservation] else { return }
            self?.processObservations(results)
        }
        barcodeRequest.symbologies = [.qr]
        barcodeRequest.revision = VNDetectBarcodesRequestRevision3

        DispatchQueue.main.async {
            self.startTime = Date(); self.lastFps = Date()
            self.seenSeqs.removeAll(); self.store.clear(); self.store.loadPersisted()
            self.error = nil
        }
        session.startRunning()
        DispatchQueue.main.async { self.isScanning = true }
    }

    // MARK: - AVCaptureVideoDataOutputSampleBufferDelegate

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        try? seqHandler.perform([barcodeRequest], on: pixelBuffer, orientation: .up)
    }

    // MARK: - Barcode processing

    private func processObservations(_ results: [VNBarcodeObservation]) {
        var k = UserDefaults.standard.string(forKey: "qr_key") ?? ""
        var v = UserDefaults.standard.string(forKey: "qr_iv") ?? ""
        if k.count != 32 { k = "0123456789abcdef0123456789abcdef" }
        if v.count != 16 { v = "abcdef9876543210" }
        guard k.count == 32, v.count == 16 else { return }

        for obs in results {
            guard let b64 = obs.payloadStringValue,
                  let ct = Data(base64Encoded: b64),
                  let f = try? CryptoService.decryptFrame(ct, key: k, iv: v),
                  let p = try? Payload(fromFrame: f) else { continue }
            let seq = p.seq
            DispatchQueue.main.async { self.ingest(p, seq) }
        }
    }

    private func ingest(_ p: Payload, _ seq: UInt32) {
        guard !seenSeqs.contains(seq) else { return }
        seenSeqs.insert(seq); frameCount += 1
        lastBlock = Int(seq)
        _ = store.add(p)
        let n = Date(); fpsCnt += 1
        if n.timeIntervalSince(lastFps) > 1 { fps = Double(fpsCnt) / n.timeIntervalSince(lastFps); fpsCnt = 0; lastFps = n }
        // 瞬时速率：最近 2 秒内解出的块
        let dt = n.timeIntervalSince(lastInstSample)
        if dt > 0.3 {
            let dBlocks = store.rank - lastInstRank
            instantKBs = dt > 0.05 ? (Double(dBlocks * store.decoder.blockLen) / 1024) / dt : 0
            lastInstSample = n; lastInstRank = store.rank
        }
        if let s = startTime {
            elapsed = n.timeIntervalSince(s)
            rateKBs = elapsed > 0.1 ? (Double(store.rank * store.decoder.blockLen) / 1024) / elapsed : 0
        }
        if store.isComplete {
            session.stopRunning(); isScanning = false
            dq.async {
                do {
                    let files = try self.store.finalize()
                    DispatchQueue.main.async {
                        self.store.restoredFiles = files
                        self.store.hint = "完成: \(files.count) 个文件，已自动保存到「文件」App"
                    }
                } catch {
                    DispatchQueue.main.async {
                        self.store.hint = "解压/保存失败: \(error.localizedDescription)"
                    }
                }
            }
        }
    }
}
