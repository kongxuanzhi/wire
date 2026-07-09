import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:path_provider/path_provider.dart';

import 'crypto_service.dart';
import 'fountain.dart';

/// 单个喷泉编码符号（AES 解密后的帧）。
///
/// 帧布局：MAGIC(0xA2) + K uint16 大端 + seed uint32 大端 + payload(bs 字节)。
class Payload {
  final int k; // 源块总数
  final int seed; // 该符号的种子（决定系数向量）
  final Uint8List data; // 编码后的 payload（bs 字节）

  Payload({required this.k, required this.seed, required this.data});

  static const int magic = 0xA2;

  factory Payload.fromFrame(Uint8List f) {
    if (f.length < 8 || f[0] != magic) {
      throw const FormatException('非本协议报文');
    }
    final k = (f[1] << 8) | f[2];
    final seed = (f[3] << 24) | (f[4] << 16) | (f[5] << 8) | f[6];
    final data = Uint8List.sublistView(f, 7);
    return Payload(k: k, seed: seed, data: data);
  }
}

/// 喷泉码解码 + 续传持久化 + 文件重建。
///
/// 缓存目录结构：
///   appDir/aircache/
///     meta.json     记录 K、bs
///     symbols.bin   已采纳（提升秩）的符号记录：重复的 [seed uint32 BE][payload bs]
///     restored/     解压还原的原始目录
///     restored.zip  导出用压缩包
class ReceiverStore {
  final FountainDecoder decoder = FountainDecoder();

  late Directory _root;
  late File _metaFile;
  late File _symbolsFile;
  IOSink? _symSink;

  Directory get restoredDir => Directory('${_root.path}/restored');
  File get restoredZip => File('${_root.path}/restored.zip');

  int get k => decoder.k;
  int get rank => decoder.rank;
  double get progress => decoder.progress;
  bool get isComplete => decoder.isComplete;

  /// 初始化并从磁盘恢复已采纳符号（续传）。
  Future<void> init() async {
    final base = await getApplicationDocumentsDirectory();
    _root = Directory('${base.path}/aircache');
    _metaFile = File('${_root.path}/meta.json');
    _symbolsFile = File('${_root.path}/symbols.bin');
    if (!await _root.exists()) {
      await _root.create(recursive: true);
    }
    await _replayFromDisk();
  }

  Future<void> _replayFromDisk() async {
    decoder.reset();
    int? k;
    int? bs;
    if (await _metaFile.exists()) {
      try {
        final m = jsonDecode(await _metaFile.readAsString()) as Map;
        k = (m['k'] as num?)?.toInt();
        bs = (m['bs'] as num?)?.toInt();
      } catch (_) {}
    }
    if (k != null && bs != null && await _symbolsFile.exists()) {
      final bytes = await _symbolsFile.readAsBytes();
      final rec = 4 + bs;
      for (var off = 0; off + rec <= bytes.length; off += rec) {
        final seed = (bytes[off] << 24) |
            (bytes[off + 1] << 16) |
            (bytes[off + 2] << 8) |
            bytes[off + 3];
        final payload = Uint8List.sublistView(bytes, off + 4, off + 4 + bs);
        decoder.addSymbol(seed, k, payload);
      }
    }
  }

  /// 收到一个符号，喂入解码器。返回是否提升了秩（新的线性无关符号）。
  /// 提升秩的符号会持久化，供续传重放。
  Future<bool> addPayload(Payload p) async {
    final firstTime = !decoder.ready;
    final increased = decoder.addSymbol(p.seed, p.k, p.data);
    if (firstTime) {
      await _metaFile.writeAsString(jsonEncode({'k': p.k, 'bs': p.data.length}));
    }
    if (increased) {
      _symSink ??= _symbolsFile.openWrite(mode: FileMode.append);
      final head = Uint8List(4)
        ..[0] = (p.seed >> 24) & 0xFF
        ..[1] = (p.seed >> 16) & 0xFF
        ..[2] = (p.seed >> 8) & 0xFF
        ..[3] = p.seed & 0xFF;
      _symSink!.add(head);
      _symSink!.add(p.data);
    }
    return increased;
  }

  /// 秩满后求解 → 解压 → 写入 restored/。返回 (是否成功, 文件表)。
  Future<({bool ok, Map<String, Uint8List> files})> finalizeAndExtract() async {
    await _symSink?.flush();
    try {
      final bytes = decoder.solve(); // 含尾部补零，gzip 会忽略
      final files = CryptoService.extractTarGz(bytes);
      await _persistRestored(files);
      return (ok: true, files: files);
    } catch (_) {
      return (ok: false, files: const <String, Uint8List>{});
    }
  }

  Future<void> _persistRestored(Map<String, Uint8List> files) async {
    if (await restoredDir.exists()) {
      await restoredDir.delete(recursive: true);
    }
    await restoredDir.create(recursive: true);
    for (final entry in files.entries) {
      final out = File('${restoredDir.path}/${entry.key}');
      await out.parent.create(recursive: true);
      await out.writeAsBytes(entry.value, flush: true);
    }
  }

  /// 将还原目录打包为 restored.zip，返回其路径（供导出/分享）。
  Future<String> zipRestored() async {
    final encoder = ZipFileEncoder();
    if (await restoredZip.exists()) {
      await restoredZip.delete();
    }
    encoder.create(restoredZip.path);
    await encoder.addDirectory(restoredDir, includeDirName: false);
    encoder.close();
    return restoredZip.path;
  }

  /// 清空全部缓存与还原结果，重新开始。
  Future<void> clear() async {
    await _symSink?.close();
    _symSink = null;
    decoder.reset();
    if (await _root.exists()) {
      await _root.delete(recursive: true);
    }
    await _root.create(recursive: true);
  }
}
