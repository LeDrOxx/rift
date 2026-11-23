import 'dart:io';

import 'package:local_auth/local_auth.dart';

import 'host.dart';

/// The app lock: Face ID / Touch ID on iOS, fingerprint, face or screen lock on Android.
class Biometrics {
  Biometrics._();

  static String get lockName => Platform.isIOS ? 'Face ID' : 'fingerprint or screen lock';

  /// Settings label: "Face ID lock" on iOS, "Biometric lock" on Android.
  static String get settingLabel => Platform.isIOS ? 'Face ID lock' : 'Biometric lock';

  /// True when the phone has a passcode/biometrics, so a lock can work at all.
  static Future<bool> available() async {
    try {
      return await LocalAuthentication().isDeviceSupported();
    } catch (_) {
      return false;
    }
  }

  /// Asks the user to authenticate; false when they cancel or it fails.
  static Future<bool> authenticate() async {
    try {
      return await LocalAuthentication().authenticate(localizedReason: 'Unlock Rift — it can run code on your ${Host.word}');
    } catch (_) {
      return false;
    }
  }
}
