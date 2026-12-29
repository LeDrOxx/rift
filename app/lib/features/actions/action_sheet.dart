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

(Color, String) runLabel(ActionRun? r) => switch (r?.state) {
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
      builder: (_) => FractionallySizedBox(heightFactor: 0.8, child: ActionSheetView(id: id)),
    );

class ActionSheetView extends ConsumerStatefulWidget {
  const ActionSheetView({super.key, required this.id});
  final String id;
  @override
  ConsumerState<ActionSheetView> createState() => _ActionSheetViewState();
}

class _ActionSheetViewState extends ConsumerState<ActionSheetView> {
  List<String>? _lines;
  StreamSubscription? _sub;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _sub?.cancel();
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
        });
      } else if (e.type == 'action.state' && (e.map['run'] as Map?)?['state'] == 'running') {
        setState(() => _lines = []);
      }
    });
    try {
      final r = await c.call('actions.log', {'id': widget.id}) as Map;
      if (mounted) setState(() => _lines = [for (final l in r['lines'] as List) '$l']);
    } catch (_) {
      if (mounted) setState(() => _lines = []);
    }
  }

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
    final lines = (_lines ?? const <String>[]).reversed.toList();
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
              onPressed: () => ref.read(actionsProvider.notifier).stop(a.id!).catchError((Object e) {
                if (context.mounted) showError(context, e);
              }),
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
      if (a.run?.state == 'failed' && a.run?.error != null)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
          child: Align(alignment: Alignment.centerLeft, child: Text(a.run!.error!, style: const TextStyle(fontSize: 13, color: RiftColors.error))),
        ),
      const Divider(height: 1),
      Expanded(
        child: lines.isEmpty
            ? Center(child: Text(_lines == null ? 'Loading…' : a.window ? 'Runs in a $terminalWord window on your ${Host.word}.\nIts output is there.' : 'No output', textAlign: TextAlign.center, style: const TextStyle(color: RiftColors.textDim)))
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
    ]);
  }
}
