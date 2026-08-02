import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:encrypt/encrypt.dart' as enc;
import 'package:archive/archive.dart';

/// 与 Python 发送端严格对齐的加解密 / 重建工具。
///
/// 加密链路（发送端）：二进制帧 → AES-256-CBC(PKCS7) → QR byte mode
/// 解密链路（本端）：QR raw bytes → AES-256-CBC 解密 → 二进制帧
class CryptoService {
  /// 解密二维码原始字节（binary / byte mode），返回明文二进制帧。
  /// KEY 必须 32 字节、IV 必须 16 字节（与发送端完全一致）。
  /// 解密失败抛异常，由调用方静默丢弃。
  static Uint8List decryptFrame(Uint8List ciphertext, String keyStr, String ivStr) {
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
    final decrypted = encrypter.decryptBytes(enc.Encrypted(ciphertext), iv: iv);
    return Uint8List.fromList(decrypted);
  }

  /// md5 十六进制小写（与 Python hashlib.md5().hexdigest() 对齐）。
  static String md5Hex(List<int> bytes) => md5.convert(bytes).toString();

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
