import 'dart:convert';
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
              Text('解码进度：$rank / $k 块（LT 喷泉码）',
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

/// 扫码页（支持实时 + 连拍两种模式）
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

enum _ScanMode { live, burst }

class _ScanPageState extends State<ScanPage> {
  final MobileScannerController _controller = MobileScannerController(
    detectionSpeed: DetectionSpeed.noDuplicates,
    formats: const [BarcodeFormat.qrCode],
  );

  // ── 通用状态 ──
  bool _busy = false;
  String _hint = '';

  // ── 实时模式状态 ──
  final Set<int> _liveSeen = {};
  int _liveSymbols = 0;
  DateTime? _firstFrameAt;
  double _rateKBs = 0;
  double _elapsedSec = 0;
  final List<Uint8List> _liveQueue = [];
  bool _liveDraining = false;

  // ── 连拍模式状态 ──
  _ScanMode _mode = _ScanMode.live;
  final List<Uint8List> _burstBuffer = [];  // 存储原始 QR 字节（密文）
  final Set<String> _burstDedup = {};        // 去重
  bool _recording = false;
  DateTime? _recStart;

  ReceiverStore get store => widget.store;

  Uint8List? _extractBytes(Barcode bc) {
    if (bc.rawBytes != null && bc.rawBytes!.isNotEmpty) return bc.rawBytes;
    final rv = bc.rawValue;
    if (rv != null && rv.isNotEmpty) {
      try { return Uint8List.fromList(rv.codeUnits); } catch (_) {}
    }
    return null;
  }

  // ═══════════════════════════════════════════════════════════
  // 统一检测入口（非 async，快速入队后由异步循环处理）
  // ═══════════════════════════════════════════════════════════

  void _onDetect(BarcodeCapture cap) {
    if (_mode == _ScanMode.live) {
      _liveDetect(cap);
    } else {
      _burstDetect(cap);
    }
  }

  // ═══════════════════════════════════════════════════════════
  // 实时模式
  // ═══════════════════════════════════════════════════════════

  void _liveUpdateStats() {
    if (_firstFrameAt == null || store.k == 0) return;
    _elapsedSec = DateTime.now().difference(_firstFrameAt!).inMilliseconds / 1000.0;
    final gb = store.rank * store.decoder.blockLen;
    _rateKBs = _elapsedSec > 0.1 ? (gb / 1024.0) / _elapsedSec : 0;
  }

  void _liveDetect(BarcodeCapture cap) {
    for (final bc in cap.barcodes) {
      final raw = _extractBytes(bc);
      if (raw != null) _liveQueue.add(raw);
    }
    if (!_liveDraining && _liveQueue.isNotEmpty) {
      _liveDraining = true;
      Future(_drainLiveQueue);
    }
  }

  Future<void> _drainLiveQueue() async {
    var changed = false;
    // 快速处理队列中所有帧（无 I/O 阻塞，每帧 <1ms，不阻塞检测回调）
    while (_liveQueue.isNotEmpty && mounted) {
      final raw = _liveQueue.removeAt(0);
      Uint8List frame;
      try {
        frame = CryptoService.decryptFrame(raw, widget.keyStr, widget.ivStr);
      } catch (_) {
        continue;
      }

      Payload p;
      try {
        p = Payload.fromFrame(frame);
      } catch (_) {
        continue;
      }

      if (_liveSeen.contains(p.seq)) continue;
      _liveSeen.add(p.seq);
      _firstFrameAt ??= DateTime.now();
      _liveSymbols++;
      await store.addPayload(p);
      _liveUpdateStats();
      changed = true;
      if (store.isComplete) {
        _liveDraining = false;
        await _finish();
        return;
      }
    }
    _liveDraining = false;
    if (_liveQueue.isNotEmpty && mounted) {
      _liveDraining = true;
      Future(_drainLiveQueue);
    }
    if (changed && mounted) setState(() {});
  }

  // ═══════════════════════════════════════════════════════════
  // 连拍模式
  // ═══════════════════════════════════════════════════════════

  int _fpsNow = 0;
  int _fpsCount = 0;
  DateTime? _fpsLast;

  void _burstDetect(BarcodeCapture cap) {
    if (!_recording) return;

    // FPS 计数器
    final now = DateTime.now();
    _fpsCount++;
    if (_fpsLast == null || now.difference(_fpsLast!).inMilliseconds > 1000) {
      _fpsNow = _fpsCount;
      _fpsCount = 0;
      _fpsLast = now;
    }

    for (final bc in cap.barcodes) {
      final raw = _extractBytes(bc);
      if (raw == null) continue;
      // 用 raw bytes 的 SHA-256 前 8 字节做快速去重
      final fp = '${raw.length}:${_quickHash(raw)}';
      if (_burstDedup.add(fp)) {
        _burstBuffer.add(Uint8List.fromList(raw));
      }
    }

    final secs = _recStart != null
        ? now.difference(_recStart!).inMilliseconds / 1000.0
        : 0.0;
    _hint = '${_burstBuffer.length}帧 / ${secs.toStringAsFixed(0)}s  ·  '
        '检测 ~$_fpsNow fps';

    if (mounted) setState(() {});
  }

  String _quickHash(Uint8List d) =>
      base64Encode(d.length <= 16 ? d : Uint8List.sublistView(d, 0, 16));

  void _startRecording() {
    setState(() {
      _burstBuffer.clear();
      _burstDedup.clear();
      _recording = true;
      _recStart = DateTime.now();
      _hint = '录制中…对准屏幕，保持稳定';
    });
  }

  void _stopRecording() {
    setState(() => _recording = false);
    _processBurst();
  }

  Future<void> _processBurst() async {
    final total = _burstBuffer.length;
    if (total == 0) {
      setState(() => _hint = '未捕获到任何帧，请重试');
      return;
    }
    final elapsed = DateTime.now().difference(_recStart!).inMilliseconds / 1000.0;
    setState(() {
      _busy = true;
      _hint = '录制完成：${total}帧 / ${elapsed.toStringAsFixed(0)}s · 开始解密处理…';
    });

    store.clear(); // 清旧数据
    final t0 = DateTime.now();
    var ok = 0;
    for (var i = 0; i < total; i++) {
      Uint8List frame;
      try { frame = CryptoService.decryptFrame(_burstBuffer[i], widget.keyStr, widget.ivStr); }
      catch (_) { continue; }

      Payload p;
      try { p = Payload.fromFrame(frame); }
      catch (_) { continue; }

      await store.addPayload(p);
      ok++;
      if (store.isComplete) break;

      // 每 10 帧更新一次进度
      if ((i + 1) % 10 == 0 || i == total - 1) {
        final dt = DateTime.now().difference(t0).inMilliseconds / 1000.0;
        final r = store.rank;
        setState(() {
          _hint = '处理 $i/$total · 解密 $ok · 已解 $r/${store.k} 块 · ${dt.toStringAsFixed(1)}s';
        });
        // 让 UI 有机会刷新
        await Future<void>.delayed(const Duration(milliseconds: 0));
      }
    }

    if (store.isComplete) {
      await _finish();
    } else {
      final r = store.rank;
      setState(() {
        _busy = false;
        _hint = '处理完成，但未凑齐（$r/${store.k} 块）。可再次录制补充。';
      });
    }
  }

  // ═══════════════════════════════════════════════════════════
  // 通用
  // ═══════════════════════════════════════════════════════════

  Future<void> _finish() async {
    setState(() { _busy = true; _hint = '已凑齐 K 块，正在求解并解压…'; });
    await _controller.stop();
    final r = await store.finalizeAndExtract();
    if (!r.ok) {
      setState(() {
        _busy = false;
        _hint = '求解/解压失败。可重新录制。';
        _burstBuffer.clear();
        _burstDedup.clear();
        _liveSeen.clear();
      });
      await _controller.start();
      return;
    }
    if (!mounted) return;
    Navigator.pop(context, r.files);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  // ═══════════════════════════════════════════════════════════
  // UI
  // ═══════════════════════════════════════════════════════════

  @override
  Widget build(BuildContext context) {
    final k = store.k;
    final rank = store.rank;

    return Scaffold(
      appBar: AppBar(
        title: Text(_mode == _ScanMode.live ? '实时扫码' : '连拍模式'),
        actions: [
          // 模式切换
          SegmentedButton<_ScanMode>(
            segments: const [
              ButtonSegment(value: _ScanMode.live, label: Text('实时')),
              ButtonSegment(value: _ScanMode.burst, label: Text('连拍')),
            ],
            selected: {_mode},
            onSelectionChanged: (s) {
              setState(() {
                _mode = s.first;
                _recording = false;
                _hint = '';
                if (_mode == _ScanMode.live) {
                  store.clear();
                  _liveSeen.clear();
                  _liveSymbols = 0;
                  _firstFrameAt = null;
                  _liveQueue.clear();
                  _liveDraining = false;
                }
              });
            },
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: Column(
        children: [
          // ── 摄像头预览 ──
          SizedBox(
            height: 320,
            width: double.infinity,
            child: Stack(
              fit: StackFit.expand,
              children: [
                MobileScanner(
                  controller: _controller,
                  onDetect: _onDetect,
                  errorBuilder: (context, error, child) => Center(
                    child: Text('相机不可用：${error.errorCode}',
                        style: const TextStyle(fontSize: 12)),
                  ),
                ),
                // 右上角状态
                Positioned(
                  top: 8, right: 8,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.6),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      _mode == _ScanMode.burst
                          ? _recording
                              ? '● 录制 ${_burstBuffer.length} 帧'
                              : '待命'
                          : k > 0
                              ? '${_rateKBs.toStringAsFixed(1)} KB/s  $rank/$k'
                              : '实时',
                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          // ── 下方控制区 ──
          Expanded(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: _mode == _ScanMode.burst ? _buildBurstUI() : _buildLiveUI(),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLiveUI() {
    final k = store.k;
    final rank = store.rank;
    final progress = k > 0 ? rank / k : 0.0;
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          k > 0 ? '解码 $rank / $k 块' : '对准发送端屏幕上的二维码…',
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 16),
        ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: LinearProgressIndicator(value: progress, minHeight: 14),
        ),
        const SizedBox(height: 16),
        if (k > 0) ...[
          Text(
            '${(_liveSymbols / (_elapsedSec > 0.5 ? _elapsedSec : 1)).toStringAsFixed(0)} 帧/秒  ·  '
            '${_rateKBs.toStringAsFixed(1)} KB/s  ·  '
            '${_elapsedSec.toStringAsFixed(0)}s  ·  $_liveSymbols 帧',
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: Colors.tealAccent),
          ),
          const SizedBox(height: 24),
          Text('${(progress * 100).toStringAsFixed(1)} %',
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 32, fontWeight: FontWeight.bold, color: Colors.tealAccent)),
        ],
        if (_hint.isNotEmpty) ...[
          const SizedBox(height: 16),
          Text(_hint, textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 13, color: Colors.white70)),
        ],
        if (_busy) ...[
          const SizedBox(height: 24),
          const Center(child: CircularProgressIndicator()),
        ],
      ],
    );
  }

  Widget _buildBurstUI() {
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!_recording && !_busy) ...[
          // 未录制状态
          const Icon(Icons.fiber_manual_record, size: 64, color: Colors.redAccent),
          const SizedBox(height: 16),
          const Text('连拍模式：先录后解',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          const Text('点「录制」后对准屏幕保持稳定 10-20 秒\n结束后自动批量解密处理',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 14, color: Colors.white70)),
          if (_burstBuffer.isNotEmpty) ...[
            const SizedBox(height: 16),
            Text('上次录制：${_burstBuffer.length} 帧待处理',
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 14, color: Colors.orangeAccent)),
          ],
          const SizedBox(height: 24),
          FilledButton.icon(
            onPressed: _startRecording,
            icon: const Icon(Icons.fiber_manual_record),
            label: const Text('开始录制'),
            style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 16),
                backgroundColor: Colors.redAccent),
          ),
          if (_burstBuffer.isNotEmpty) ...[
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: _processBurst,
              icon: const Icon(Icons.play_arrow),
              label: Text('处理已录制的 ${_burstBuffer.length} 帧'),
            ),
          ],
        ] else if (_recording) ...[
          // 录制中
          const Icon(Icons.fiber_manual_record, size: 64, color: Colors.red),
          const SizedBox(height: 16),
          Text('● 录制中 · ${_burstBuffer.length} 帧',
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: Colors.redAccent)),
          const SizedBox(height: 8),
          Text(_hint, textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 13, color: Colors.white70)),
          const SizedBox(height: 24),
          FilledButton.icon(
            onPressed: _stopRecording,
            icon: const Icon(Icons.stop),
            label: const Text('停止录制并处理'),
            style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 16)),
          ),
        ] else if (_busy) ...[
          // 处理中
          const Center(child: CircularProgressIndicator()),
          const SizedBox(height: 24),
          Text('批量处理中…',
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          Text(_hint, textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 13, color: Colors.white70)),
          const SizedBox(height: 16),
          if (store.k > 0) ...[
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: LinearProgressIndicator(
                value: store.progress, minHeight: 14),
            ),
            const SizedBox(height: 8),
            Text('${store.rank} / ${store.k} 块 (${(store.progress * 100).toStringAsFixed(1)}%)',
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 14, color: Colors.tealAccent)),
          ],
        ],
      ],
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
