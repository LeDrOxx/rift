import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'models.dart';
import 'file_icons.dart';
import 'rpc_client.dart';
import 'storage.dart';
import 'host.dart';

typedef Pairing = ({String host, String token, String? ip});

class PairingNotifier extends AsyncNotifier<Pairing?> {
  @override
  Future<Pairing?> build() => PairingStore.load();

  Future<void> pair(String host, String code, String deviceName, {String? ip}) async {
    final token = await RiftClient.pair(host: host, code: code, deviceName: deviceName, ip: ip);
    await PairingStore.save(host, token, ip);
    state = AsyncData((host: host, token: token, ip: ip));
  }

  Future<void> unpair() async {
    await PairingStore.clear();
    Host.clear();
    state = const AsyncData(null);
  }
}

final pairingProvider = AsyncNotifierProvider<PairingNotifier, Pairing?>(PairingNotifier.new);

/// The live connection to the Mac (null until paired).
final clientProvider = Provider<RiftClient?>((ref) {
  final p = ref.watch(pairingProvider).value;
  if (p == null) return null;
  final c = RiftClient(host: p.host, token: p.token, ip: p.ip);
  FileIcons.instance.attach(c);
  unawaited(c.start());
  ref.onDispose(() {
    FileIcons.instance.attach(null);
    c.dispose();
  });
  return c;
});

class ConnStateNotifier extends Notifier<ConnState> {
  @override
  ConnState build() {
    final c = ref.watch(clientProvider);
    if (c == null) return ConnState.idle;
    void listener() => state = c.state;
    c.addListener(listener);
    ref.onDispose(() => c.removeListener(listener));
    return c.state;
  }
}

final connStateProvider = NotifierProvider<ConnStateNotifier, ConnState>(ConnStateNotifier.new);

/// Quota state: initial value from hello, then live `quota.state` events.
class QuotaNotifier extends Notifier<QuotaState> {
  @override
  QuotaState build() {
    final c = ref.watch(clientProvider);
    final conn = ref.watch(connStateProvider);
    if (c == null) return QuotaState.ok;
    final sub = c.events.where((e) => e.type == 'quota.state').listen((e) => state = QuotaState.fromJson(e.map));
    ref.onDispose(sub.cancel);
    if (conn == ConnState.connected) return QuotaState.fromJson((c.hello['quota'] as Map?)?.cast<String, dynamic>());
    return stateOrNull ?? QuotaState.ok;
  }
}

final quotaProvider = NotifierProvider<QuotaNotifier, QuotaState>(QuotaNotifier.new);

/// Agent settings (permission mode, auto reload, notifications…), refreshed on connect.
class SettingsNotifier extends Notifier<Map<String, dynamic>> {
  @override
  Map<String, dynamic> build() {
    final c = ref.watch(clientProvider);
    ref.watch(connStateProvider);
    if (c != null) {
      // Another screen (VS Code, or Settings vs the chat bell) changed a setting.
      final sub = c.events.where((e) => e.type == 'settings.changed').listen((e) => state = Map<String, dynamic>.from(e.map));
      ref.onDispose(sub.cancel);
    }
    final s = c?.hello['settings'];
    return s is Map ? Map<String, dynamic>.from(s) : const {};
  }

  bool get muted => state['notifications'] == false;

  Future<void> toggleMute() => set({'notifications': muted});

  Future<void> set(Map<String, dynamic> patch) async {
    final c = ref.read(clientProvider);
    if (c == null) return;
    final r = await c.call('settings.set', patch);
    state = Map<String, dynamic>.from(r as Map);
  }
}

final settingsProvider = NotifierProvider<SettingsNotifier, Map<String, dynamic>>(SettingsNotifier.new);

/// What the preview tab shows: `mobile` (simulators/emulators), `web` (Rift's Chrome) or `both`.
/// Picked once at onboarding and changeable in Settings; stored on the Mac so every screen agrees.
final previewModeProvider = Provider<String>((ref) {
  final m = ref.watch(settingsProvider)['previewMode'];
  return m is String && const ['mobile', 'web', 'both'].contains(m) ? m : 'mobile';
});

/// True when the agent supports preview modes and the user hasn't picked one yet.
final needsOnboardingProvider = Provider<bool>((ref) {
  final s = ref.watch(settingsProvider);
  return s.containsKey('previewMode') && s['previewMode'] == null;
});

/// Plan usage windows (5-hour, weekly…): fetched on connect, pushed by the agent after each turn,
/// and refreshed every 2 minutes while connected.
class UsageNotifier extends Notifier<UsageSnapshot?> {
  @override
  UsageSnapshot? build() {
    final c = ref.watch(clientProvider);
    final conn = ref.watch(connStateProvider);
    if (c == null || conn != ConnState.connected) return stateOrNull;
    final sub = c.events.where((e) => e.type == 'usage.updated').listen((e) => _accept(UsageSnapshot.fromJson(e.map)));
    final timer = Timer.periodic(const Duration(minutes: 2), (_) => refresh());
    ref.onDispose(() {
      sub.cancel();
      timer.cancel();
    });
    Future.microtask(refresh);
    return stateOrNull;
  }

  Future<void> refresh({bool force = false}) async {
    final c = ref.read(clientProvider);
    if (c == null || !c.connected) return;
    try {
      final r = await c.call('usage.get', {'force': force});
      _accept(UsageSnapshot.fromJson(Map<String, dynamic>.from(r as Map)));
    } catch (_) {}
  }

  /// Pushes and `usage.get` replies can arrive out of order (e.g. around a reconnect): never let an
  /// older reading replace a newer one.
  void _accept(UsageSnapshot next) {
    final cur = stateOrNull;
    if (cur != null && cur.available && next.fetchedAt < cur.fetchedAt) return;
    state = next;
  }
}

final usageProvider = NotifierProvider<UsageNotifier, UsageSnapshot?>(UsageNotifier.new);
