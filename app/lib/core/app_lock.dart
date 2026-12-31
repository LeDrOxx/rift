import 'dart:async';

import 'package:flutter/widgets.dart';

import 'biometrics.dart';

/// Whether Rift is locked, and when to ask for Face ID, a fingerprint or the screen lock.
///
/// Rules that keep it safe and out of loops:
/// - Only a success opens it, or a phone with no screen lock at all. Cancelling, leaving or an error
///   keeps it locked.
/// - It asks by itself once each time Rift comes to the front. After a "Cancel" it waits for the
///   button: the system's prompt itself makes the app inactive and resumed again, so asking on every
///   resume would never end.
/// - It only asks while Rift is in front. Android drops a prompt made while the app is being hidden
///   and never answers.
class AppLock extends ChangeNotifier {
  AppLock({required this.enabled, required this.prompt, Future<bool> Function()? ready, Future<void> Function()? dismiss, DateTime Function()? now})
      : _ready = ready ?? (() async => true),
        _dismiss = dismiss ?? (() async {}),
        _now = now ?? DateTime.now;

  /// Whether the user turned the lock on.
  final Future<bool> Function() enabled;

  /// Shows the system's prompt.
  final Future<AuthOutcome> Function() prompt;

  /// Whether the system would show a prompt right now.
  final Future<bool> Function() _ready;

  /// Closes a prompt that never answered.
  final Future<void> Function() _dismiss;
  final DateTime Function() _now;

  /// Time away after which Rift locks again.
  static const grace = Duration(seconds: 60);

  bool get locked => _locked;
  bool _locked = true;

  /// Ready for a tap on the unlock button (not before knowing whether the lock is even on).
  bool get canAsk => _known;
  bool _known = false;

  /// Why the last try didn't work, when there's something to say.
  String? get problem => _problem;
  String? _problem;

  bool _front = true;
  bool _declined = false;
  DateTime? _awaySince;

  /// The try in progress; null when none is.
  Object? _attempt;

  /// Rift was hidden during the current try, by the prompt itself (older Android's PIN screen) or
  /// because the user left.
  bool _leftDuring = false;
  bool _disposed = false;

  void start(AppLifecycleState? state) {
    _front = state == null || state == AppLifecycleState.resumed;
    unawaited(_ask());
  }

  void onLifecycle(AppLifecycleState s) {
    if (s != AppLifecycleState.resumed) {
      _front = false;
      // Only `paused` counts as leaving: a prompt or the notification shade makes it `inactive`,
      // and coming back passes through `hidden` and `inactive` again.
      if (s == AppLifecycleState.paused) {
        if (_attempt != null) {
          _leftDuring = true;
        } else {
          _awaySince ??= _now();
          _declined = false;
        }
      }
      return;
    }
    _front = true;
    final since = _awaySince;
    _awaySince = null;
    if (since != null && _now().difference(since) > grace && !_locked) {
      _locked = true;
      _changed();
    }
    if (_locked && !_declined) unawaited(_ask());
  }

  /// The chat floats in a small window (Android): time spent there counts as time away.
  void onFloating() => _awaySince ??= _now();

  /// The unlock button.
  Future<void> unlock() async {
    // The system's prompt covers the button, so a tap during a try means that prompt is gone.
    if (_attempt != null) {
      _attempt = null;
      await _dismiss();
    }
    _declined = false;
    await _ask();
  }

  Future<void> _ask() async {
    if (_attempt != null || !_locked || _disposed) return;
    final attempt = _attempt = Object();
    _leftDuring = false;
    var again = false;
    try {
      if (!await enabled()) {
        if (_mine(attempt)) _locked = false;
        return;
      }
      if (!_mine(attempt)) return;
      _known = true;
      _problem = null;
      _changed();
      // Not in front (yet): the next `resumed` asks.
      if (!await _inFront(attempt)) return;
      final outcome = await prompt();
      if (!_mine(attempt)) return;
      switch (outcome) {
        case AuthOutcome.success || AuthOutcome.noScreenLock:
          _locked = false;
        case AuthOutcome.canceled:
          _declined = true;
        case AuthOutcome.interrupted:
          // Left and already back before this answer: no `resumed` is coming to ask again.
          again = _leftDuring && _front;
        case AuthOutcome.lockedOut:
          _declined = true;
          _problem = 'Too many tries. Wait a moment, then try again.';
        case AuthOutcome.failed:
          _declined = true;
          _problem = "That didn't work. Try again, or close Rift and open it again.";
      }
    } catch (_) {
      if (_mine(attempt)) {
        _declined = true;
        _known = true;
      }
    } finally {
      if (_mine(attempt)) {
        _attempt = null;
        _changed();
        if (again) unawaited(_ask());
      }
    }
  }

  /// Flutter can say `resumed` slightly before Android is ready to show a prompt.
  Future<bool> _inFront(Object attempt) async {
    for (var i = 0; i < 20 && _front && _mine(attempt); i++) {
      if (await _ready()) return _front && _mine(attempt);
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    return false;
  }

  bool _mine(Object attempt) => identical(_attempt, attempt) && !_disposed;

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
