import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/app_icons.dart';
import '../../core/errors.dart';
import '../../core/host.dart';
import '../../core/providers.dart';
import '../../core/rpc_client.dart';
import '../../core/skeleton.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import 'action_editor.dart';
import 'action_sheet.dart';
import 'actions_model.dart';
import 'actions_row.dart';

/// Every action on the computer: run, review Claude's drafts, reorder, add and edit.
class ActionsScreen extends ConsumerStatefulWidget {
  const ActionsScreen({super.key, this.startNew = false});
  final bool startNew;
  @override
  ConsumerState<ActionsScreen> createState() => _ActionsScreenState();
}

class _ActionsScreenState extends ConsumerState<ActionsScreen> {
  String? _open;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (widget.startNew) openActionEditor(context);
      _showLinked(ref.read(linkedActionProvider));
    });
  }

  /// A widget tile or notification asked for an action. It is only shown: running it stays a tap.
  Future<void> _showLinked(String? id) async {
    if (id == null || !mounted) return;
    ref.read(linkedActionProvider.notifier).clear();
    // The launch link can arrive twice.
    if (_open == id) return;
    _open = id;
    await showActionSheet(context, id);
    if (_open == id) _open = null;
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(linkedActionProvider, (_, id) => _showLinked(id));
    final s = ref.watch(actionsProvider);
    final online = ref.watch(connStateProvider) == ConnState.connected;
    final supported = !online || Host.supports('actions');
    final drafts = s.actions?.where((a) => a.draft).toList() ?? const <RiftAction>[];
    final saved = s.actions?.where((a) => !a.draft).toList() ?? const <RiftAction>[];
    final home = saved.where((a) => a.pinned).toList();
    // One list to drag in, with the start of "Not on Home" (null) as one of its rows.
    final rows = [...home, null, ...saved.where((a) => !a.pinned)];
    return Scaffold(
      appBar: AppBar(title: Text('Run on your ${Host.word}'), actions: [
        IconButton(tooltip: 'New action', icon: const AppIcon(AppIcons.plus), onPressed: online && supported ? () => openActionEditor(context) : null),
      ]),
      body: Column(children: [
        const ConnectionBanner(),
        Expanded(
          child: !supported
              ? _Note('Update Rift on your ${Host.word} to use actions.')
              : s.actions == null
                  ? (s.error != null ? _Note(friendlyError(s.error!)) : const SkeletonList(rows: 5, rowHeight: 64, leading: 38, leadingRadius: 10, subtitle: true))
                  : ReorderableListView.builder(
                      padding: EdgeInsets.only(bottom: 32 + MediaQuery.paddingOf(context).bottom),
                      header: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        if (drafts.isNotEmpty) ...[
                          const SectionHeader('To review'),
                          for (final a in drafts)
                            _Row(
                              action: a,
                              subtitle: 'Written by Claude',
                              trailing: FilledButton.tonal(onPressed: online ? () => openActionEditor(context, action: a) : null, child: const Text('Review')),
                              onTap: () => openActionEditor(context, action: a),
                            ),
                        ],
                        if (saved.isEmpty) const _Hint('No actions yet. Tap + to add one.') else const SectionHeader('On Home'),
                        if (saved.isNotEmpty && home.isEmpty) const _Hint('Drag an action here to show it on Home.'),
                      ]),
                      footer: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                          child: Text(
                            '${saved.isNotEmpty ? 'Hold and drag to reorder, or to move an action on or off Home. ' : ''}You can also ask Claude in a chat: "make me an action that…"',
                            style: const TextStyle(fontSize: 12.5, color: RiftColors.textDim),
                          ),
                        ),
                      ]),
                      itemCount: saved.isEmpty ? 0 : rows.length,
                      // Rows start their own drags: the section title can't be dragged.
                      buildDefaultDragHandles: false,
                      onReorderItem: (from, to) {
                        final next = [...rows];
                        next.insert(to, next.removeAt(from));
                        final split = next.indexOf(null);
                        ref.read(actionsProvider.notifier).arrange(next.sublist(0, split).nonNulls.toList(), next.sublist(split).nonNulls.toList()).catchError((Object e) {
                          if (context.mounted) showError(context, e);
                        });
                      },
                      itemBuilder: (context, i) {
                        final a = rows[i];
                        if (a == null) {
                          return Column(key: const ValueKey('not-on-home'), crossAxisAlignment: CrossAxisAlignment.start, children: [
                            const SectionHeader('Not on Home'),
                            if (home.length == saved.length) const _Hint('Drag an action here to take it off Home.'),
                          ]);
                        }
                        final (color, label) = actionStatus(a, s.live);
                        final live = a.live(s.live);
                        final run = online ? () => runAction(context, ref, a) : null;
                        return ReorderableDelayedDragStartListener(
                          key: ValueKey(a.id),
                          index: i,
                          child: _Row(
                          action: a,
                          subtitle: label,
                          subtitleColor: color,
                          onTap: () => showActionSheet(context, a.id!),
                          trailing: a.running && !a.stepped
                              ? Padding(padding: const EdgeInsets.all(16), child: RunMark(run: a.run))
                              : a.control == 'mute' && live != null
                                  ? Semantics(label: a.name, child: Switch(value: live.on, onChanged: run == null ? null : (_) => run()))
                                  : a.oneWay && live?.on == true
                                      ? const Padding(padding: EdgeInsets.all(12), child: AppIcon(AppIcons.check, size: 22, color: RiftColors.accentText))
                                      : IconButton(tooltip: 'Run ${a.name}', icon: const AppIcon(AppIcons.play, color: RiftColors.accentText), onPressed: run),
                          ),
                        );
                      },
                    ),
        ),
      ]),
    );
  }
}

class _Note extends StatelessWidget {
  const _Note(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Center(child: Padding(padding: const EdgeInsets.all(32), child: Text(text, textAlign: TextAlign.center, style: const TextStyle(color: RiftColors.textDim))));
}

class _Hint extends StatelessWidget {
  const _Hint(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 8), child: Text(text, style: const TextStyle(fontSize: 13, color: RiftColors.textDim)));
}

class _Row extends StatelessWidget {
  const _Row({required this.action, required this.subtitle, required this.trailing, required this.onTap, this.subtitleColor});
  final RiftAction action;
  final String subtitle;
  final Color? subtitleColor;
  final Widget trailing;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => ListTile(
        contentPadding: const EdgeInsets.only(left: 16, right: 8),
        leading: Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(color: RiftColors.sidebar, borderRadius: BorderRadius.circular(10), border: Border.all(color: RiftColors.border)),
          child: AppIcon(actionIcon(action.icon), size: 20, color: RiftColors.accentText),
        ),
        title: Text(action.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w500)),
        subtitle: Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, color: subtitleColor ?? RiftColors.textDim)),
        trailing: trailing,
        onTap: onTap,
      );
}
