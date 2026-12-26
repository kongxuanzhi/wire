import SwiftUI
import AVFoundation

struct ContentView: View {
    @ObservedObject var vm: ScannerViewModel
    @AppStorage("qr_key") private var key = "0123456789abcdef0123456789abcdef"
    @AppStorage("qr_iv")  private var iv  = "abcdef9876543210"
    @State private var showSettings = false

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
            // 接收完成即自动写入 Documents/，无需任何按钮；这里只展示文件 App 中的保存路径
            if !vm.store.restoredFiles.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Label("接收完成，已自动保存到「文件」App", systemImage: "checkmark.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.green)
                    Text("路径：文件 App → 浏览 → 我的 iPhone → receiver2")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                    ForEach(vm.store.restoredFiles.keys.sorted(), id: \.self) { n in
                        HStack(spacing: 4) {
                            Image(systemName: "doc").font(.caption)
                            Text(n).font(.caption.monospaced())
                            Spacer()
                            Text(fmtSize(vm.store.restoredFiles[n]?.count ?? 0)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.green.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.green.opacity(0.35)))
            }
            Button(role: .destructive) {
                vm.store.clear(); vm.seenSeqs.removeAll(); vm.frameCount = 0; vm.fps = 0; vm.elapsed = 0; vm.rateKBs = 0
            } label: { Label("清空解码缓存（已保存文件保留）", systemImage: "trash").frame(maxWidth: .infinity) }.buttonStyle(.bordered)
        }
    }

    private func fmtSize(_ n: Int) -> String {
        n < 1024 ? "\(n)B" : n < 1048576 ? String(format: "%.1fK", Double(n)/1024) : String(format: "%.1fM", Double(n)/1048576)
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
