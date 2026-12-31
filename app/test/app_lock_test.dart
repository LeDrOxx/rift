import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_auth/local_auth.dart';
import 'package:rift/core/app_lock.dart';
import 'package:rift/core/biometrics.dart';

const _in = AppLifecycleState.resumed, _dim = AppLifecycleState.inactive, _hid = AppLifecycleState.hidden, _out = AppLifecycleState.paused;

class _Phone {
  _Phone(this.async, {this.on = true}) {
    lock = AppLock(
      enabled: () async => on,
      prompt: () {
        asked++;
        return (_answer = Completer<AuthOutcome>()).future;
      },
      ready: () async => ready,
      dismiss: () async => dismissed++,
      now: () => DateTime(2026).add(async.elapsed),
    );
    lock.start(_in);
    async.flushMicrotasks();
  }
  final FakeAsync async;
  final bool on;
  bool ready = true;
  int asked = 0, dismissed = 0;
  late final AppLock lock;
  late Completer<AuthOutcome> _answer;

  void answer(AuthOutcome o) {
    _answer.complete(o);
    async.flushMicrotasks();
  }

  void go(List<AppLifecycleState> states) {
    for (final s in states) {
      lock.onLifecycle(s);
      async.flushMicrotasks();
    }
  }

  void leave() => go([_dim, _hid, _out]);
  void back() => go([_hid, _dim, _in]);
  void wait(int s) => async.elapse(Duration(seconds: s));
}

void main() {
  void phone(String name, void Function(_Phone p) body, {bool on = true}) => test(name, () => fakeAsync((a) => body(_Phone(a, on: on))));

  phone('off: opens without asking', on: false, (p) {
    expect((p.lock.locked, p.asked), (false, 0));
    p.leave();
    p.wait(300);
    p.back();
    expect((p.lock.locked, p.asked), (false, 0));
  });

  phone('only a success opens it', (p) {
    for (final o in [AuthOutcome.canceled, AuthOutcome.failed, AuthOutcome.lockedOut, AuthOutcome.interrupted]) {
      p.answer(o);
      expect(p.lock.locked, true, reason: '$o');
      p.lock.unlock();
      p.async.flushMicrotasks();
    }
    p.answer(AuthOutcome.success);
    expect(p.lock.locked, false);
  });

  phone('cancelling never asks again by itself, whichever order the system reports it in', (p) {
    p.go([_dim]);
    p.answer(AuthOutcome.canceled);
    p.go([_in, _dim, _in]);
    expect((p.asked, p.lock.locked), (1, true));

    p.lock.unlock();
    p.async.flushMicrotasks();
    p.go([_dim, _in]);
    p.answer(AuthOutcome.canceled);
    p.wait(5);
    expect(p.asked, 2);
  });

  phone('a PIN screen that hides Rift (older Android) neither loops nor locks again, however long it takes', (p) {
    p.leave();
    p.wait(90);
    p.answer(AuthOutcome.success);
    p.back();
    expect((p.lock.locked, p.asked), (false, 1));

    p.leave();
    p.wait(90);
    p.back();
    expect((p.lock.locked, p.asked), (true, 2));
    p.leave();
    p.answer(AuthOutcome.canceled);
    p.back();
    expect((p.lock.locked, p.asked), (true, 2));
  });

  phone('leaving while it asks keeps it locked, and it asks once on return', (p) {
    p.leave();
    p.answer(AuthOutcome.interrupted);
    p.back();
    expect((p.lock.locked, p.asked), (true, 2));

    // The answer comes only after Rift is back.
    p.leave();
    p.back();
    p.answer(AuthOutcome.interrupted);
    expect((p.lock.locked, p.asked), (true, 3));
  });

  phone('interrupted without leaving waits for the button', (p) {
    p.answer(AuthOutcome.interrupted);
    p.wait(5);
    expect(p.asked, 1);
  });

  phone('locks after a minute away, not before', (p) {
    p.answer(AuthOutcome.success);
    p.leave();
    p.wait(30);
    p.back();
    p.go([_dim, _in]);
    expect((p.lock.locked, p.asked), (false, 1));
    p.leave();
    p.wait(61);
    p.back();
    expect((p.lock.locked, p.asked), (true, 2));
  });

  phone('time in the floating window counts as away', (p) {
    p.answer(AuthOutcome.success);
    p.go([_dim]);
    p.lock.onFloating();
    p.wait(61);
    p.go([_in]);
    expect(p.lock.locked, true);
  });

  phone('never asks while hidden; asks once in front', (p) {
    p.answer(AuthOutcome.success);
    p.leave();
    p.wait(61);
    p.ready = false;
    p.back();
    p.leave(); // e.g. the screen went off again right away
    p.wait(3);
    expect(p.asked, 1);
    p.ready = true;
    p.back();
    expect(p.asked, 2);
  });

  phone('waits for Android to be ready', (p) {
    p.answer(AuthOutcome.canceled);
    p.ready = false;
    p.lock.unlock();
    p.wait(1);
    expect(p.asked, 1);
    p.ready = true;
    p.wait(1);
    expect(p.asked, 2);
  });

  phone('the button works even when a prompt never answered', (p) {
    final lost = p._answer;
    p.lock.unlock();
    p.async.flushMicrotasks();
    expect((p.asked, p.dismissed), (2, 1));
    // A late answer to the lost one changes nothing.
    lost.complete(AuthOutcome.success);
    p.async.flushMicrotasks();
    expect(p.lock.locked, true);
    p.answer(AuthOutcome.success);
    expect(p.lock.locked, false);
  });

  test('only a phone without any screen lock skips the prompt', () {
    final open = [for (final c in LocalAuthExceptionCode.values) if (Biometrics.outcomeOf(c) == AuthOutcome.noScreenLock) c];
    expect(open, [LocalAuthExceptionCode.noCredentialsSet, LocalAuthExceptionCode.noBiometricsEnrolled, LocalAuthExceptionCode.noBiometricHardware]);
    expect(LocalAuthExceptionCode.values.map(Biometrics.outcomeOf), isNot(contains(AuthOutcome.success)));
  });
}
