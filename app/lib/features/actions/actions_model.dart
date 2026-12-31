import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/app_icons.dart';
import '../../core/host.dart';
import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/rpc_client.dart';

/// The current or last run of an action.
class ActionRun {
  const ActionRun({required this.state, required this.startedAt, this.endedAt, this.error, this.warning, this.window = false, this.input = false, this.waiting = false});
  final String state; // running | done | failed | stopped
  final int startedAt;
  final int? endedAt;
  final String? error;

  /// What the script turned out to need, also while it still runs.
  final String? warning;

  /// It runs in a terminal window.
  final bool window;

  /// It can be typed into from here.
  final bool input;

  /// It seems to have asked something and to wait for the answer.
  final bool waiting;

  static ActionRun? fromJson(Object? j) => j is Map
      ? ActionRun(state: j['state'] as String? ?? 'done', startedAt: (j['startedAt'] as num?)?.toInt() ?? 0, endedAt: (j['endedAt'] as num?)?.toInt(), error: j['error'] as String?, warning: j['warning'] as String?, window: j['window'] == true, input: j['input'] == true, waiting: j['waiting'] == true)
      : null;
}

/// A saved one-tap job on the computer (`actions.list`).
class RiftAction {
  const RiftAction({
    this.id,
    required this.name,
    this.icon = 'bolt',
    required this.kind,
    this.control,
    this.arg,
    this.script,
    this.file,
    this.shortcut,
    this.cwd,
    this.timeoutSec,
    this.window = false,
    this.confirm = false,
    this.pinned = false,
    this.widget = false,
    this.draft = false,
    this.run,
  });

  /// Null while it hasn't been saved.
  final String? id;
  final String name;
  final String icon;
  final String kind; // control | script | shortcut
  final String? control;
  final String? arg;
  final String? script;

  /// The user's own script file on the computer, run instead of [script]. Linked in Rift Desktop.
  final String? file;
  final String? shortcut;
  final String? cwd;

  /// Scripts only; null for no limit.
  final int? timeoutSec;

  /// Scripts only: runs in a terminal window on the computer's screen.
  final bool window;
  final bool confirm;
  final bool pinned;
  final bool widget;
  final bool draft;
  final ActionRun? run;

  /// What a control changes on the computer, as it is now; null when there is no such thing to show.
  /// [on]: the control has already done its job (muted, locked, display off, at that volume).
  ({bool on, String label})? live(ControlState s) => switch (control) {
        'mute' when s.muted != null => (on: s.muted!, label: s.muted! ? 'Muted' : 'Sound on'),
        'lock' when s.locked != null => (on: s.locked!, label: s.locked! ? 'Locked' : 'Unlocked'),
        'displayOff' when s.displayOff != null => (on: s.displayOff!, label: s.displayOff! ? 'Display off' : 'Display on'),
        'volume' || 'volumeUp' || 'volumeDown' when s.volume != null => (on: s.muted != true && '${s.volume}' == arg, label: s.muted == true ? 'Now muted' : 'Now at ${s.volume}%'),
        _ => null,
      };

  /// Works one way only: Rift can lock the computer, but unlocking takes someone in front of it.
  bool get oneWay => control == 'lock' || control == 'displayOff';

  /// Each run changes something a bit more, so taps count while the last one is still at work.
  bool get stepped => control == 'volumeUp' || control == 'volumeDown';

  bool get running => run?.state == 'running';

  factory RiftAction.fromJson(Map<String, dynamic> j) => RiftAction(
        id: j['id'] as String,
        name: j['name'] as String? ?? '',
        icon: j['icon'] as String? ?? 'bolt',
        kind: j['kind'] as String? ?? 'script',
        control: j['control'] as String?,
        arg: j['arg'] as String?,
        script: j['script'] as String?,
        file: j['file'] as String?,
        shortcut: j['shortcut'] as String?,
        cwd: j['cwd'] as String?,
        timeoutSec: (j['timeoutSec'] as num?)?.toInt(),
        window: j['window'] == true,
        confirm: j['confirm'] == true,
        pinned: j['pinned'] == true,
        widget: j['widget'] == true,
        draft: j['draft'] == true,
        run: ActionRun.fromJson(j['run']),
      );

  RiftAction withRun(ActionRun? run) => _copy(run: run, pinned: pinned);
  RiftAction onHome(bool pinned) => _copy(run: run, pinned: pinned);

  RiftAction _copy({required ActionRun? run, required bool pinned}) => RiftAction(
        id: id, name: name, icon: icon, kind: kind, control: control, arg: arg, script: script, file: file, shortcut: shortcut, cwd: cwd,
        timeoutSec: timeoutSec, window: window, confirm: confirm, pinned: pinned, widget: widget, draft: draft, run: run,
      );

  /// What it does, in a few words.
  String get summary => switch (kind) {
        'control' => switch (control) {
            'volume' => 'Set the volume to $arg%',
            'openApp' => 'Open an app',
            'openUrl' => arg ?? 'Open a web page',
            // "Lock" under "Lock" says nothing.
            _ => controlInfo(control).label == name ? 'On your ${Host.word}' : controlInfo(control).label,
          },
        'shortcut' => 'Shortcut: $shortcut',
        _ when file != null => baseName(file!),
        _ => 'Script${cwd != null ? ' in ${baseName(cwd!)}' : ''}',
      };
}

/// The computer's sound, lock and display now. A field is null when the computer can't tell.
class ControlState {
  const ControlState({this.muted, this.volume, this.locked, this.displayOff});
  final bool? muted;
  final int? volume;
  final bool? locked;
  final bool? displayOff;

  factory ControlState.fromJson(Object? j) => j is Map
      ? ControlState(muted: j['muted'] as bool?, volume: (j['volume'] as num?)?.toInt(), locked: j['locked'] as bool?, displayOff: j['displayOff'] as bool?)
      : const ControlState();
}

typedef ControlInfo = ({String label, String icon});

/// Names and icons of the built-in controls.
ControlInfo controlInfo(String? control) => switch (control) {
      'lock' => (label: 'Lock', icon: 'lock'),
      'displayOff' => (label: 'Display off', icon: 'monitor'),
      'sleep' => (label: 'Sleep', icon: 'power'),
      'volume' => (label: 'Set volume', icon: 'volume'),
      'volumeUp' => (label: 'Volume up', icon: 'volume-plus'),
      'volumeDown' => (label: 'Volume down', icon: 'volume-minus'),
      'mute' => (label: 'Mute or unmute', icon: 'volume-off'),
      'openApp' => (label: 'Open app', icon: 'external-link'),
      'openUrl' => (label: 'Open web page', icon: 'globe'),
      'restart' => (label: 'Restart', icon: 'refresh'),
      'shutdown' => (label: 'Shut down', icon: 'power'),
      _ => (label: 'Control', icon: 'bolt'),
    };

/// The controls to choose from, by what they are about. Opening apps and websites is asked separately.
const controlGroups = <String, List<String>>{
  'Sound': ['mute', 'volumeUp', 'volumeDown', 'volume'],
  'Screen and power': ['lock', 'displayOff', 'sleep', 'restart', 'shutdown'],
};

/// The agent always asks before these: Rift loses the computer until someone goes to it.
bool cutsConnection(String? control) => const {'sleep', 'restart', 'shutdown'}.contains(control);

/// Icons an action can use, by their name in the shared set. The widgets draw the same ones.
const actionIcons = <String, AppIconData>{
  'bolt': AppIcons.bolt,
  'terminal': AppIcons.terminal,
  'play': AppIcons.play,
  'refresh': AppIcons.refresh,
  'trash': AppIcons.trash,
  'wrench': AppIcons.wrench,
  'cloud-upload': AppIcons.cloudUpload,
  'cloud-download': AppIcons.cloudDownload,
  'archive': AppIcons.archive,
  'folder': AppIcons.folder,
  'globe': AppIcons.globe,
  'external-link': AppIcons.externalLink,
  'layers': AppIcons.layers,
  'shield': AppIcons.shield,
  'camera': AppIcons.camera,
  'bell': AppIcons.bell,
  'home': AppIcons.home,
  'lock': AppIcons.lock,
  'monitor': AppIcons.monitor,
  'power': AppIcons.power,
  'volume': AppIcons.volume,
  'volume-minus': AppIcons.volumeMinus,
  'volume-plus': AppIcons.volumePlus,
  'volume-off': AppIcons.volumeOff,
};

/// What each icon stands for (the same words as Rift Desktop).
const actionIconNames = <String, String>{
  'bolt': 'Quick', 'terminal': 'Terminal', 'play': 'Start', 'refresh': 'Restart', 'trash': 'Clean up', 'wrench': 'Fix', 'cloud-upload': 'Upload', 'cloud-download': 'Download',
  'archive': 'Backup', 'folder': 'Files', 'globe': 'Web', 'external-link': 'Open', 'layers': 'Build', 'shield': 'Security', 'camera': 'Capture', 'bell': 'Alert', 'home': 'Home',
  'lock': 'Lock', 'monitor': 'Display', 'power': 'Power', 'volume': 'Sound', 'volume-minus': 'Quieter', 'volume-plus': 'Louder', 'volume-off': 'Mute',
};

AppIconData actionIcon(String name) => actionIcons[name] ?? AppIcons.bolt;

class ActionsState {
  const ActionsState({this.actions, this.live = const ControlState(), this.controls = const [], this.shell = 'zsh', this.shortcuts = false, this.window = false, this.error});

  /// Null until loaded.
  final List<RiftAction>? actions;
  final ControlState live;
  final List<String> controls;
  final String shell;
  final bool shortcuts;

  /// Whether the computer can run a script in a terminal window.
  final bool window;
  final Object? error;

  RiftAction? byId(String? id) => actions?.where((a) => a.id == id).firstOrNull;

  ActionsState _with({List<RiftAction>? actions, ControlState? live, Object? error}) =>
      ActionsState(actions: actions ?? this.actions, live: live ?? this.live, controls: controls, shell: shell, shortcuts: shortcuts, window: window, error: error);
}

/// The computer's actions, kept current by `actions.changed`, `action.state` and `controls.state`.
class ActionsNotifier extends Notifier<ActionsState> {
  @override
  ActionsState build() {
    final c = ref.watch(clientProvider);
    final conn = ref.watch(connStateProvider);
    if (c == null) return const ActionsState();
    final sub = c.events.listen(_onEvent);
    ref.onDispose(sub.cancel);
    if (conn == ConnState.connected && Host.supports('actions')) Future.microtask(refresh);
    return stateOrNull ?? const ActionsState();
  }

  RiftClient get _c => ref.read(clientProvider) ?? (throw RpcException('OFFLINE', 'Not connected'));

  void _onEvent(RiftEvent e) {
    if (e.type == 'actions.changed') {
      unawaited(refresh());
    } else if (e.type == 'controls.state') {
      state = state._with(live: ControlState.fromJson(e.data), error: state.error);
    } else if (e.type == 'action.state') {
      final was = state.byId(e.map['id'] as String?);
      final run = ActionRun.fromJson(e.map['run']);
      if (was == null || run == null) return;
      if (was.running && run.state != 'running') {
        unawaited(run.state == 'failed' ? HapticFeedback.heavyImpact() : HapticFeedback.lightImpact());
      }
      _put(was.withRun(run));
    }
  }

  void _put(RiftAction a) => state = state._with(actions: [for (final x in state.actions ?? const <RiftAction>[]) x.id == a.id ? a : x]);

  Future<void> refresh() async {
    final c = ref.read(clientProvider);
    if (c == null || !c.connected) return;
    try {
      final r = Map<String, dynamic>.from(await c.call('actions.list') as Map);
      if (!ref.mounted) return;
      state = ActionsState(
        actions: [for (final a in r['actions'] as List) RiftAction.fromJson(Map<String, dynamic>.from(a as Map))],
        live: ControlState.fromJson(r['state']),
        controls: [for (final x in (r['controls'] as List?) ?? const []) '$x'],
        shell: r['shell'] as String? ?? 'zsh',
        shortcuts: r['shortcuts'] == true,
        window: r['window'] == true,
      );
    } catch (e) {
      if (ref.mounted) state = state._with(error: e);
    }
  }

  Future<void> run(RiftAction a, {bool confirmed = false}) async {
    final r = await _c.call('actions.run', {
      'id': a.id,
      if (confirmed) 'confirmed': true,
      // The opposite of what the user sees, not of whatever it is by then.
      if (a.control == 'mute' && state.live.muted != null) 'on': !state.live.muted!,
    });
    // A quick action can be over before this reply: only fill in a run we haven't heard about.
    final next = RiftAction.fromJson(Map<String, dynamic>.from(r as Map));
    final known = state.byId(a.id)?.run?.startedAt ?? 0;
    if (ref.mounted && (next.run?.startedAt ?? 0) > known) _put(next);
  }

  /// [close]: also the terminal window it runs in.
  Future<void> stop(String id, {bool close = false}) => _c.call('actions.stop', {'id': id, if (close) 'close': true}, const Duration(seconds: 15));

  /// Types into a script in a terminal window.
  Future<void> type(String id, String text) => _c.call('actions.input', {'id': id, 'text': text});

  Future<RiftAction> save(Map<String, dynamic> fields) async {
    final r = await _c.call('actions.save', fields);
    await refresh();
    return RiftAction.fromJson(Map<String, dynamic>.from(r as Map));
  }

  Future<void> delete(String id) async {
    await _c.call('actions.delete', {'id': id});
    await refresh();
  }

  /// Puts the actions in this order: first the ones on Home, then the others.
  Future<void> arrange(List<RiftAction> home, List<RiftAction> others) async {
    final drafts = [...?state.actions?.where((a) => a.draft)];
    final next = [for (final a in home) a.onHome(true), for (final a in others) a.onHome(false), ...drafts];
    state = state._with(actions: next);
    try {
      await _c.call('actions.reorder', {'ids': [for (final a in next) a.id], 'pinned': [for (final a in home) a.id]});
    } catch (_) {
      // Back to what the computer has.
      unawaited(refresh());
      rethrow;
    }
  }
}

final actionsProvider = NotifierProvider<ActionsNotifier, ActionsState>(ActionsNotifier.new);

/// An action to show, from a `rift://action/<id>` link (a widget tile or a notification).
class LinkedAction extends Notifier<String?> {
  @override
  String? build() => null;
  void open(String id) => state = id;
  void clear() => state = null;
}

final linkedActionProvider = NotifierProvider<LinkedAction, String?>(LinkedAction.new);

/// The terminal scripts open in on the computer.
String get terminalWord => Host.os == 'win32' ? 'PowerShell' : 'Terminal';
