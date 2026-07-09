import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:encrypt/encrypt.dart' as enc;
import 'package:archive/archive.dart';

/// 与 Python 发送端严格对齐的加解密 / 重建工具。
///
/// 加密链路（发送端）：紧凑二进制帧 → AES-256-CBC(PKCS7) → Base64 → 二维码
/// 解密链路（本端）：二维码文本 → Base64解码 → AES-256-CBC解密 → 二进制帧
class CryptoService {
  /// 解密单个二维码文本，返回明文二进制帧字节。
  /// KEY 必须 32 字节、IV 必须 16 字节（与发送端完全一致）。
  /// 解密失败抛异常，由调用方静默丢弃。
  static Uint8List decryptFrame(String qrText, String keyStr, String ivStr) {
    final keyBytes = utf8.encode(keyStr);
    final ivBytes = utf8.encode(ivStr);
    if (keyBytes.length != 32) {
      throw ArgumentError('KEY 必须为 32 字节，当前 ${keyBytes.length}');
    }
    if (ivBytes.length != 16) {
      throw ArgumentError('IV 必须为 16 字节，当前 ${ivBytes.length}');
    }
    final key = enc.Key(Uint8List.fromList(keyBytes));
    final iv = enc.IV(Uint8List.fromList(ivBytes));
    final encrypter =
        enc.Encrypter(enc.AES(key, mode: enc.AESMode.cbc, padding: 'PKCS7'));
    final decrypted =
        encrypter.decryptBytes(enc.Encrypted.fromBase64(qrText), iv: iv);
    return Uint8List.fromList(decrypted);
  }

  /// md5 十六进制小写（与 Python hashlib.md5().hexdigest() 对齐）。
  static String md5Hex(List<int> bytes) => md5.convert(bytes).toString();

  /// 按分片序号 0..t-1 顺序拼接二进制，得到完整 tar.gz 字节。
  /// 每片单独 base64 解码后拼接，不依赖分片是否为 3 的倍数。
  static Uint8List concatChunks(Map<int, Uint8List> chunks, int total) {
    final builder = BytesBuilder(copy: false);
    for (var i = 0; i < total; i++) {
      final part = chunks[i];
      if (part == null) {
        throw StateError('缺少分片 #$i，无法拼接');
      }
      builder.add(part);
    }
    return builder.toBytes();
  }

  /// 解压 tar.gz，返回 [路径 -> 文件字节] 映射（仅普通文件）。
  static Map<String, Uint8List> extractTarGz(Uint8List tarGzBytes) {
    final tarBytes = GZipDecoder().decodeBytes(tarGzBytes);
    final archive = TarDecoder().decodeBytes(tarBytes);
    final result = <String, Uint8List>{};
    for (final file in archive) {
      if (file.isFile) {
        result[file.name] = Uint8List.fromList(file.content as List<int>);
      }
    }
    return result;
  }
}
