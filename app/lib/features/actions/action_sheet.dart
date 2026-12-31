import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/app_icons.dart';
import '../../core/errors.dart';
import '../../core/host.dart';
import '../../core/providers.dart';
import '../../core/rpc_client.dart' show ConnState;
import '../../core/theme.dart';
import '../../core/widgets.dart';
import '../chat/general_chat_screen.dart' show agoLabel;
import 'action_editor.dart';
import 'actions_model.dart';

/// Runs an action, asking first when it wants that.
Future<void> runAction(BuildContext context, WidgetRef ref, RiftAction a) async {
  if (a.draft) return openActionEditor(context, action: a);
  if (a.oneWay && a.live(ref.read(actionsProvider).live)?.on == true) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(duration: const Duration(seconds: 3), content: Text(a.control == 'lock' ? 'Already locked. Unlock it at your ${Host.word}.' : 'The display is already off. Wake it at your ${Host.word}.')));
    return;
  }
  if (a.confirm) {
    final body = switch (a.control) {
      'sleep' => "Rift can't reach your ${Host.word} again until someone wakes it.",
      'restart' => "Open apps close, and Rift can't reach your ${Host.word} again until someone signs in on it.",
      'shutdown' => "Open apps close, and Rift can't reach your ${Host.word} again until someone turns it on and signs in.",
      _ => 'This runs on your ${Host.word} right away.',
    };
    if (!await confirm(context, 'Run "${a.name}"?', body, ok: 'Run', destructive: cutsConnection(a.control))) return;
  }
  try {
    unawaited(HapticFeedback.selectionClick());
    await ref.read(actionsProvider.notifier).run(a, confirmed: a.confirm);
  } catch (e) {
    if (context.mounted) showError(context, e);
  }
}

/// Stops an action. For one in a Terminal window, asks whether that should close too.
Future<void> stopAction(BuildContext context, WidgetRef ref, RiftAction a) async {
  var close = false;
  // On Windows the window goes with the script.
  if (a.run?.window == true && Host.os == 'darwin') {
    final answer = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Stop "${a.name}"?'),
        content: Text('It runs in a $terminalWord window on your ${Host.word}. Close that window too?'),
        actionsOverflowButtonSpacing: 4,
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Stop, keep window')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Stop and close window')),
        ],
      ),
    );
    if (answer == null || !context.mounted) return;
    close = answer;
  }
  try {
    await ref.read(actionsProvider.notifier).stop(a.id!, close: close);
  } catch (e) {
    if (context.mounted) showError(context, e);
  }
}

(Color, String) runLabel(ActionRun? r) => switch (r?.state) {
      'running' when r!.waiting => (RiftColors.warning, 'Waiting for your answer'),
      'running' when r!.warning != null => (RiftColors.error, 'Running · needs attention'),
      'done' when r!.warning != null => (RiftColors.error, 'Done · needs attention'),
      'running' => (RiftColors.added, 'Running…'),
      'done' => (RiftColors.textDim, 'Done${r!.endedAt != null ? ' · ${agoLabel(r.endedAt!)}' : ''}'),
      'failed' => (RiftColors.error, 'Failed${r!.endedAt != null ? ' · ${agoLabel(r.endedAt!)}' : ''}'),
      'stopped' => (RiftColors.textDim, 'Stopped'),
      _ => (RiftColors.textDim, 'Not run yet'),
    };

/// What to say about an action: a control's state now, or how a script's last run went.
(Color, String) actionStatus(RiftAction a, ControlState now) {
  final live = a.live(now);
  // The volume itself says more than "Running…" for a fraction of a second.
  final run = a.stepped && a.running && live != null ? null : a.run?.state;
  if (run == 'running' || run == 'failed' || (a.kind != 'control' && run != null)) return runLabel(a.run);
  if (live != null) return (live.on ? RiftColors.accentText : RiftColors.textDim, live.label);
  return (RiftColors.textDim, a.summary);
}

/// One action: run, stop, edit, and its output.
Future<void> showActionSheet(BuildContext context, String id) => showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: RiftColors.bg,
      builder: (_) => _AboveKeyboard(child: ActionSheetView(id: id)),
    );

/// Most of the screen, and all that is left of it while the keyboard is up.
class _AboveKeyboard extends StatelessWidget {
  const _AboveKeyboard({required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) {
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    return Padding(
      padding: EdgeInsets.only(top: keyboard > 0 ? MediaQuery.viewPaddingOf(context).top : 0, bottom: keyboard),
      child: FractionallySizedBox(heightFactor: keyboard > 0 ? 1 : 0.8, child: child),
    );
  }
}

class ActionSheetView extends ConsumerStatefulWidget {
  const ActionSheetView({super.key, required this.id});
  final String id;
  @override
  ConsumerState<ActionSheetView> createState() => _ActionSheetViewState();
}

class _ActionSheetViewState extends ConsumerState<ActionSheetView> {
  List<String>? _lines;

  /// The line a script hasn't finished, often a question, and whether it hides the answer.
  String _partial = '';
  bool _hidden = false;

  /// The run the lines belong to.
  int? _startedAt;
  final _reply = TextEditingController();
  final _replyFocus = FocusNode();
  StreamSubscription? _sub;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _sub?.cancel();
    _reply.dispose();
    _replyFocus.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final c = ref.read(clientProvider);
    // Opened from a widget, the sheet is there before the connection; build() calls again then.
    if (c == null || !c.connected) return;
    unawaited(_sub?.cancel());
    // Lines that arrive before the reply are already part of it.
    _sub = c.events.where((e) => e.map['id'] == widget.id).listen((e) {
      if (!mounted) return;
      if (e.type == 'action.log' && _lines != null) {
        setState(() {
          _lines!.addAll([for (final l in (e.map['lines'] as List?) ?? const []) '$l']);
          if (_lines!.length > 500) _lines!.removeRange(0, _lines!.length - 500);
          _partial = e.map['partial'] as String? ?? '';
          _hidden = e.map['hidden'] == true;
        });
      } else if (e.type == 'action.state' && (e.map['run'] as Map?)?['state'] == 'running') {
        // Also sent when a run gains a warning or can be typed into: only a new one starts empty.
        final started = ((e.map['run'] as Map)['startedAt'] as num?)?.toInt();
        if (started == _startedAt) return;
        setState(() {
          _startedAt = started;
          _lines = [];
          _partial = '';
          _hidden = false;
        });
      }
    });
    try {
      final r = await c.call('actions.log', {'id': widget.id}) as Map;
      if (mounted) {
        setState(() {
          _lines = [for (final l in r['lines'] as List) '$l'];
          _partial = r['partial'] as String? ?? '';
          _hidden = r['hidden'] == true;
          _startedAt = ((r['run'] as Map?)?['startedAt'] as num?)?.toInt();
        });
      }
    } catch (_) {
      if (mounted) setState(() => _lines = []);
    }
  }

  Future<void> _type(String text) async {
    try {
      await ref.read(actionsProvider.notifier).type(widget.id, text);
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  void _send() {
    final text = _reply.text;
    _reply.clear();
    _replyFocus.requestFocus();
    unawaited(_type('$text\r'));
  }

  Widget _replyBar() => Container(
        padding: EdgeInsets.fromLTRB(12, 8, 8, 8 + MediaQuery.paddingOf(context).bottom),
        decoration: const BoxDecoration(border: Border(top: BorderSide(color: RiftColors.border))),
        child: Row(children: [
          Expanded(
            child: TextField(
              controller: _reply,
              focusNode: _replyFocus,
              obscureText: _hidden,
              autocorrect: false,
              enableSuggestions: false,
              textCapitalization: TextCapitalization.none,
              smartDashesType: SmartDashesType.disabled,
              smartQuotesType: SmartQuotesType.disabled,
              textInputAction: TextInputAction.send,
              // Keeps the keyboard up for the next question.
              onEditingComplete: _send,
              style: const TextStyle(fontFamily: monoFont, fontSize: 14),
              decoration: InputDecoration(isDense: true, hintText: _hidden ? 'Hidden answer, such as a password' : 'Answer the script'),
            ),
          ),
          TextButton(onPressed: () => _type('\x03'), child: const Text('Ctrl-C')),
          IconButton.filled(tooltip: 'Send', icon: const AppIcon(AppIcons.send, size: 18), onPressed: _send),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    ref.listen(connStateProvider, (was, now) {
      if (now == ConnState.connected && was != now) _load();
    });
    final state = ref.watch(actionsProvider);
    final a = state.byId(widget.id);
    if (a == null) {
      final online = ref.watch(connStateProvider) == ConnState.connected;
      final problem = state.actions != null
          ? 'This action no longer exists'
          : online
              ? (state.error == null ? null : friendlyError(state.error!))
              : ref.watch(clientProvider)?.lastError;
      if (problem == null) return const Center(child: CircularProgressIndicator());
      return Center(child: Padding(padding: const EdgeInsets.all(32), child: Text(problem, textAlign: TextAlign.center, style: const TextStyle(color: RiftColors.textDim))));
    }
    final live = a.live(state.live);
    final (color, label) = a.kind == 'control' ? actionStatus(a, state.live) : runLabel(a.run);
    final done = a.oneWay && live?.on == true;
    final lines = [...?_lines, if (_partial.trim().isNotEmpty) _partial].reversed.toList();
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 8, 0),
        child: Row(children: [
          AppIcon(actionIcon(a.icon), color: RiftColors.accentText, size: 26),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(a.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
              Text(a.draft ? 'Draft by Claude' : a.summary, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5, color: RiftColors.textDim)),
            ]),
          ),
          IconButton(
            tooltip: 'Edit',
            icon: const AppIcon(AppIcons.edit, size: 20),
            onPressed: () => openActionEditor(context, action: a),
          ),
        ]),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
        child: Row(children: [
          Expanded(child: Text(label, style: TextStyle(fontSize: 13, color: color, fontWeight: FontWeight.w600))),
          if (a.running && !a.stepped)
            OutlinedButton.icon(
              onPressed: () => stopAction(context, ref, a),
              icon: const AppIcon(AppIcons.stop, size: 18, color: RiftColors.error),
              label: const Text('Stop'),
            )
          else
            FilledButton.icon(
              onPressed: done ? null : () => runAction(context, ref, a),
              icon: AppIcon(a.draft ? AppIcons.eye : a.control == 'mute' && live != null ? (live.on ? AppIcons.volume : AppIcons.volumeOff) : AppIcons.play, size: 18),
              label: Text(a.draft ? 'Review' : a.control == 'mute' && live != null ? (live.on ? 'Unmute' : 'Mute') : 'Run'),
            ),
        ]),
      ),
      if (a.run?.warning ?? (a.run?.state == 'failed' ? a.run?.error : null) case final problem?)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
          child: Align(alignment: Alignment.centerLeft, child: Text(problem, style: const TextStyle(fontSize: 13, color: RiftColors.error))),
        ),
      const Divider(height: 1),
      Expanded(
        child: lines.isEmpty
            ? Center(child: Text(_lines == null ? 'Loading…' : a.run?.window == true && Host.os == 'win32' ? 'Runs in a $terminalWord window on your ${Host.word}.\nIts output is there.' : a.running ? 'No output yet' : 'No output', textAlign: TextAlign.center, style: const TextStyle(color: RiftColors.textDim)))
            : Stack(children: [
                // Newest line in view, like a terminal; short output starts at the top.
                Align(
                  alignment: Alignment.topLeft,
                  child: ListView.builder(
                    reverse: true,
                    shrinkWrap: true,
                    padding: EdgeInsets.only(top: 8, bottom: 8 + MediaQuery.paddingOf(context).bottom),
                    itemCount: lines.length,
                    itemBuilder: (_, i) => Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 1),
                      child: SelectableText(lines[i], style: const TextStyle(fontFamily: monoFont, fontSize: 11.5)),
                    ),
                  ),
                ),
                Positioned(
                  top: 4,
                  right: 4,
                  child: IconButton.filledTonal(
                    tooltip: 'Copy output',
                    icon: const AppIcon(AppIcons.copy, size: 18),
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: _lines!.join('\n')));
                      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(duration: Duration(seconds: 1), content: Text('Output copied')));
                    },
                  ),
                ),
              ]),
      ),
      if (a.running && a.run!.input) _replyBar(),
    ]);
  }
}
