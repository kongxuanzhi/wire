import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// KEY / IV 持久化到 iOS 钥匙串（Keychain）。
///
/// 关键：钥匙串数据在 App 卸载/重装后仍然保留（只要 Bundle ID 不变），
/// 因此重装 App 无需重新输入密钥；而 shared_preferences 会随卸载被清空。
class SettingsService {
  static const _kKey = 'aes_key';
  static const _kIv = 'aes_iv';

  // iOS 钥匙串项即使 App 删除也保留（默认 accessibility）。
  static const _storage = FlutterSecureStorage(
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.first_unlock,
      synchronizable: false,
    ),
  );

  static Future<(String key, String iv)> load() async {
    final key = await _storage.read(key: _kKey) ?? '';
    final iv = await _storage.read(key: _kIv) ?? '';
    return (key, iv);
  }

  static Future<void> save(String key, String iv) async {
    await _storage.write(key: _kKey, value: key);
    await _storage.write(key: _kIv, value: iv);
  }

  static bool valid(String key, String iv) =>
      key.length == 32 && iv.length == 16;
}
