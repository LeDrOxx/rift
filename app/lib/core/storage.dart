import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Pairing secrets live in the iOS Keychain; non-secret UI state in shared preferences.
class PairingStore {
  static const _secure = FlutterSecureStorage(
    iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock_this_device),
  );

  static Future<({String host, String token, String? ip})?> load() async {
    final host = await _secure.read(key: 'host');
    final token = await _secure.read(key: 'token');
    if (host == null || token == null) return null;
    return (host: host, token: token, ip: await _secure.read(key: 'ip'));
  }

  static Future<void> save(String host, String token, String? ip) async {
    await _secure.write(key: 'host', value: host);
    await _secure.write(key: 'token', value: token);
    if (ip != null) await _secure.write(key: 'ip', value: ip);
  }

  static Future<void> saveIp(String ip) => _secure.write(key: 'ip', value: ip);

  static Future<void> clear() async {
    await _secure.delete(key: 'host');
    await _secure.delete(key: 'token');
    await _secure.delete(key: 'ip');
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
  /// With preview mode "both": the last preview (`device` or `browser`) shown for a project.
  static Future<String?> previewKind(String project) async => (await SharedPreferences.getInstance()).getString('previewKind:$project');
  static Future<void> setPreviewKind(String project, String v) async => (await SharedPreferences.getInstance()).setString('previewKind:$project', v);
}
