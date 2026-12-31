import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Pairing secrets live in the iOS Keychain; non-secret UI state in shared preferences.
class PairingStore {
  static const _secure = FlutterSecureStorage(iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock_this_device));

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
  /// The app lock choice; null until the user has been asked (the lock is off until then).
  /// The clipboard image already pasted, and whether the paste button was dismissed.
  static Future<(int?, bool)> clipOffer() async {
    final p = await SharedPreferences.getInstance();
    return (p.getInt('clipPasted'), p.getBool('clipDismissed') ?? false);
  }

  static Future<void> setClipOffer(int? pasted, bool dismissed) async {
    final p = await SharedPreferences.getInstance();
    await (pasted == null ? p.remove('clipPasted') : p.setInt('clipPasted', pasted));
    await p.setBool('clipDismissed', dismissed);
  }

  static Future<bool?> faceIdLock() async => (await SharedPreferences.getInstance()).getBool('faceIdLock');
  static Future<void> setFaceIdLock(bool v) async {
    await (await SharedPreferences.getInstance()).setBool('faceIdLock', v);
    lockChanged.value++;
  }

  /// Bumped when the app lock is turned on or off (the home screen widget follows it).
  static final lockChanged = ValueNotifier(0);

  /// Read Claude's replies aloud in the visible chat (on-device speech, off by default).
  static Future<bool> speakReplies() async => (await SharedPreferences.getInstance()).getBool('speakReplies') ?? false;
  static Future<void> setSpeakReplies(bool v) async => (await SharedPreferences.getInstance()).setBool('speakReplies', v);
  static Future<double> speechRate() async => (await SharedPreferences.getInstance()).getDouble('speechRate') ?? 0.5;
  static Future<void> setSpeechRate(double v) async => (await SharedPreferences.getInstance()).setDouble('speechRate', v);

  /// Chosen reply voice as `{name, locale}`, or null for the phone's own voice (Accessibility > Spoken Content on iOS).
  static Future<Map<String, String>?> speechVoice() async {
    final p = await SharedPreferences.getInstance();
    final name = p.getString('speechVoiceName'), locale = p.getString('speechVoiceLocale');
    return name == null || locale == null ? null : {'name': name, 'locale': locale};
  }

  static Future<void> setSpeechVoice(Map<String, String>? v) async {
    final p = await SharedPreferences.getInstance();
    if (v == null) {
      await p.remove('speechVoiceName');
      await p.remove('speechVoiceLocale');
    } else {
      await p.setString('speechVoiceName', v['name']!);
      await p.setString('speechVoiceLocale', v['locale']!);
    }
  }

  /// Float the chat in a small window when leaving Rift while Claude works.
  static Future<bool> floatingChat() async => (await SharedPreferences.getInstance()).getBool('floatingChat') ?? true;
  static Future<void> setFloatingChat(bool v) async => (await SharedPreferences.getInstance()).setBool('floatingChat', v);

  /// Only the status and Claude's messages in it.
  static Future<bool> floatingChatMinimal() async => (await SharedPreferences.getInstance()).getBool('floatingChatMinimal') ?? false;
  static Future<void> setFloatingChatMinimal(bool v) async => (await SharedPreferences.getInstance()).setBool('floatingChatMinimal', v);

  static Future<String> quality() async => (await SharedPreferences.getInstance()).getString('quality') ?? 'balanced';
  static Future<void> setQuality(String v) async => (await SharedPreferences.getInstance()).setString('quality', v);

  /// With preview mode "both": the last preview (`device` or `browser`) shown for a project.
  static Future<String?> previewKind(String project) async => (await SharedPreferences.getInstance()).getString('previewKind:$project');
  static Future<void> setPreviewKind(String project, String v) async => (await SharedPreferences.getInstance()).setString('previewKind:$project', v);
}
