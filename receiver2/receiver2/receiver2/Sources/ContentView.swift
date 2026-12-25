import SwiftUI
import AVFoundation

struct ContentView: View {
    @ObservedObject var vm: ScannerViewModel
    @AppStorage("qr_key") private var key = "0123456789abcdef0123456789abcdef"
    @AppStorage("qr_iv")  private var iv  = "abcdef9876543210"
    @State private var showSettings = false
    @State private var showResult = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let err = vm.error { errorBar(err) }

                if vm.isScanning {
                    CamView(session: vm.session).frame(height: 320)
                        .overlay(alignment: .topTrailing) { badge }
                } else {
                    placeholder
                }

                Divider()
                ScrollView { stats.padding(16) }
            }
            .navigationTitle("隔离二维码接收")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button { showSettings = true } label: { Image(systemName: "gearshape") } } }
            .sheet(isPresented: $showSettings) { SettingsView(key: $key, iv: $iv) }
            .sheet(isPresented: $showResult) { ResultView(files: vm.store.restoredFiles) }
        }
    }

    private var placeholder: some View {
        VStack(spacing: 12) {
            if let _ = vm.error { Image(systemName: "xmark.circle").font(.largeTitle).foregroundColor(.orange) }
            else { ProgressView() }
            Text(vm.error != nil ? "相机未启动" : "启动相机中…").font(.headline)
        }.frame(height: 200).frame(maxWidth: .infinity).background(Color.black)
    }

    private var badge: some View {
        Text("\(Int(vm.fps)) fps").font(.caption.weight(.bold))
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(.ultraThinMaterial).clipShape(Capsule()).padding(8)
    }

    private var stats: some View {
        VStack(spacing: 12) {
            if vm.store.k > 0 {
                ProgressView(value: vm.store.progress) {
                    HStack {
                        Text("\(vm.store.rank)/\(vm.store.k) 块").font(.headline)
                        Spacer()
                        Text(vm.store.progress.formatted(.percent.precision(.fractionLength(1)))).font(.headline.monospacedDigit())
                    }
                }.tint(.green)
                HStack {
                    Label("\(vm.instantKBs.formatted(.number.precision(.fractionLength(1)))) KB/s 瞬时", systemImage: "bolt.fill")
                        .foregroundStyle(.yellow)
                    Spacer()
                    if let lb = vm.lastBlock { Text("块#\(lb)") }
                    Spacer()
                    Label("\(vm.rateKBs.formatted(.number.precision(.fractionLength(1)))) KB/s 均", systemImage: "arrow.down")
                    // Spacer(); Label("\(Int(vm.elapsed))s", systemImage: "clock")
                    // Spacer(); Label("\(vm.frameCount) 帧", systemImage: "qrcode")
                }.font(.subheadline).foregroundStyle(.secondary)
            } else {
                Text("对准发送端屏幕上的二维码…").font(.title3).foregroundStyle(.secondary).padding(.vertical, 20)
            }
            // 缺失块提示
            let missing = vm.store.decoder.missingIndices
            if vm.store.k > 0 && !vm.store.isComplete && !missing.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("缺 \(missing.count) 块: \(missing.map(String.init).joined(separator: ","))")
                        .font(.caption.monospaced())
                        .foregroundStyle(.orange)
                    Text("发送端按 r → 输入以上数字")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                .padding(8)
                .background(.orange.opacity(0.1))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            if !vm.store.hint.isEmpty { Text(vm.store.hint).font(.caption).foregroundStyle(vm.store.hint.hasPrefix("完成") ? .green : .orange) }
            if vm.store.isComplete && !vm.store.restoredFiles.isEmpty {
                Button { showResult = true } label: { Label("查看文件 (\(vm.store.restoredFiles.count))", systemImage: "folder").frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent)
            }
            Button(role: .destructive) {
                vm.store.clear(); vm.seenSeqs.removeAll(); vm.frameCount = 0; vm.fps = 0; vm.elapsed = 0; vm.rateKBs = 0
            } label: { Label("清空缓存", systemImage: "trash").frame(maxWidth: .infinity) }.buttonStyle(.bordered)
        }
    }

    private func errorBar(_ msg: String) -> some View {
        Text(msg).font(.caption).foregroundStyle(.white).padding(8).frame(maxWidth: .infinity).background(Color.orange)
    }
}

struct CamView: UIViewRepresentable {
    let session: AVCaptureSession

    func makeUIView(context: Context) -> PreviewView {
        PreviewView(session: session)
    }

    func updateUIView(_ v: PreviewView, context: Context) {
        v.previewLayer.frame = v.bounds
    }
}

final class PreviewView: UIView {
    let previewLayer: AVCaptureVideoPreviewLayer

    init(session: AVCaptureSession) {
        previewLayer = AVCaptureVideoPreviewLayer(session: session)
        previewLayer.videoGravity = .resizeAspectFill
        super.init(frame: .zero)
        backgroundColor = .black
        layer.addSublayer(previewLayer)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        previewLayer.frame = bounds
    }
}

struct SettingsView: View {
    @Binding var key: String; @Binding var iv: String
    @Environment(\.dismiss) var d
    var body: some View {
        NavigationStack {
            Form {
                Section("KEY (32字节)") { TextField("", text: $key).font(.caption.monospaced()) }
                Section("IV (16字节)") { TextField("", text: $iv).font(.caption.monospaced()) }
            }
            .navigationTitle("密钥").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { d() } } }
        }
    }
}

struct ResultView: View {
    let files: [String: Data]
    @Environment(\.dismiss) var d
    @State private var shareURLs: [URL] = []
    @State private var showShare = false
    @State private var exportHint = ""

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                List(files.keys.sorted(), id: \.self) { n in
                    HStack {
                        Image(systemName: "doc"); Text(n)
                        Spacer(); Text(fmt(files[n]?.count ?? 0)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                if !exportHint.isEmpty {
                    Text(exportHint).font(.caption).foregroundStyle(.green).padding(8)
                }
                Button {
                    exportFiles()
                } label: {
                    Label("导出到「文件」App / 分享", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .padding(12)
            }
            .navigationTitle("\(files.count) 个文件").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { d() } } }
            .sheet(isPresented: $showShare) { ShareSheet(items: shareURLs) }
        }
    }

    /// 把还原的文件按原目录结构写入 Documents/导出/，并弹出系统分享面板。
    private func exportFiles() {
        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let outDir = docs.appendingPathComponent("导出", isDirectory: true)
        try? fm.createDirectory(at: outDir, withIntermediateDirectories: true)

        var urls: [URL] = []
        for (name, data) in files.sorted(by: { $0.key < $1.key }) {
            let clean = name.replacingOccurrences(of: "^\\./", with: "", options: .regularExpression)
            guard !clean.isEmpty else { continue }
            let dest = outDir.appendingPathComponent(clean)
            try? fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            do {
                try data.write(to: dest)
                urls.append(dest)
            } catch {
                exportHint = "写入失败: \(error.localizedDescription)"
            }
        }
        shareURLs = urls
        exportHint = "已写入「文件」App → 我的 iPhone → receiver2 → 导出（\(urls.count) 个文件）"
        showShare = true
    }

    func fmt(_ n: Int) -> String { n < 1024 ? "\(n)B" : n < 1048576 ? String(format: "%.1fK", Double(n)/1024) : String(format: "%.1fM", Double(n)/1048576) }
}

/// 包装 UIActivityViewController，支持「存储到文件」/ 微信 / AirDrop 等系统分享。
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let vc = UIActivityViewController(activityItems: items, applicationActivities: nil)
        vc.popoverPresentationController?.sourceView = UIView()
        return vc
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
