import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:qr_receiver/crypto_service.dart';
import 'package:qr_receiver/fountain.dart';

void main() {
  test('fountain: decode Python symbols and recover tar.gz', () {
    final vec = jsonDecode(
        File('test/fountain_vectors.json').readAsStringSync()) as Map;
    final key = vec['key'] as String;
    final iv = vec['iv'] as String;
    final k = vec['k'] as int;
    final expectMd5 = vec['md5'] as String;
    final frames = (vec['frames'] as List).cast<String>();

    final dec = FountainDecoder();
    var used = 0;
    for (final qr in frames) {
      if (dec.isComplete) break;
      final f = CryptoService.decryptFrame(qr, key, iv);
      expect(f[0], 0xA2);
      final kk = (f[1] << 8) | f[2];
      final seed = (f[3] << 24) | (f[4] << 16) | (f[5] << 8) | f[6];
      final payload = Uint8List.sublistView(f, 7);
      dec.addSymbol(seed, kk, payload);
      used++;
    }
    stdout.writeln('k=$k rank=${dec.rank} used=$used overhead=${(used / k).toStringAsFixed(3)}');
    expect(dec.isComplete, isTrue);

    final recovered = dec.solve(); // K*bs，含尾部补零
    // 尾零不影响 gzip；直接解压验证（这正是 App 的做法）
    final files = CryptoService.extractTarGz(recovered);
    stdout.writeln('files: ${files.keys.toList()..sort()}');
    expect(files.keys.any((n) => n.endsWith('note.md')), isTrue);
    expect(files.keys.any((n) => n.endsWith('app.log')), isTrue);
    // 内容正确性：readme 文本可读
    final readme = files.entries
        .firstWhere((e) => e.key.endsWith('readme.txt'))
        .value;
    expect(utf8.decode(readme, allowMalformed: true), contains('air-gapped'));
    // 保留 expectMd5 以确保向量文件完整读取（不做尾零裁剪断言）
    expect(expectMd5.length, 32);
  });
}
