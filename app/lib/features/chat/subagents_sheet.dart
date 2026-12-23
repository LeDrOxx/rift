import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/app_icons.dart';
import '../../core/theme.dart';
import 'chat_controller.dart';
import 'chat_tab.dart';

String _elapsed(ChatItem s) {
  if (s.done && s.endedAt == null) return '';
  final d = (s.endedAt ?? DateTime.now()).difference(s.startedAt);
  return d.inMinutes > 0 ? '${d.inMinutes}m ${d.inSeconds % 60}s' : '${d.inSeconds}s';
}

/// "3 subagents · 2 running" above the composer; tap → the subagents sheet.
class SubagentsStrip extends StatelessWidget {
  const SubagentsStrip({super.key, required this.chat});
  final ChatController chat;

  @override
  Widget build(BuildContext context) {
    final all = chat.subagents;
    final running = all.where((s) => !s.done).length;
    return InkWell(
      onTap: () => showSubagentsSheet(context, chat),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        decoration: const BoxDecoration(border: Border(top: BorderSide(color: RiftColors.border))),
        child: Row(children: [
          AppIcon(AppIcons.multiAgent, size: 15, color: running > 0 ? RiftColors.accentText : RiftColors.textDim),
          const SizedBox(width: 8),
          Text('${all.length} subagent${all.length == 1 ? '' : 's'}', style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: RiftColors.text)),
          Text(running > 0 ? '  ·  $running running' : '  ·  all done', style: const TextStyle(fontSize: 12.5, color: RiftColors.textDim)),
          const Spacer(),
          const Text('View ›', style: TextStyle(fontSize: 12, color: RiftColors.accentText)),
        ]),
      ),
    );
  }
}

Future<void> showSubagentsSheet(BuildContext context, ChatController chat) => showModalBottomSheet<void>(
      context: context,
      backgroundColor: RiftColors.sidebar,
      isScrollControlled: true,
      builder: (_) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.6,
        maxChildSize: 0.95,
        builder: (context, scroll) => _SubagentsSheet(chat: chat, scroll: scroll),
      ),
    );

class _SubagentsSheet extends StatefulWidget {
  const _SubagentsSheet({required this.chat, required this.scroll});
  final ChatController chat;
  final ScrollController scroll;
  @override
  State<_SubagentsSheet> createState() => _SubagentsSheetState();
}

class _SubagentsSheetState extends State<_SubagentsSheet> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    // Elapsed times move even when no event arrives.
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && widget.chat.runningSubagents > 0) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: widget.chat,
        builder: (context, _) {
          final all = widget.chat.subagents;
          final list = [...all.where((s) => !s.done), ...all.where((s) => s.done)];
          final running = all.length - all.where((s) => s.done).length;
          return ListView(
            controller: widget.scroll,
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 24),
            children: [
              Text('Subagents', style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: RiftColors.text)),
              const SizedBox(height: 2),
              Text('${all.length} this turn · $running running', style: const TextStyle(fontSize: 12.5, color: RiftColors.textDim)),
              const SizedBox(height: 12),
              if (list.isEmpty) const Text('No subagents in this turn.', style: TextStyle(color: RiftColors.textDim)),
              for (final s in list) _SubagentCard(item: s, chat: widget.chat),
            ],
          );
        },
      );
}

class _SubagentCard extends StatefulWidget {
  const _SubagentCard({required this.item, required this.chat});
  final ChatItem item;
  final ChatController chat;
  @override
  State<_SubagentCard> createState() => _SubagentCardState();
}

class _SubagentCardState extends State<_SubagentCard> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final s = widget.item;
    final type = (s.data['subagent_type'] ?? 'general-purpose').toString();
    // The model the subagent actually runs on (from its steps), else the one Claude asked for.
    final runModel = s.data['_runModel'] ?? s.data['model'];
    final model = runModel is String && runModel.isNotEmpty ? prettyModel(runModel) : null;
    final desc = (s.data['description'] ?? s.data['prompt'] ?? '').toString().split('\n').first;
    final color = !s.done ? RiftColors.accentText : (s.isError ? RiftColors.error : RiftColors.added);
    final steps = s.children.length;
    final current = !s.done && s.children.isNotEmpty ? SubagentSteps.stepLabel(s.children.last, widget.chat) : null;
    final summary = s.done ? (s.output ?? '').trim().split('\n').where((l) => l.trim().isNotEmpty).take(4).join('\n') : '';
    const dim = TextStyle(fontSize: 12, color: RiftColors.textDim);
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(color: RiftColors.panel, borderRadius: BorderRadius.circular(10), border: Border.all(color: RiftColors.border)),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () => setState(() => _open = !_open),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Container(width: 8, height: 8, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(color: RiftColors.accentSoft, borderRadius: BorderRadius.circular(5)),
                child: Text(type, style: const TextStyle(fontSize: 11, color: RiftColors.accentText)),
              ),
              if (model != null) ...[
                const SizedBox(width: 6),
                Flexible(child: Text(model, maxLines: 1, overflow: TextOverflow.ellipsis, style: dim)),
              ],
              const Spacer(),
              Text([if (_elapsed(s).isNotEmpty) _elapsed(s), '$steps step${steps == 1 ? '' : 's'}'].join(' · '), style: dim),
            ]),
            const SizedBox(height: 6),
            Text(desc.isEmpty ? 'Subagent' : desc, style: const TextStyle(fontSize: 14, color: RiftColors.text)),
            if (current != null) ...[
              const SizedBox(height: 4),
              Text('▸ $current', maxLines: 1, overflow: TextOverflow.ellipsis, style: dim.copyWith(fontFamily: monoFont)),
            ],
            if (s.done && summary.isNotEmpty && !_open) ...[
              const SizedBox(height: 4),
              Text(summary, maxLines: 3, overflow: TextOverflow.ellipsis, style: dim),
            ],
            if (_open) ...[
              if (s.children.isNotEmpty) SubagentSteps(item: s, chat: widget.chat),
              if (s.done && summary.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6), child: SelectableText(summary, style: dim)),
            ],
          ]),
        ),
      ),
    );
  }
}
