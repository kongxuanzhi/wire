import SwiftUI
import AVFoundation
import UIKit

struct ContentView: View {
    @ObservedObject var vm: ScannerViewModel
    @AppStorage("qr_key") private var key = "0123456789abcdef0123456789abcdef"
    @AppStorage("qr_iv")  private var iv  = "abcdef9876543210"
    @State private var showSettings = false
    @State private var openError: String?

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
            .alert("无法打开「文件」App", isPresented: Binding(get: { openError != nil }, set: { if !$0 { openError = nil } })) {
                Button("好", role: .cancel) { openError = nil }
            } message: { Text(openError ?? "") }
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
            historySection
            Button(role: .destructive) {
                vm.store.clear(); vm.seenSeqs.removeAll(); vm.frameCount = 0; vm.fps = 0; vm.elapsed = 0; vm.rateKBs = 0
            } label: { Label("清空解码缓存（历史记录与已保存文件保留）", systemImage: "trash").frame(maxWidth: .infinity) }.buttonStyle(.bordered)
        }
    }

    /// 历史接收记录表：每条记录对应 Documents/ 下一个文件夹，点击直接跳到「文件」App 里的该文件夹。
    private var historySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("历史接收记录", systemImage: "clock.arrow.circlepath").font(.headline)
                Spacer()
                Text("\(vm.store.history.count) 条").font(.caption).foregroundStyle(.secondary)
            }
            if vm.store.history.isEmpty {
                Text("还没有接收记录").font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
            } else {
                ForEach(vm.store.history) { rec in
                    Button { openFolder(for: rec) } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "folder.fill").font(.title3).foregroundStyle(.blue)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(rec.folder).font(.subheadline.weight(.semibold)).lineLimit(1)
                                Text("\(dateText(rec.date)) · \(rec.files.count) 个文件 · \(fmtSize(rec.totalSize))")
                                    .font(.caption).foregroundStyle(.secondary)
                                if let first = rec.files.first?.name {
                                    Text(rec.files.count > 1 ? "\(first) 等 \(rec.files.count) 个文件" : first)
                                        .font(.caption2.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(.secondarySystemBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button(role: .destructive) { vm.store.deleteRecord(rec) } label: { Label("删除记录和文件", systemImage: "trash") }
                    }
                }
                Text("点击任意记录，直接在「文件」App 中打开对应文件夹（长按可删除）")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private func dateText(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "MM-dd HH:mm:ss"
        return f.string(from: d)
    }

    private func openFolder(for rec: ReceiveRecord) {
        let dir = vm.store.folderURL(for: rec)
        guard FileManager.default.fileExists(atPath: dir.path) else {
            openError = "文件夹不存在：\(dir.path)"
            return
        }
        let encoded = dir.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? dir.path
        guard let url = URL(string: "shareddocuments://" + encoded) else {
            openError = "无法生成打开链接"
            return
        }
        UIApplication.shared.open(url, options: [:]) { ok in
            if !ok {
                DispatchQueue.main.async {
                    openError = "请手动打开：文件 App → 我的 iPhone → receiver2 → \(rec.folder)"
                }
            }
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
