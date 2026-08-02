import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:path_provider/path_provider.dart';

import 'crypto_service.dart';
import 'fountain.dart';

// ============================================================
// 帧格式常量
// ============================================================
const int _magicLT = 0xA3;
const int _headerLen = 19; // MAGIC(1) + sessionId(2) + seq(4) + k(2) + blockLen(2) + totalLen(4) + hash4(4)

/// 单个 LT 编码符号（AES 解密后的二进制帧）。
///
/// 帧布局（大端）：
///   0  u8   MAGIC = 0xA3
///   1  u16  sessionId
///   3  u32  seq
///   7  u16  k
///   9  u16  blockLen
///  11  u32  totalLen
///  15  u32  fileHash4 (MD5 前 4 字节)
///  19  N    payload (blockLen 字节)
class Payload {
  final int sessionId;
  final int seq;
  final int k;
  final int blockLen;
  final int totalLen;
  final int fileHash4;
  final Uint8List data;

  Payload({
    required this.sessionId,
    required this.seq,
    required this.k,
    required this.blockLen,
    required this.totalLen,
    required this.fileHash4,
    required this.data,
  });

  factory Payload.fromFrame(Uint8List f) {
    if (f.length < _headerLen || f[0] != _magicLT) {
      throw const FormatException('非 LT 协议报文');
    }
    final dv = ByteData.sublistView(f);
    return Payload(
      sessionId: dv.getUint16(1, Endian.big),
      seq: dv.getUint32(3, Endian.big),
      k: dv.getUint16(7, Endian.big),
      blockLen: dv.getUint16(9, Endian.big),
      totalLen: dv.getUint32(11, Endian.big),
      fileHash4: dv.getUint32(15, Endian.big),
      data: Uint8List.sublistView(f, _headerLen),
    );
  }
}

/// LT 喷泉码解码 + 续传持久化 + 文件重建。
///
/// 缓存目录结构：
///   appDir/aircache/
///     meta.json     {k, blockLen, sessionId, totalLen}
///     symbols.bin   已采纳（提升秩）的帧：[sessionId:2][seq:4][k:2][blockLen:2][totalLen:4][payload:blockLen]
///     restored/     解压还原的原始目录
///     restored.zip  导出用压缩包
class ReceiverStore {
  final LTDecoder decoder = LTDecoder();

  late Directory _root;
  late File _metaFile;
  late File _symbolsFile;
  IOSink? _symSink;

  /// 内存缓冲区：避免扫描热路径同步写磁盘导致卡顿。
  /// 每帧 rank 提升时先写入此缓冲区，定期或结束时 flush 到磁盘。
  final List<int> _memBuf = [];
  int _memBufFrames = 0;
  static const int _flushIntervalFrames = 200; // 每 200 帧 flush 一次

  Directory get restoredDir => Directory('${_root.path}/restored');
  File get restoredZip => File('${_root.path}/restored.zip');

  int get k => decoder.k;
  int get rank => decoder.solvedCount;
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
    if (!await _metaFile.exists()) return;
    int? k, bs, sessionId, totalLen;
    try {
      final m = jsonDecode(await _metaFile.readAsString()) as Map;
      k = (m['k'] as num?)?.toInt();
      bs = (m['blockLen'] as num?)?.toInt();
      sessionId = (m['sessionId'] as num?)?.toInt();
      totalLen = (m['totalLen'] as num?)?.toInt();
    } catch (_) {
      await _clearCache();
      return;
    }
    if (k == null || bs == null || sessionId == null ||
        totalLen == null || k <= 0 || bs <= 0) {
      await _clearCache();
      return;
    }
    if (!await _symbolsFile.exists()) return;

    try {
      final bytes = await _symbolsFile.readAsBytes();
      if (bytes.isEmpty) return;
      final recLen = 14 + bs;
      if (recLen <= 14 || recLen > bytes.length) {
        await _clearCache();
        return;
      }
      for (var off = 0; off + recLen <= bytes.length; off += recLen) {
        final dv = ByteData.sublistView(bytes, off, recLen);
        final sid = dv.getUint16(0, Endian.big);
        final seq = dv.getUint32(2, Endian.big);
        final kk = dv.getUint16(6, Endian.big);
        final bLen = dv.getUint16(8, Endian.big);
        final tLen = dv.getUint32(10, Endian.big);
        final payload = Uint8List.sublistView(bytes, off + 14, off + recLen);
        decoder.addFrame(seq, kk, bLen, sid, tLen, payload);
      }
    } catch (_) {
      await _clearCache();
    }
  }

  Future<void> _clearCache() async {
    decoder.reset();
    _memBuf.clear();
    _memBufFrames = 0;
    try { await _metaFile.delete(); } catch (_) {}
    try { await _symbolsFile.delete(); } catch (_) {}
    await _symSink?.close();
    _symSink = null;
  }

  /// 收到一个符号，喂入解码器。返回是否推进了秩（即新信息）。
  /// 推进秩的符号先写入内存缓冲区，定期 flush 到磁盘，避免热路径同步 I/O 卡顿。
  Future<bool> addPayload(Payload p) async {
    final firstTime = !decoder.ready;
    final before = decoder.solvedCount;
    decoder.addFrame(p.seq, p.k, p.blockLen, p.sessionId, p.totalLen, p.data);
    final increased = decoder.solvedCount > before || firstTime;

    if (firstTime) {
      await _metaFile.writeAsString(jsonEncode({
        'k': p.k,
        'blockLen': p.blockLen,
        'sessionId': p.sessionId,
        'totalLen': p.totalLen,
      }));
    }

    if (increased || (firstTime && decoder.solvedCount > 0)) {
      // 写入内存缓冲区（无 I/O）
      final head = ByteData(14)
        ..setUint16(0, p.sessionId, Endian.big)
        ..setUint32(2, p.seq, Endian.big)
        ..setUint16(6, p.k, Endian.big)
        ..setUint16(8, p.blockLen, Endian.big)
        ..setUint32(10, p.totalLen, Endian.big);
      _memBuf.addAll(head.buffer.asUint8List());
      _memBuf.addAll(p.data);
      _memBufFrames++;

      // 积攒到阈值才 flush 磁盘（异步，不阻塞扫描）
      if (_memBufFrames >= _flushIntervalFrames) {
        await _flushMemBuf();
      }
    }
    return increased;
  }

  /// 将内存缓冲区的帧写入磁盘（异步，可安全 await）。
  Future<void> _flushMemBuf() async {
    if (_memBuf.isEmpty) return;
    _symSink ??= _symbolsFile.openWrite(mode: FileMode.append);
    _symSink!.add(_memBuf);
    _memBuf.clear();
    _memBufFrames = 0;
  }

  /// 秩满后求解 → 解压 → 写入 restored/。返回 (是否成功, 文件表)。
  Future<({bool ok, Map<String, Uint8List> files})> finalizeAndExtract() async {
    await _flushMemBuf();
    await _symSink?.flush();
    try {
      final bytes = decoder.assemble();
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
    await _clearCache();
    if (await _root.exists()) {
      await _root.delete(recursive: true);
    }
    await _root.create(recursive: true);
  }
}
