import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:share_plus/share_plus.dart';

import 'crypto_service.dart';
import 'receiver_store.dart';
import 'settings_service.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const AirGapApp());
}

class AirGapApp extends StatelessWidget {
  const AirGapApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '隔离二维码接收',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorSchemeSeed: Colors.teal,
        useMaterial3: true,
        brightness: Brightness.dark,
      ),
      home: const HomePage(),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final store = ReceiverStore();
  String _key = '';
  String _iv = '';
  bool _ready = false;
  String? _bootError; // 启动异常信息，避免白屏
  Map<String, Uint8List>? _restored; // 还原结果

  @override
  void initState() {
    super.initState();
    _boot();
  }

  Future<void> _boot() async {
    try {
      await store.init();
      final (k, i) = await SettingsService.load();
      if (!mounted) return;
      setState(() {
        _key = k;
        _iv = i;
        _ready = true;
      });
    } catch (e, st) {
      // 任何启动异常都显示出来，而不是白屏
      debugPrint('boot error: $e\n$st');
      if (!mounted) return;
      setState(() {
        _bootError = '$e';
        _ready = true;
      });
    }
  }

  bool get _keyOk => SettingsService.valid(_key, _iv);

  Future<void> _openSettings() async {
    final res = await Navigator.push<(String, String)>(
      context,
      MaterialPageRoute(
          builder: (_) => SettingsPage(initKey: _key, initIv: _iv)),
    );
    if (res != null) {
      await SettingsService.save(res.$1, res.$2);
      setState(() {
        _key = res.$1;
        _iv = res.$2;
      });
    }
  }

  Future<void> _openScan() async {
    if (!_keyOk) {
      _snack('请先配置正确的 KEY(32字节)与 IV(16字节)');
      return;
    }
    final restored = await Navigator.push<Map<String, Uint8List>>(
      context,
      MaterialPageRoute(
        builder: (_) => ScanPage(store: store, keyStr: _key, ivStr: _iv),
      ),
    );
    if (!mounted) return;
    if (restored != null) {
      setState(() => _restored = restored);
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => ResultPage(store: store, files: restored),
        ),
      );
    } else {
      setState(() {}); // 刷新进度
    }
  }

  Future<void> _clear() async {
    await store.clear();
    setState(() => _restored = null);
    _snack('缓存已清空');
  }

  void _snack(String s) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s)));
  }

  @override
  Widget build(BuildContext context) {
    if (!_ready) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (_bootError != null) {
      return Scaffold(
        appBar: AppBar(title: const Text('启动异常')),
        body: Padding(
          padding: const EdgeInsets.all(24),
          child: Center(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(Icons.error_outline,
                    size: 56, color: Colors.orangeAccent),
                const SizedBox(height: 16),
                Text('初始化失败：\n$_bootError',
                    textAlign: TextAlign.center),
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: () {
                    setState(() {
                      _bootError = null;
                      _ready = false;
                    });
                    _boot();
                  },
                  child: const Text('重试'),
                ),
              ],
            ),
          ),
        ),
      );
    }
    final k = store.k;
    final rank = store.rank;
    final progress = k > 0 ? rank / k : 0.0;
    return Scaffold(
      appBar: AppBar(title: const Text('隔离二维码加密接收')),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _statusCard(),
            const SizedBox(height: 16),
            if (k > 0) ...[
              Text('解码进度：$rank / $k 块（喷泉码）',
                  style: const TextStyle(fontSize: 16)),
              const SizedBox(height: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: LinearProgressIndicator(value: progress, minHeight: 12),
              ),
              const SizedBox(height: 16),
            ],
            FilledButton.icon(
              onPressed: _openScan,
              icon: const Icon(Icons.qr_code_scanner),
              label: const Text('开始 / 继续扫码'),
              style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 16)),
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: _openSettings,
              icon: const Icon(Icons.vpn_key),
              label: Text(_keyOk ? '密钥已配置（点击修改）' : '配置 KEY / IV'),
            ),
            const SizedBox(height: 12),
            if (_restored != null)
              OutlinedButton.icon(
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) =>
                        ResultPage(store: store, files: _restored!),
                  ),
                ),
                icon: const Icon(Icons.folder_open),
                label: const Text('查看已还原文件'),
              ),
            const Spacer(),
            OutlinedButton.icon(
              onPressed: _clear,
              icon: const Icon(Icons.delete_outline),
              label: const Text('清空缓存 / 重新接收'),
              style:
                  OutlinedButton.styleFrom(foregroundColor: Colors.redAccent),
            ),
          ],
        ),
      ),
    );
  }

  Widget _statusCard() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            Icon(_keyOk ? Icons.lock : Icons.lock_open,
                color: _keyOk ? Colors.tealAccent : Colors.orangeAccent),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                _keyOk
                    ? '离线模式 · 密钥就绪，可开始扫码接收'
                    : '请先在下方配置与发送端一致的 KEY / IV',
                style: const TextStyle(fontSize: 14),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 密钥配置页
class SettingsPage extends StatefulWidget {
  final String initKey;
  final String initIv;
  const SettingsPage({super.key, required this.initKey, required this.initIv});
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late final TextEditingController _keyCtl =
      TextEditingController(text: widget.initKey);
  late final TextEditingController _ivCtl =
      TextEditingController(text: widget.initIv);

  @override
  void dispose() {
    _keyCtl.dispose();
    _ivCtl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final key = _keyCtl.text;
    final iv = _ivCtl.text;
    final keyOk = key.length == 32;
    final ivOk = iv.length == 16;
    return Scaffold(
      appBar: AppBar(title: const Text('密钥配置')),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: ListView(
          children: [
            const Text('必须与服务器发送端 KEY / IV 完全一致，否则无法解密。',
                style: TextStyle(color: Colors.orangeAccent)),
            const SizedBox(height: 20),
            TextField(
              controller: _keyCtl,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: 'AES KEY（32 字节）',
                border: const OutlineInputBorder(),
                helperText: '当前长度 ${key.length} / 32',
                suffixIcon: Icon(keyOk ? Icons.check_circle : Icons.error,
                    color: keyOk ? Colors.green : Colors.red),
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _ivCtl,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: 'AES IV（16 字节）',
                border: const OutlineInputBorder(),
                helperText: '当前长度 ${iv.length} / 16',
                suffixIcon: Icon(ivOk ? Icons.check_circle : Icons.error,
                    color: ivOk ? Colors.green : Colors.red),
              ),
            ),
            const SizedBox(height: 24),
            FilledButton(
              onPressed: (keyOk && ivOk)
                  ? () => Navigator.pop(context, (key, iv))
                  : null,
              child: const Padding(
                padding: EdgeInsets.symmetric(vertical: 14),
                child: Text('保存'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 全屏扫码页
class ScanPage extends StatefulWidget {
  final ReceiverStore store;
  final String keyStr;
  final String ivStr;
  const ScanPage(
      {super.key,
      required this.store,
      required this.keyStr,
      required this.ivStr});
  @override
  State<ScanPage> createState() => _ScanPageState();
}

class _ScanPageState extends State<ScanPage> {
  final MobileScannerController _controller = MobileScannerController(
    detectionSpeed: DetectionSpeed.noDuplicates,
    formats: const [BarcodeFormat.qrCode],
  );
  final Set<String> _seen = {}; // 已处理的原始二维码文本，避免重复解密
  bool _busy = false; // 求解中，暂停处理
  int _symbols = 0; // 已扫入的有效符号数
  String _hint = '';

  ReceiverStore get store => widget.store;

  Future<void> _onDetect(BarcodeCapture cap) async {
    if (_busy) return;
    var changed = false;
    for (final bc in cap.barcodes) {
      final raw = bc.rawValue;
      if (raw == null || raw.isEmpty) continue;
      if (_seen.contains(raw)) continue;
      _seen.add(raw);

      Uint8List frame;
      try {
        frame = CryptoService.decryptFrame(raw, widget.keyStr, widget.ivStr);
      } catch (_) {
        continue; // 解密失败：静默丢弃
      }
      Payload p;
      try {
        p = Payload.fromFrame(frame);
      } catch (_) {
        continue; // 非本协议报文：丢弃
      }
      _symbols++;
      final increased = await store.addPayload(p); // 喂入喷泉解码器
      _hint = '已解码 ${store.rank}/${store.k} 块 · 扫入 $_symbols 符号';
      changed = true;
      if (increased && store.isComplete) {
        await _finish();
        return;
      }
    }
    if (changed && mounted) setState(() {});
  }

  Future<void> _finish() async {
    setState(() {
      _busy = true;
      _hint = '已凑齐 K 块，正在求解并解压…';
    });
    await _controller.stop();
    final r = await store.finalizeAndExtract();
    if (!r.ok) {
      // 理论上凑齐 K 块即可解出；失败多为数据异常，允许继续扫
      setState(() {
        _busy = false;
        _hint = '求解/解压失败，继续扫描…';
        _seen.clear();
      });
      await _controller.start();
      _dialog('解压失败', '已达满秩但解压未通过，请继续扫描或清空重来。');
      return;
    }
    if (!mounted) return;
    Navigator.pop(context, r.files); // 返回还原结果
  }

  void _dialog(String title, String msg) {
    if (!mounted) return;
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: Text(title),
        content: Text(msg),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context), child: const Text('好'))
        ],
      ),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final k = store.k;
    final rank = store.rank;
    final progress = k > 0 ? rank / k : 0.0;
    return Scaffold(
      appBar: AppBar(title: const Text('喷泉码扫码接收')),
      body: Column(
        children: [
          // —— 顶部：缩小的摄像头预览 ——
          SizedBox(
            height: 240,
            width: double.infinity,
            child: Stack(
              fit: StackFit.expand,
              children: [
                MobileScanner(
                  controller: _controller,
                  onDetect: _onDetect,
                  errorBuilder: (context, error, child) => Center(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const Icon(Icons.no_photography,
                              size: 40, color: Colors.redAccent),
                          const SizedBox(height: 8),
                          Text('相机不可用：${error.errorCode}\n请在系统设置授予相机权限。',
                              textAlign: TextAlign.center,
                              style: const TextStyle(fontSize: 12)),
                        ],
                      ),
                    ),
                  ),
                ),
                Center(
                  child: Container(
                    width: 180,
                    height: 180,
                    decoration: BoxDecoration(
                      border: Border.all(color: Colors.tealAccent, width: 2),
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ),
                Positioned(
                  top: 8,
                  right: 8,
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.6),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(k > 0 ? '$rank / $k 块' : '识别中…',
                        style: const TextStyle(
                            fontWeight: FontWeight.bold, fontSize: 13)),
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          // —— 喷泉解码进度 ——
          Expanded(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    k > 0 ? '解码进度  $rank / $k 块' : '对准服务器屏幕上的二维码…',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                        fontSize: 20, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 16),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child:
                        LinearProgressIndicator(value: progress, minHeight: 14),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    _hint.isEmpty
                        ? '喷泉码：凑够任意 ≈K 个线性无关符号即可解出，\n不必为特定分片重扫。'
                        : _hint,
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 13, color: Colors.white70),
                  ),
                  if (k > 0) ...[
                    const SizedBox(height: 24),
                    Text('${(progress * 100).toStringAsFixed(1)} %',
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                            fontSize: 32,
                            fontWeight: FontWeight.bold,
                            color: Colors.tealAccent)),
                  ],
                  if (_busy) ...[
                    const SizedBox(height: 24),
                    const Center(child: CircularProgressIndicator()),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}


/// 结果预览页
class ResultPage extends StatelessWidget {
  final ReceiverStore store;
  final Map<String, Uint8List> files;
  const ResultPage({super.key, required this.store, required this.files});

  @override
  Widget build(BuildContext context) {
    final paths = files.keys.toList()..sort();
    return Scaffold(
      appBar: AppBar(title: Text('还原完成 · ${paths.length} 个文件')),
      body: Column(
        children: [
          Expanded(
            child: ListView.separated(
              itemCount: paths.length,
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (_, i) {
                final path = paths[i];
                final size = files[path]!.length;
                return ListTile(
                  leading: const Icon(Icons.insert_drive_file_outlined),
                  title: Text(path),
                  subtitle: Text(_fmtSize(size)),
                  dense: true,
                );
              },
            ),
          ),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: FilledButton.icon(
                onPressed: () async {
                  final zipPath = await store.zipRestored();
                  await Share.shareXFiles([XFile(zipPath)], text: '隔离传输还原文件');
                },
                icon: const Icon(Icons.ios_share),
                label: const Text('导出到「文件」App / 分享'),
                style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 14)),
              ),
            ),
          ),
        ],
      ),
    );
  }

  String _fmtSize(int n) {
    if (n < 1024) return '$n B';
    if (n < 1024 * 1024) return '${(n / 1024).toStringAsFixed(1)} KB';
    return '${(n / 1024 / 1024).toStringAsFixed(2)} MB';
  }
}
