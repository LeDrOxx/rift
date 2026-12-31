import 'dart:io';

import 'package:flutter/services.dart';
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

  static const _channel = MethodChannel('rift/lock');

  /// Whether the system would show a prompt now. Android silently drops one while Rift isn't fully
  /// in front, and then never answers.
  static Future<bool> ready() async {
    if (!Platform.isAndroid) return true;
    try {
      return await _channel.invokeMethod<bool>('ready') ?? true;
    } catch (_) {
      return true;
    }
  }

  static Future<void> dismiss() async {
    try {
      await LocalAuthentication().stopAuthentication();
    } catch (_) {}
  }

  /// Shows the system's prompt. Every outcome is told apart: only [AuthOutcome.success] proves it's
  /// the user (the plugin reports a cancel as an error, like a phone without a screen lock).
  static Future<AuthOutcome> ask() async {
    try {
      final auth = LocalAuthentication();
      if (!await auth.isDeviceSupported()) return AuthOutcome.noScreenLock;
      return await auth.authenticate(localizedReason: 'Unlock Rift — it can run code on your ${Host.word}') ? AuthOutcome.success : AuthOutcome.canceled;
    } on LocalAuthException catch (e) {
      return outcomeOf(e.code);
    } catch (_) {
      return AuthOutcome.failed;
    }
  }

  static AuthOutcome outcomeOf(LocalAuthExceptionCode code) => switch (code) {
        // The PIN or passcode is accepted too, so these mean the phone has none.
        LocalAuthExceptionCode.noCredentialsSet || LocalAuthExceptionCode.noBiometricsEnrolled || LocalAuthExceptionCode.noBiometricHardware => AuthOutcome.noScreenLock,
        LocalAuthExceptionCode.userCanceled || LocalAuthExceptionCode.userRequestedFallback || LocalAuthExceptionCode.timeout => AuthOutcome.canceled,
        LocalAuthExceptionCode.systemCanceled || LocalAuthExceptionCode.uiUnavailable => AuthOutcome.interrupted,
        LocalAuthExceptionCode.temporaryLockout || LocalAuthExceptionCode.biometricLockout => AuthOutcome.lockedOut,
        _ => AuthOutcome.failed,
      };

  /// Asks the user to authenticate; false when they cancel or it fails.
  static Future<bool> authenticate() async => await ask() == AuthOutcome.success;
}

enum AuthOutcome { success, noScreenLock, canceled, interrupted, lockedOut, failed }
