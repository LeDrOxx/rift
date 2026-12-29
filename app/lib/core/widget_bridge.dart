import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/actions/actions_model.dart';
import 'providers.dart';
import 'rpc_client.dart';
import 'storage.dart';

/// Keeps the home screen widget (native code on both platforms) up to date: which tiles it shows
/// and how it reaches the computer. It gets its own token, which can only run widget actions.
class WidgetBridge {
  WidgetBridge(this._ref) {
    Prefs.lockChanged.addListener(sync);
    _ref.onDispose(() => Prefs.lockChanged.removeListener(sync));
    _ref.listen(actionsProvider, (_, _) => sync());
    _ref.listen(pairingProvider, (_, p) {
      if (!p.isLoading && p.value == null) unawaited(_clear());
    });
  }

  static const _channel = MethodChannel('rift/widget');
  final Ref _ref;
  Future<void> _busy = Future.value();
  String? _sent;

  /// Issued once per launch, so opening Rift always repairs a widget whose token stopped working.
  ({String host, String token})? _token;

  /// Tiles only open Rift when the app is locked or the action asks first. `run` is what the tile marks:
  /// a script that is running, or anything that failed. Pure, for tests.
  static List<Map<String, Object?>> tiles(List<RiftAction> actions, {required bool locked}) => [
        for (final a in actions.where((a) => a.widget && !a.draft).take(8))
          {'id': a.id, 'name': a.name, 'icon': actionIcons.containsKey(a.icon) ? a.icon : 'bolt', 'open': locked || a.confirm, 'run': ?_mark(a)},
      ];

  /// Controls are over before a widget could show them running.
  static String? _mark(RiftAction a) => switch (a.run?.state) { 'failed' => 'failed', 'running' when a.kind != 'control' => 'running', _ => null };

  /// Safe to call often: runs one at a time and only sends changes.
  Future<void> sync() => _busy = _busy.then((_) => _sync()).catchError((_) {
        // No widget support on this phone, or offline: the next change tries again.
      });

  Future<void> _sync() async {
    final c = _ref.read(clientProvider);
    final p = _ref.read(pairingProvider).value;
    final actions = _ref.read(actionsProvider).actions;
    if (c == null || p == null || actions == null || !c.connected) return;
    final list = tiles(actions, locked: await Prefs.faceIdLock() == true);
    // Nothing for the widget: don't leave a token on the phone's home screen for it.
    if (list.isEmpty) {
      if (_sent != '') await _channel.invokeMethod<void>('clear');
      _sent = '';
      return;
    }
    var t = _token;
    if (t == null || t.host != p.host) {
      final r = await c.call('actions.widgetToken') as Map;
      t = _token = (host: p.host, token: r['token'] as String);
    }
    // The IP the app itself connects to; a local agent (simulator testing) has no use for it.
    final ip = wsUri(p.host).scheme == 'wss' ? c.ip : null;
    final config = {'url': _httpUrl(p.host), 'ip': ?ip, 'token': t.token, 'tiles': list};
    final json = jsonEncode(config);
    if (json == _sent) return;
    // `at`: the widget keeps what it learned by itself later than this.
    await _channel.invokeMethod<void>('save', jsonEncode({...config, 'at': DateTime.now().millisecondsSinceEpoch}));
    _sent = json;
  }

  static String _httpUrl(String host) {
    final u = wsUri(host);
    return u.replace(scheme: u.scheme == 'ws' ? 'http' : 'https', path: '/actions/run').toString();
  }

  Future<void> _clear() async {
    _token = null;
    _sent = null;
    try {
      await _channel.invokeMethod<void>('clear');
    } catch (_) {
      /* no widget support */
    }
  }
}

final widgetBridgeProvider = Provider<WidgetBridge>(WidgetBridge.new);
