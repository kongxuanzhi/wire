import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:qr_receiver/crypto_service.dart';
import 'package:qr_receiver/fountain.dart';
import 'package:qr_receiver/receiver_store.dart';

void main() {
  test('LT fountain: decode Python symbols via peeling and recover tar.gz', () {
    final vec = jsonDecode(
        File('test/fountain_vectors.json').readAsStringSync()) as Map;
    final key = vec['key'] as String;
    final iv = vec['iv'] as String;
    final k = vec['k'] as int;
    final totalLen = vec['totalLen'] as int;
    final expectMd5 = vec['md5'] as String;
    final frames = (vec['frames'] as List).cast<String>();

    final dec = LTDecoder();
    var used = 0;
    for (final b64 in frames) {
      if (dec.isComplete) break;

      // Base64 解码 → 密文 → AES 解密 → 明文帧
      final ciphertext = base64Decode(b64);
      final f = CryptoService.decryptFrame(
          Uint8List.fromList(ciphertext), key, iv);

      final p = Payload.fromFrame(f);
      dec.addFrame(p.seq, p.k, p.blockLen, p.sessionId, p.totalLen, p.data);
      used++;
    }
    stdout.writeln(
        'k=$k solved=${dec.solvedCount} used=$used overhead=${(used / k).toStringAsFixed(3)}');
    expect(dec.isComplete, isTrue);

    final recovered = dec.assemble();
    // 验证长度
    expect(recovered.length, totalLen);

    // 解压 tar.gz
    final files = CryptoService.extractTarGz(recovered);
    stdout.writeln('files: ${files.keys.toList()..sort()}');
    expect(files.keys.any((n) => n.endsWith('note.md')), isTrue);
    expect(files.keys.any((n) => n.endsWith('app.log')), isTrue);

    // 验证 readme 内容
    final readme = files.entries
        .firstWhere((e) => e.key.endsWith('readme.txt'))
        .value;
    expect(
        utf8.decode(readme, allowMalformed: true), contains('air-gapped'));

    // MD5 完整性
    final actualMd5 = CryptoService.md5Hex(recovered);
    expect(actualMd5, expectMd5);
    stdout.writeln('MD5 verified: $actualMd5 == $expectMd5');
  });

  test('LT dart internal: dlog matches known values', () {
    // 与 Python/decimen 对齐的基准值
    expect(dlog(1.0), closeTo(0.0, 1e-15));
    expect(dlog(2.0), closeTo(0.6931471805599453, 1e-15));
    expect(dlog(10.0), closeTo(2.302585092994046, 1e-12));
  });

  test('LT dart internal: splitmix32 produces known sequence', () {
    final rng = SplitMix32(42);
    // Values verified against Python qr_sender.splitmix32(42)
    final expected = [
      551831576, 144025891, 322543647, 3034809370,
      908029994, 2648427983, 61750332, 1864543335,
    ];
    for (final exp in expected) {
      expect(rng.next(), exp);
    }
  });

  test('LT dart internal: frameSeed consistent', () {
    // Verified against Python qr_sender.frame_seed(0xCAFE, 0) → 0x94331e7a
    expect(frameSeed(0xCAFE, 0), 2486378106);
  });

  test('LT dart internal: frameIndices produces valid indices', () {
    const k = 50;
    final cdf = solitonCdf(k);
    for (var seq = 0; seq < 20; seq++) {
      final idx = frameIndices(k, cdf, 0xCAFE, seq);
      expect(idx.isNotEmpty, isTrue);
      expect(idx.every((i) => i >= 0 && i < k), isTrue);
      // 所有索引应唯一
      expect(idx.toSet().length, idx.length);
    }
  });
}
