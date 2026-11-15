import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import 'chat_controller.dart';

class ChatTab extends ConsumerStatefulWidget {
  const ChatTab({super.key, required this.controller, required this.onShowTurnChanges});
  final ChatController controller;
  final void Function(String before, String after) onShowTurnChanges;
  @override
  ConsumerState<ChatTab> createState() => _ChatTabState();
}

class _ChatTabState extends ConsumerState<ChatTab> with AutomaticKeepAliveClientMixin {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  bool _sending = false;

  @override
  bool get wantKeepAlive => true;

  void _err(Object e) {
    if (mounted) showError(context, e);
  }

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      // reversed list: maxScrollExtent is the top (oldest messages)
      if (_scroll.position.pixels > _scroll.position.maxScrollExtent - 300) widget.controller.loadMore();
    });
  }

  @override
  void dispose() {
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final text = _input.text.trim();
    if (text.isEmpty || _sending) return;
    setState(() => _sending = true);
    try {
      await widget.controller.send(text);
      _input.clear();
      if (_scroll.hasClients) _scroll.animateTo(0, duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final quota = ref.watch(quotaProvider);
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final c = widget.controller;
        final items = c.items.reversed.toList();
        return Column(children: [
          Expanded(
            child: items.isEmpty && !c.loading
                ? const _EmptyChat()
                : ListView.builder(
                    controller: _scroll,
                    reverse: true,
                    padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
                    itemCount: items.length + (c.loading ? 1 : 0),
                    itemBuilder: (context, i) {
                      if (i == items.length) return const Padding(padding: EdgeInsets.all(12), child: Center(child: CircularProgressIndicator(strokeWidth: 2)));
                      return Padding(padding: const EdgeInsets.only(bottom: 10), child: _item(items[i]));
                    },
                  ),
          ),
          if (c.busy) _Working(state: c.state),
          _InputBar(
            controller: _input,
            busy: c.busy,
            sending: _sending,
            disabledReason: quota.exhausted ? 'Quota reached${resetText(quota)}' : null,
            slashCommands: c.slashCommands,
            onSend: _send,
            onStop: () => c.interrupt().catchError(_err),
          ),
        ]);
      },
    );
  }

  Widget _item(ChatItem it) {
    final c = widget.controller;
    return switch (it.kind) {
      ItemKind.user => _UserBubble(text: it.text),
      ItemKind.assistant => _Assistant(text: it.text, streaming: it.streaming),
      ItemKind.tool => _ToolCard(item: it),
      ItemKind.permission => _PermissionCard(item: it, onDecision: (d, {message}) => c.respond(it, d, message: message).catchError(_err)),
      ItemKind.question => _QuestionCard(item: it, onAnswer: (a) => c.answer(it, a).catchError(_err)),
      ItemKind.result => _TurnResult(data: it.data),
      ItemKind.changes => _TurnChanges(data: it.data, onTap: () => widget.onShowTurnChanges(it.data['before'] as String, it.data['after'] as String)),
      ItemKind.error => Text(it.text, style: const TextStyle(color: RiftColors.error)),
    };
  }
}

class _EmptyChat extends StatelessWidget {
  const _EmptyChat();
  @override
  Widget build(BuildContext context) => const Center(
        child: Padding(
          padding: EdgeInsets.all(32),
          child: Text('Ask Claude to change something.\nTry: "fire up the iPhone simulator and run the app"',
              textAlign: TextAlign.center, style: TextStyle(color: RiftColors.textDim, height: 1.5)),
        ),
      );
}

class _Working extends StatelessWidget {
  const _Working({required this.state});
  final String state;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
        child: Row(children: [
          const SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 2, color: RiftColors.claude)),
          const SizedBox(width: 8),
          Text(state == 'waiting' ? 'Waiting for you…' : 'Claude is working…', style: const TextStyle(fontSize: 12, color: RiftColors.textDim)),
        ]),
      );
}

class _UserBubble extends StatelessWidget {
  const _UserBubble({required this.text});
  final String text;
  @override
  Widget build(BuildContext context) => Align(
        alignment: Alignment.centerRight,
        child: Container(
          constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.82),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          decoration: BoxDecoration(color: RiftColors.button.withValues(alpha: 0.55), borderRadius: BorderRadius.circular(14)),
          child: SelectableText(text),
        ),
      );
}

class _Assistant extends StatelessWidget {
  const _Assistant({required this.text, required this.streaming});
  final String text;
  final bool streaming;
  @override
  Widget build(BuildContext context) => MarkdownBody(
        data: streaming ? '$text ▍' : text,
        selectable: !streaming,
        styleSheet: MarkdownStyleSheet.fromTheme(Theme.of(context)).copyWith(
          code: const TextStyle(fontFamily: monoFont, fontSize: 13, backgroundColor: RiftColors.panel),
          codeblockDecoration: BoxDecoration(color: RiftColors.panel, borderRadius: BorderRadius.circular(6)),
          p: const TextStyle(fontSize: 15, height: 1.45, color: RiftColors.text),
        ),
      );
}

String toolSummary(String name, Map<String, dynamic> input) {
  String s(String k) => (input[k] ?? '').toString();
  String short(String p) => p.split('/').length > 3 ? '…/${p.split('/').skip(p.split('/').length - 3).join('/')}' : p;
  return switch (name) {
    'Bash' => s('command'),
    'Edit' || 'MultiEdit' || 'Write' || 'Read' || 'NotebookEdit' => short(s('file_path')),
    'Grep' => '${s('pattern')}${input['path'] != null ? '  in ${short(s('path'))}' : ''}',
    'Glob' => s('pattern'),
    'WebFetch' => s('url'),
    'WebSearch' => s('query'),
    'Task' || 'Agent' => s('description'),
    'TodoWrite' => '${(input['todos'] as List?)?.length ?? 0} todos',
    _ => name.startsWith('mcp__') ? name.split('__').skip(1).join(' › ') : input.isEmpty ? '' : jsonEncode(input),
  };
}

IconData toolIcon(String name) => switch (name) {
      'Bash' => Icons.terminal,
      'Edit' || 'MultiEdit' || 'Write' || 'NotebookEdit' => Icons.edit_outlined,
      'Read' => Icons.description_outlined,
      'Grep' || 'Glob' => Icons.search,
      'WebFetch' || 'WebSearch' => Icons.public,
      'TodoWrite' => Icons.checklist,
      'Task' || 'Agent' => Icons.account_tree_outlined,
      _ => name.startsWith('mcp__rift') ? Icons.phone_iphone : Icons.extension_outlined,
    };

class _ToolCard extends StatefulWidget {
  const _ToolCard({required this.item});
  final ChatItem item;
  @override
  State<_ToolCard> createState() => _ToolCardState();
}

class _ToolCardState extends State<_ToolCard> {
  bool _open = false;
  @override
  Widget build(BuildContext context) {
    final it = widget.item;
    final summary = toolSummary(it.text, it.data);
    final todos = it.text == 'TodoWrite' ? (it.data['todos'] as List?) ?? [] : const [];
    return Container(
      decoration: BoxDecoration(color: RiftColors.sidebar, borderRadius: BorderRadius.circular(8), border: Border.all(color: RiftColors.border)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        InkWell(
          onTap: () => setState(() => _open = !_open),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Row(children: [
              Icon(toolIcon(it.text), size: 16, color: it.isError ? RiftColors.error : RiftColors.textDim),
              const SizedBox(width: 8),
              Text(it.text.startsWith('mcp__') ? 'Rift' : it.text, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
              const SizedBox(width: 8),
              Expanded(child: Text(summary, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontFamily: monoFont, fontSize: 12, color: RiftColors.textDim))),
              if (!it.done) const SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 1.5)),
              Icon(_open ? Icons.expand_less : Icons.expand_more, size: 18, color: RiftColors.textDim),
            ]),
          ),
        ),
        if (todos.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              for (final t in todos.cast<Map>())
                Row(children: [
                  Icon(t['status'] == 'completed' ? Icons.check_box : t['status'] == 'in_progress' ? Icons.indeterminate_check_box_outlined : Icons.check_box_outline_blank, size: 16, color: RiftColors.textDim),
                  const SizedBox(width: 6),
                  Expanded(child: Text('${t['content']}', style: TextStyle(fontSize: 13, decoration: t['status'] == 'completed' ? TextDecoration.lineThrough : null))),
                ]),
            ]),
          ),
        if (_open) ...[
          const Divider(),
          if (it.text == 'Edit' && it.data['old_string'] != null)
            _MiniDiff(oldText: '${it.data['old_string']}', newText: '${it.data['new_string']}')
          else
            _Mono(const JsonEncoder.withIndent('  ').convert(it.data)),
          if (it.output != null && it.output!.isNotEmpty) ...[const Divider(), _Mono(it.output!, color: it.isError ? RiftColors.error : null)],
        ],
      ]),
    );
  }
}

class _MiniDiff extends StatelessWidget {
  const _MiniDiff({required this.oldText, required this.newText});
  final String oldText;
  final String newText;
  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        for (final l in oldText.split('\n')) Container(color: RiftColors.removedBg, padding: const EdgeInsets.symmetric(horizontal: 10), child: Text('- $l', style: const TextStyle(fontFamily: monoFont, fontSize: 12))),
        for (final l in newText.split('\n')) Container(color: RiftColors.addedBg, padding: const EdgeInsets.symmetric(horizontal: 10), child: Text('+ $l', style: const TextStyle(fontFamily: monoFont, fontSize: 12))),
      ]);
}

class _Mono extends StatelessWidget {
  const _Mono(this.text, {this.color});
  final String text;
  final Color? color;
  @override
  Widget build(BuildContext context) => ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 320),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(10),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: SelectableText(text, style: TextStyle(fontFamily: monoFont, fontSize: 12, color: color ?? RiftColors.text)),
          ),
        ),
      );
}

class _PermissionCard extends StatefulWidget {
  const _PermissionCard({required this.item, required this.onDecision});
  final ChatItem item;
  final Future<void> Function(String decision, {String? message}) onDecision;
  @override
  State<_PermissionCard> createState() => _PermissionCardState();
}

class _PermissionCardState extends State<_PermissionCard> {
  bool _busy = false;
  final _feedback = TextEditingController();
  bool _revising = false;

  Future<void> _decide(String d, {String? message}) async {
    setState(() => _busy = true);
    HapticFeedback.mediumImpact();
    await widget.onDecision(d, message: message);
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final it = widget.item;
    final d = it.data;
    final input = (d['input'] is Map) ? Map<String, dynamic>.from(d['input'] as Map) : <String, dynamic>{};
    final isPlan = d['kind'] == 'plan';
    final resolved = it.resolution != null;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: RiftColors.sidebar,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: resolved ? RiftColors.border : RiftColors.claude, width: resolved ? 1 : 1.5),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(isPlan ? Icons.map_outlined : Icons.shield_outlined, size: 18, color: RiftColors.claude),
          const SizedBox(width: 8),
          Expanded(child: Text(isPlan ? 'Plan ready for review' : 'Allow ${it.text.startsWith('mcp__') ? toolSummary(it.text, const {}) : it.text}?', style: const TextStyle(fontWeight: FontWeight.w600))),
          if (resolved) Text(it.resolution == 'deny' ? 'Denied' : 'Allowed', style: TextStyle(fontSize: 12, color: it.resolution == 'deny' ? RiftColors.error : RiftColors.added)),
        ]),
        const SizedBox(height: 8),
        if (isPlan)
          ConstrainedBox(constraints: const BoxConstraints(maxHeight: 420), child: SingleChildScrollView(child: MarkdownBody(data: '${input['plan'] ?? ''}')))
        else ...[
          _Mono(toolSummary(it.text, input).isEmpty ? const JsonEncoder.withIndent('  ').convert(input) : toolSummary(it.text, input)),
          if (d['decisionReason'] != null) Padding(padding: const EdgeInsets.only(top: 4), child: Text('${d['decisionReason']}', style: const TextStyle(fontSize: 12, color: RiftColors.textDim))),
        ],
        if (!resolved) ...[
          if (_revising) ...[
            const SizedBox(height: 8),
            TextField(controller: _feedback, autofocus: true, maxLines: 3, minLines: 1, decoration: const InputDecoration(hintText: 'What should change in the plan?')),
          ],
          const SizedBox(height: 10),
          Wrap(spacing: 8, runSpacing: 8, alignment: WrapAlignment.end, children: [
            if (isPlan) ...[
              OutlinedButton(
                onPressed: _busy ? null : () => _revising && _feedback.text.trim().isNotEmpty ? _decide('deny', message: _feedback.text.trim()) : setState(() => _revising = true),
                child: Text(_revising ? 'Send feedback' : 'Revise'),
              ),
              FilledButton(onPressed: _busy ? null : () => _decide('allow'), child: const Text('Approve')),
            ] else ...[
              OutlinedButton(onPressed: _busy ? null : () => _decide('deny'), child: const Text('Deny')),
              if (d['canAlways'] == true) OutlinedButton(onPressed: _busy ? null : () => _decide('always'), child: const Text('Always allow')),
              FilledButton(onPressed: _busy ? null : () => _decide('allow'), child: const Text('Allow')),
            ],
          ]),
        ],
      ]),
    );
  }
}

class _QuestionCard extends StatefulWidget {
  const _QuestionCard({required this.item, required this.onAnswer});
  final ChatItem item;
  final Future<void> Function(Map<String, String>) onAnswer;
  @override
  State<_QuestionCard> createState() => _QuestionCardState();
}

class _QuestionCardState extends State<_QuestionCard> {
  final _selected = <String, Set<String>>{};
  final _other = <String, TextEditingController>{};

  @override
  void dispose() {
    for (final c in _other.values) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final qs = ((widget.item.data['questions'] as List?) ?? []).cast<Map>();
    final answered = widget.item.resolution != null;
    final given = (widget.item.data['answers'] as Map?) ?? const {};
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: RiftColors.sidebar, borderRadius: BorderRadius.circular(10), border: Border.all(color: answered ? RiftColors.border : RiftColors.accent, width: answered ? 1 : 1.5)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        for (final q in qs) ...[
          Text('${q['header'] ?? ''}'.toUpperCase(), style: const TextStyle(fontSize: 11, color: RiftColors.accent, letterSpacing: 1)),
          const SizedBox(height: 2),
          Text('${q['question']}', style: const TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          if (answered)
            Text('→ ${given[q['question']] ?? ''}', style: const TextStyle(color: RiftColors.added))
          else ...[
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (final o in ((q['options'] as List?) ?? []).cast<Map>())
                FilterChip(
                  label: Text('${o['label']}'),
                  tooltip: '${o['description'] ?? ''}',
                  selected: _selected[q['question']]?.contains(o['label']) ?? false,
                  onSelected: (on) => setState(() {
                    final set = _selected.putIfAbsent('${q['question']}', () => {});
                    if (q['multiSelect'] != true) set.clear();
                    on ? set.add('${o['label']}') : set.remove('${o['label']}');
                  }),
                ),
            ]),
            const SizedBox(height: 6),
            TextField(controller: _other.putIfAbsent('${q['question']}', TextEditingController.new), decoration: const InputDecoration(hintText: 'Other…')),
          ],
          const SizedBox(height: 12),
        ],
        if (!answered)
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton(
              onPressed: () {
                final answers = <String, String>{};
                for (final q in qs) {
                  final key = '${q['question']}';
                  final other = _other[key]?.text.trim() ?? '';
                  answers[key] = other.isNotEmpty ? other : (_selected[key] ?? {}).join(', ');
                }
                widget.onAnswer(answers);
              },
              child: const Text('Answer'),
            ),
          ),
      ]),
    );
  }
}

class _TurnResult extends StatelessWidget {
  const _TurnResult({required this.data});
  final Map<String, dynamic> data;
  @override
  Widget build(BuildContext context) {
    final err = data['isError'] == true;
    final secs = ((data['durationMs'] as num?) ?? 0) / 1000;
    return Row(children: [
      const Expanded(child: Divider()),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Text(err ? 'Stopped: ${data['error'] ?? data['subtype']}' : 'Done in ${secs.toStringAsFixed(0)}s',
            style: TextStyle(fontSize: 11, color: err ? RiftColors.error : RiftColors.textDim)),
      ),
      const Expanded(child: Divider()),
    ]);
  }
}

class _TurnChanges extends StatelessWidget {
  const _TurnChanges({required this.data, required this.onTap});
  final Map<String, dynamic> data;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    final files = ((data['files'] as List?) ?? []).cast<Map>();
    final added = files.fold<int>(0, (a, f) => a + ((f['added'] as num?)?.toInt() ?? 0));
    final removed = files.fold<int>(0, (a, f) => a + ((f['removed'] as num?)?.toInt() ?? 0));
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(border: Border.all(color: RiftColors.border), borderRadius: BorderRadius.circular(8)),
        child: Row(children: [
          const Icon(Icons.difference_outlined, size: 18, color: RiftColors.accent),
          const SizedBox(width: 8),
          Expanded(child: Text('${files.length} file${files.length == 1 ? '' : 's'} changed in this prompt')),
          Text('+$added ', style: const TextStyle(color: RiftColors.added, fontFamily: monoFont, fontSize: 12)),
          Text('−$removed', style: const TextStyle(color: RiftColors.removed, fontFamily: monoFont, fontSize: 12)),
          const Icon(Icons.chevron_right, color: RiftColors.textDim),
        ]),
      ),
    );
  }
}

class _InputBar extends StatelessWidget {
  const _InputBar({required this.controller, required this.busy, required this.sending, required this.onSend, required this.onStop, required this.slashCommands, this.disabledReason});
  final TextEditingController controller;
  final bool busy;
  final bool sending;
  final VoidCallback onSend;
  final VoidCallback onStop;
  final List<String> slashCommands;
  final String? disabledReason;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: RiftColors.sidebar,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            ValueListenableBuilder(
              valueListenable: controller,
              builder: (context, v, _) {
                final t = v.text;
                if (!t.startsWith('/') || t.contains(' ')) return const SizedBox.shrink();
                final matches = slashCommands.where((c) => '/$c'.startsWith(t)).take(6).toList();
                if (matches.isEmpty) return const SizedBox.shrink();
                return SizedBox(
                  height: 36,
                  child: ListView(scrollDirection: Axis.horizontal, children: [
                    for (final m in matches)
                      Padding(padding: const EdgeInsets.only(right: 6), child: ActionChip(label: Text('/$m'), onPressed: () => controller.text = '/$m ')),
                  ]),
                );
              },
            ),
            Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
              Expanded(
                child: TextField(
                  controller: controller,
                  enabled: disabledReason == null,
                  minLines: 1,
                  maxLines: 6,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: InputDecoration(hintText: disabledReason ?? 'Ask Claude…'),
                ),
              ),
              const SizedBox(width: 8),
              if (busy)
                IconButton.filled(onPressed: onStop, icon: const Icon(Icons.stop), style: IconButton.styleFrom(backgroundColor: RiftColors.error)),
              if (!busy || controller.text.isNotEmpty)
                IconButton.filled(
                  onPressed: disabledReason != null || sending ? null : onSend,
                  icon: sending ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.arrow_upward),
                ),
            ]),
          ]),
        ),
      ),
    );
  }
}
