import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Pairing secrets live in the iOS Keychain; non-secret UI state in shared preferences.
class PairingStore {
  static const _secure = FlutterSecureStorage(
    iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock_this_device),
  );

  static Future<({String host, String token})?> load() async {
    final host = await _secure.read(key: 'host');
    final token = await _secure.read(key: 'token');
    if (host == null || token == null) return null;
    return (host: host, token: token);
  }

  static Future<void> save(String host, String token) async {
    await _secure.write(key: 'host', value: host);
    await _secure.write(key: 'token', value: token);
  }

  static Future<void> clear() async {
    await _secure.delete(key: 'host');
    await _secure.delete(key: 'token');
    final p = await SharedPreferences.getInstance();
    await p.remove('lastSeq');
  }
}

class Prefs {
  static Future<int?> lastSeq() async => (await SharedPreferences.getInstance()).getInt('lastSeq');
  static Future<void> setLastSeq(int v) async => (await SharedPreferences.getInstance()).setInt('lastSeq', v);
  static Future<bool> faceIdLock() async => (await SharedPreferences.getInstance()).getBool('faceIdLock') ?? true;
  static Future<void> setFaceIdLock(bool v) async => (await SharedPreferences.getInstance()).setBool('faceIdLock', v);
  static Future<String> quality() async => (await SharedPreferences.getInstance()).getString('quality') ?? 'balanced';
  static Future<void> setQuality(String v) async => (await SharedPreferences.getInstance()).setString('quality', v);
}
