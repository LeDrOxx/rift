import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/errors.dart';
import '../../core/providers.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import 'attachment_view.dart';
import 'chat_controller.dart';
import 'composer.dart';
import '../../core/host.dart';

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

  Future<bool> _send(List<Attachment> files, List<Upload> uploads) async {
    final text = _input.text.trim();
    if ((text.isEmpty && files.isEmpty && uploads.isEmpty) || _sending) return false;
    setState(() => _sending = true);
    try {
      await widget.controller.send(text, files: files, uploads: uploads);
      _input.clear();
      if (_scroll.hasClients) _scroll.animateTo(0, duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
      return true;
    } catch (e) {
      if (mounted) showError(context, e);
      return false;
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
                    padding: const EdgeInsets.fromLTRB(14, 14, 14, 8),
                    itemCount: items.length + (c.loading ? 1 : 0),
                    itemBuilder: (context, i) {
                      if (i == items.length) return const Padding(padding: EdgeInsets.all(12), child: Center(child: CircularProgressIndicator(strokeWidth: 2)));
                      final it = items[i];
                      // tighter rhythm between consecutive tool rows, like a timeline
                      final next = i > 0 ? items[i - 1] : null;
                      final gap = it.kind == ItemKind.tool && next?.kind == ItemKind.tool ? 4.0 : 14.0;
                      return Padding(padding: EdgeInsets.only(bottom: gap), child: _item(it));
                    },
                  ),
          ),
          if (c.busy) _Working(state: c.state),
          Composer(
            chat: c,
            controller: _input,
            busy: c.busy,
            sending: _sending,
            disabledReason: quota.exhausted ? '${capitalize(limitName(quota.limitType))} reached${resetText(quota)}' : null,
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
      ItemKind.user => _UserMessage(
        chat: widget.controller,
        attachments: attachmentRefs(it.data['attachments']),
        text: it.text,
        files: ((it.data['files'] as List?) ?? const []).cast<String>(),
        uploads: ((it.data['uploads'] as List?) ?? const []).cast<String>(),
        images: (it.data['images'] as num?)?.toInt() ?? 0,
      ),
      ItemKind.assistant => _Bulleted(dot: RiftColors.text, child: _Assistant(text: it.text, streaming: it.streaming)),
      ItemKind.tool => _ToolRow(item: it),
      ItemKind.permission => _PermissionCard(item: it, onDecision: (d, {message}) => c.respond(it, d, message: message).catchError(_err)),
      ItemKind.question => _QuestionCard(item: it, onAnswer: (a) => c.answer(it, a).catchError(_err)),
      ItemKind.result => _TurnResult(data: it.data),
      ItemKind.changes => _TurnChanges(data: it.data, onTap: () => widget.onShowTurnChanges(it.data['before'] as String, it.data['after'] as String)),
      ItemKind.error => _Bulleted(dot: RiftColors.error, child: Text(it.text, style: const TextStyle(color: RiftColors.error, height: 1.45))),
    };
  }
}

class _EmptyChat extends StatelessWidget {
  const _EmptyChat();
  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Container(
              width: 52,
              height: 52,
              decoration: BoxDecoration(color: RiftColors.accentSoft, borderRadius: BorderRadius.circular(16)),
              child: const Icon(Icons.auto_awesome, color: RiftColors.secondary, size: 26),
            ),
            const SizedBox(height: 16),
            const Text('What should we build?', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            Text('Try: "fire up the ${Host.iosSim ? 'iPhone simulator' : 'Android emulator'} and run the app"', textAlign: TextAlign.center, style: const TextStyle(color: RiftColors.textDim, height: 1.5)),
          ]),
        ),
      );
}

/// Animated "✻ Working…" line above the composer.
class _Working extends StatefulWidget {
  const _Working({required this.state});
  final String state;
  @override
  State<_Working> createState() => _WorkingState();
}

class _WorkingState extends State<_Working> with SingleTickerProviderStateMixin {
  late final _spin = AnimationController(vsync: this, duration: const Duration(seconds: 3))..repeat();
  @override
  void dispose() {
    _spin.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final waiting = widget.state == 'waiting';
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 6),
      child: Row(children: [
        RotationTransition(
          turns: _spin,
          child: Text('✻', style: TextStyle(fontSize: 15, height: 1, color: waiting ? RiftColors.warning : RiftColors.secondary)),
        ),
        const SizedBox(width: 8),
        Text(waiting ? 'Waiting for you…' : 'Working…', style: TextStyle(fontSize: 13, color: waiting ? RiftColors.warning : RiftColors.secondary)),
      ]),
    );
  }
}

/// Leading timeline dot, like Claude Code's transcript.
class _Bulleted extends StatelessWidget {
  const _Bulleted({required this.dot, required this.child, this.pulse = false});
  final Color dot;
  final Widget child;
  final bool pulse;
  @override
  Widget build(BuildContext context) => Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(width: 18, child: Padding(padding: const EdgeInsets.only(top: 7), child: _Dot(color: dot, pulse: pulse))),
        Expanded(child: child),
      ]);
}

class _Dot extends StatefulWidget {
  const _Dot({required this.color, this.pulse = false});
  final Color color;
  final bool pulse;
  @override
  State<_Dot> createState() => _DotState();
}

class _DotState extends State<_Dot> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100));
  @override
  void initState() {
    super.initState();
    if (widget.pulse) _c.repeat(reverse: true);
  }

  @override
  void didUpdateWidget(_Dot old) {
    super.didUpdateWidget(old);
    if (widget.pulse && !_c.isAnimating) _c.repeat(reverse: true);
    if (!widget.pulse && _c.isAnimating) _c.value = 0;
    if (!widget.pulse) _c.stop();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Align(
        alignment: Alignment.topLeft,
        child: FadeTransition(
          opacity: Tween(begin: 1.0, end: 0.25).animate(_c),
          child: Container(width: 7, height: 7, decoration: BoxDecoration(color: widget.color, shape: BoxShape.circle)),
        ),
      );
}

class _UserMessage extends StatelessWidget {
  const _UserMessage({required this.chat, required this.text, this.attachments = const [], this.files = const [], this.uploads = const [], this.images = 0});
  final ChatController chat;
  final List<AttachmentRef> attachments;
  final String text;
  final List<String> files;
  final List<String> uploads;
  final int images;

  /// "lib/a.dart#3-9" → attachment with a line range.
  static Attachment _parse(String f) {
    final m = RegExp(r'^(.*)#(\d+)-(\d+)$').firstMatch(f);
    if (m == null) return Attachment(f.endsWith('/') ? f.substring(0, f.length - 1) : f, dir: f.endsWith('/'));
    return Attachment(m.group(1)!, startLine: int.parse(m.group(2)!), endLine: int.parse(m.group(3)!));
  }

  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: RiftColors.panel,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: RiftColors.border),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (attachments.isNotEmpty || files.isNotEmpty || uploads.isNotEmpty || images > 0) ...[
            SentAttachments(chat: chat, refs: attachments, files: [for (final f in files) _parse(f)], legacyUploads: uploads, legacyImages: images),
            if (text.isNotEmpty) const SizedBox(height: 8),
          ],
          if (text.isNotEmpty) SelectableText(text, style: const TextStyle(fontSize: 15, height: 1.4, color: RiftColors.text)),
        ]),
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
          p: const TextStyle(fontSize: 15, height: 1.5, color: RiftColors.text),
          a: const TextStyle(color: RiftColors.accentText),
          code: const TextStyle(fontFamily: monoFont, fontSize: 13, color: RiftColors.secondary, backgroundColor: RiftColors.panel),
          codeblockPadding: const EdgeInsets.all(12),
          codeblockDecoration: BoxDecoration(color: RiftColors.panel, borderRadius: BorderRadius.circular(8), border: Border.all(color: RiftColors.border)),
          blockquoteDecoration: const BoxDecoration(border: Border(left: BorderSide(color: RiftColors.accent, width: 3))),
          horizontalRuleDecoration: const BoxDecoration(border: Border(top: BorderSide(color: RiftColors.border))),
        ),
      );
}

String toolSummary(String name, Map<String, dynamic> input) {
  String s(String k) => (input[k] ?? '').toString();
  String short(String p) => pathParts(p).length > 3 ? '…/${pathParts(p).skip(pathParts(p).length - 3).join('/')}' : p;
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

/// One tool call: "● Bash  npm test" with status dot; tap to expand input/output.
class _ToolRow extends StatefulWidget {
  const _ToolRow({required this.item});
  final ChatItem item;
  @override
  State<_ToolRow> createState() => _ToolRowState();
}

class _ToolRowState extends State<_ToolRow> {
  bool? _userOpen;
  // Bash cards open by themselves while the command runs; the user's own toggle wins.
  bool get _open => _userOpen ?? (widget.item.text == 'Bash' && !widget.item.done);
  @override
  Widget build(BuildContext context) {
    final it = widget.item;
    final isBash = it.text == 'Bash';
    final desc = isBash ? (it.data['description'] ?? '').toString() : '';
    final summary = desc.isNotEmpty ? desc : toolSummary(it.text, it.data);
    final todos = it.text == 'TodoWrite' ? (it.data['todos'] as List?) ?? [] : const [];
    final dot = !it.done ? RiftColors.accentText : it.isError ? RiftColors.error : RiftColors.added;
    return _Bulleted(
      dot: dot,
      pulse: !it.done,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: () => setState(() => _userOpen = !_open),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(children: [
              Text(it.text.startsWith('mcp__') ? 'Rift' : it.text, style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14, color: it.isError ? RiftColors.error : RiftColors.text)),
              const SizedBox(width: 8),
              Expanded(child: Text(summary, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontFamily: monoFont, fontSize: 12.5, color: RiftColors.textDim))),
              Icon(_open ? Icons.expand_less : Icons.expand_more, size: 18, color: RiftColors.textDim),
            ]),
          ),
        ),
        if (todos.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              for (final t in todos.cast<Map>())
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(children: [
                    Icon(
                      t['status'] == 'completed' ? Icons.check_circle : t['status'] == 'in_progress' ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                      size: 15,
                      color: t['status'] == 'completed' ? RiftColors.added : t['status'] == 'in_progress' ? RiftColors.accentText : RiftColors.textDim,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text('${t['content']}',
                          style: TextStyle(
                            fontSize: 13.5,
                            color: t['status'] == 'completed' ? RiftColors.textDim : RiftColors.text,
                            fontWeight: t['status'] == 'in_progress' ? FontWeight.w600 : null,
                            decoration: t['status'] == 'completed' ? TextDecoration.lineThrough : null,
                          )),
                    ),
                  ]),
                ),
            ]),
          ),
        if (_open && isBash)
          _BashBody(item: it)
        else if (_open)
          Container(
            margin: const EdgeInsets.only(top: 6),
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(color: RiftColors.sidebar, borderRadius: BorderRadius.circular(8), border: Border.all(color: RiftColors.border)),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (it.text == 'Edit' && it.data['old_string'] != null)
                _MiniDiff(oldText: '${it.data['old_string']}', newText: '${it.data['new_string']}')
              else
                _Mono(const JsonEncoder.withIndent('  ').convert(it.data)),
              if (it.output != null && it.output!.isNotEmpty) ...[const Divider(), _Mono(it.output!, color: it.isError ? RiftColors.error : null)],
            ]),
          ),
      ]),
    );
  }
}

/// Terminal-style Bash body: IN (the command) and OUT (its output), each capped to a few lines
/// and scrollable.
class _BashBody extends StatelessWidget {
  const _BashBody({required this.item});
  final ChatItem item;
  static const _lineH = 12.0 * 1.45;
  static final _ansi = RegExp(r'\x1b\[[0-9;?]*[ -/]*[@-~]');

  Widget _row(String label, Widget body, {Widget? trailing, bool top = false}) => Container(
        decoration: top ? const BoxDecoration(border: Border(top: BorderSide(color: RiftColors.border))) : null,
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(
            width: 38,
            child: Padding(
              padding: const EdgeInsets.only(left: 10, top: 9),
              child: Text(label, style: const TextStyle(fontFamily: monoFont, fontSize: 9.5, fontWeight: FontWeight.w600, letterSpacing: .5, color: RiftColors.textDim)),
            ),
          ),
          Expanded(child: body),
          ?trailing,
        ]),
      );

  Widget _capped(int lines, Widget child) => ConstrainedBox(
        constraints: BoxConstraints(maxHeight: lines * _lineH + 14),
        child: SingleChildScrollView(padding: const EdgeInsets.fromLTRB(0, 7, 10, 7), child: child),
      );

  @override
  Widget build(BuildContext context) {
    final cmd = (item.data['command'] ?? '').toString();
    final out = (item.output ?? '').replaceAll(_ansi, '').trimRight();
    const mono = TextStyle(fontFamily: monoFont, fontSize: 12, height: 1.45, color: RiftColors.text);
    final Widget outText = !item.done
        ? const Text('Running…', style: TextStyle(fontFamily: monoFont, fontSize: 12, height: 1.45, color: RiftColors.textDim, fontStyle: FontStyle.italic))
        : out.isEmpty
            ? const Text('(no output)', style: TextStyle(fontFamily: monoFont, fontSize: 12, height: 1.45, color: RiftColors.textDim, fontStyle: FontStyle.italic))
            : SelectableText(out, style: mono.copyWith(color: item.isError ? RiftColors.error : null));
    return Container(
      margin: const EdgeInsets.only(top: 6),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(color: RiftColors.sidebar, borderRadius: BorderRadius.circular(8), border: Border.all(color: RiftColors.border)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _row(
          'IN',
          _capped(4, SelectableText.rich(TextSpan(style: mono, children: [const TextSpan(text: '\$ ', style: TextStyle(color: RiftColors.accentText)), TextSpan(text: cmd)]))),
          trailing: IconButton(
            tooltip: 'Copy command',
            visualDensity: VisualDensity.compact,
            iconSize: 15,
            color: RiftColors.textDim,
            icon: const Icon(Icons.copy_rounded),
            onPressed: () {
              Clipboard.setData(ClipboardData(text: cmd));
              ScaffoldMessenger.maybeOf(context)?.showSnackBar(const SnackBar(content: Text('Command copied'), duration: Duration(seconds: 1)));
            },
          ),
        ),
        _row('OUT', _capped(8, outText), top: true),
      ]),
    );
  }
}

class _MiniDiff extends StatelessWidget {
  const _MiniDiff({required this.oldText, required this.newText});
  final String oldText;
  final String newText;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          for (final l in oldText.split('\n')) Container(color: RiftColors.removedBg, padding: const EdgeInsets.symmetric(horizontal: 10), child: Text('- $l', style: const TextStyle(fontFamily: monoFont, fontSize: 12))),
          for (final l in newText.split('\n')) Container(color: RiftColors.addedBg, padding: const EdgeInsets.symmetric(horizontal: 10), child: Text('+ $l', style: const TextStyle(fontFamily: monoFont, fontSize: 12))),
        ]),
      );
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
            child: SelectableText(text, style: TextStyle(fontFamily: monoFont, fontSize: 12, height: 1.45, color: color ?? RiftColors.text)),
          ),
        ),
      );
}

/// Card shell for prompts that need the user: accent border while open.
class _PromptCard extends StatelessWidget {
  const _PromptCard({required this.active, required this.child});
  final bool active;
  final Widget child;
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: active ? RiftColors.sidebar : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: active ? RiftColors.accent : RiftColors.border, width: active ? 1.5 : 1),
          boxShadow: active ? [BoxShadow(color: RiftColors.accent.withValues(alpha: 0.18), blurRadius: 18)] : null,
        ),
        child: child,
      );
}

/// Numbered full-width choice, like Claude Code's permission menu.
class _Choice extends StatelessWidget {
  const _Choice({required this.n, required this.label, required this.onTap, this.primary = false});
  final int n;
  final String label;
  final VoidCallback? onTap;
  final bool primary;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Material(
          color: primary ? RiftColors.accent : RiftColors.panel,
          borderRadius: BorderRadius.circular(8),
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: onTap,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
              decoration: BoxDecoration(borderRadius: BorderRadius.circular(8), border: primary ? null : Border.all(color: RiftColors.border)),
              child: Row(children: [
                Text('$n', style: TextStyle(fontFamily: monoFont, fontSize: 12.5, color: primary ? Colors.white70 : RiftColors.textDim)),
                const SizedBox(width: 12),
                Expanded(child: Text(label, style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w500, color: primary ? Colors.white : RiftColors.text))),
              ]),
            ),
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

  @override
  void dispose() {
    _feedback.dispose();
    super.dispose();
  }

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
    final denied = it.resolution == 'deny';
    return _PromptCard(
      active: !resolved,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(isPlan ? Icons.map_outlined : Icons.shield_outlined, size: 18, color: resolved ? RiftColors.textDim : RiftColors.secondary),
          const SizedBox(width: 8),
          Expanded(
            child: Text(isPlan ? 'Plan ready for review' : 'Allow ${it.text.startsWith('mcp__') ? toolSummary(it.text, const {}) : it.text}?',
                style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
          ),
          if (resolved)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(color: (denied ? RiftColors.error : RiftColors.added).withValues(alpha: 0.14), borderRadius: BorderRadius.circular(20)),
              child: Text(denied ? 'Denied' : 'Allowed', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: denied ? RiftColors.error : RiftColors.added)),
            ),
        ]),
        const SizedBox(height: 10),
        if (isPlan)
          ConstrainedBox(constraints: const BoxConstraints(maxHeight: 420), child: SingleChildScrollView(child: MarkdownBody(data: '${input['plan'] ?? ''}')))
        else ...[
          Container(
            width: double.infinity,
            decoration: BoxDecoration(color: RiftColors.panel, borderRadius: BorderRadius.circular(8)),
            child: _Mono(toolSummary(it.text, input).isEmpty ? const JsonEncoder.withIndent('  ').convert(input) : toolSummary(it.text, input)),
          ),
          if (d['decisionReason'] != null) Padding(padding: const EdgeInsets.only(top: 6), child: Text('${d['decisionReason']}', style: const TextStyle(fontSize: 12.5, color: RiftColors.textDim))),
        ],
        if (!resolved) ...[
          const SizedBox(height: 6),
          if (isPlan) ...[
            _Choice(n: 1, label: 'Approve plan', primary: true, onTap: _busy ? null : () => _decide('allow')),
            if (_revising) ...[
              const SizedBox(height: 8),
              TextField(controller: _feedback, autofocus: true, maxLines: 3, minLines: 1, decoration: const InputDecoration(hintText: 'What should change in the plan?')),
            ],
            _Choice(
              n: 2,
              label: _revising ? 'Send feedback' : 'No, keep planning…',
              onTap: _busy ? null : () => _revising && _feedback.text.trim().isNotEmpty ? _decide('deny', message: _feedback.text.trim()) : setState(() => _revising = true),
            ),
          ] else ...[
            _Choice(n: 1, label: 'Yes', primary: true, onTap: _busy ? null : () => _decide('allow')),
            if (d['canAlways'] == true) _Choice(n: 2, label: "Yes, and don't ask again", onTap: _busy ? null : () => _decide('always')),
            _Choice(n: d['canAlways'] == true ? 3 : 2, label: 'No', onTap: _busy ? null : () => _decide('deny')),
          ],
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
  /// Selected option labels per question index.
  final _selected = <int, Set<String>>{};
  final _other = <int, TextEditingController>{};
  int _tab = 0;
  bool _sending = false;

  @override
  void dispose() {
    for (final c in _other.values) {
      c.dispose();
    }
    super.dispose();
  }

  List<Map> get _qs => ((widget.item.data['questions'] as List?) ?? []).cast<Map>();
  TextEditingController _otherFor(int i) => _other.putIfAbsent(i, () => TextEditingController()..addListener(() => setState(() {})));
  String _answerOf(int i) {
    final other = _otherFor(i).text.trim();
    return other.isNotEmpty ? other : (_selected[i] ?? const {}).join(', ');
  }

  bool _answered(int i) => _answerOf(i).isNotEmpty;

  Future<void> _submit() async {
    final qs = _qs;
    if (_sending || !List.generate(qs.length, _answered).every((a) => a)) return;
    setState(() => _sending = true);
    try {
      await widget.onAnswer({for (var i = 0; i < qs.length; i++) '${qs[i]['question']}': _answerOf(i)});
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  void _pick(int i, Map q, String label) {
    final multi = q['multiSelect'] == true;
    setState(() {
      final set = _selected.putIfAbsent(i, () => {});
      if (multi) {
        set.contains(label) ? set.remove(label) : set.add(label);
      } else {
        set
          ..clear()
          ..add(label);
      }
      _otherFor(i).clear();
    });
    if (!multi) _next();
  }

  void _next() {
    if (_qs.length == 1) {
      _submit();
    } else {
      setState(() => _tab = (_tab + 1).clamp(0, _qs.length));
    }
  }

  @override
  Widget build(BuildContext context) {
    final qs = _qs;
    final answered = widget.item.resolution != null;
    final given = (widget.item.data['answers'] as Map?) ?? const {};
    if (answered) {
      return _PromptCard(
        active: false,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          for (final q in qs) ...[
            _QHeader('${q['header'] ?? ''}'),
            Text('${q['question']}', style: const TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 2),
            Text('→ ${given[q['question']] ?? ''}', style: const TextStyle(color: RiftColors.added)),
            const SizedBox(height: 10),
          ],
        ]),
      );
    }
    final single = qs.length == 1;
    final onSubmitTab = !single && _tab >= qs.length;
    return _PromptCard(
      active: true,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (!single) ...[
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(children: [
              for (var i = 0; i < qs.length; i++)
                _QTab(
                  label: '${qs[i]['header'] ?? 'Question ${i + 1}'}',
                  badge: _answered(i) ? '✓' : '${i + 1}',
                  done: _answered(i),
                  selected: _tab == i,
                  onTap: () => setState(() => _tab = i),
                ),
              _QTab(label: 'Submit', selected: onSubmitTab, onTap: () => setState(() => _tab = qs.length)),
            ]),
          ),
          const Divider(height: 1),
          const SizedBox(height: 12),
        ],
        if (onSubmitTab) ..._review(qs) else ..._question(_tab, qs[_tab], single),
      ]),
    );
  }

  List<Widget> _review(List<Map> qs) {
    final all = List.generate(qs.length, _answered).every((a) => a);
    return [
      const Text('Review your answers', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
      const SizedBox(height: 8),
      for (var i = 0; i < qs.length; i++)
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Material(
            color: RiftColors.sidebar,
            borderRadius: BorderRadius.circular(8),
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () => setState(() => _tab = i),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(border: Border.all(color: RiftColors.border), borderRadius: BorderRadius.circular(8)),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  _QHeader('${qs[i]['header'] ?? ''}'),
                  Text('${qs[i]['question']}', style: const TextStyle(fontWeight: FontWeight.w500)),
                  const SizedBox(height: 2),
                  Text(_answered(i) ? '→ ${_answerOf(i)}' : 'Not answered yet',
                      style: TextStyle(color: _answered(i) ? RiftColors.added : RiftColors.warning)),
                ]),
              ),
            ),
          ),
        ),
      const SizedBox(height: 6),
      Row(children: [
        OutlinedButton(onPressed: () => setState(() => _tab = qs.length - 1), child: const Text('Back')),
        const SizedBox(width: 8),
        Expanded(
          child: FilledButton(
            onPressed: all && !_sending ? _submit : null,
            child: Text(_sending ? 'Submitting…' : 'Submit answers'),
          ),
        ),
      ]),
    ];
  }

  List<Widget> _question(int i, Map q, bool single) {
    final multi = q['multiSelect'] == true;
    final sel = _selected[i] ?? const <String>{};
    final options = ((q['options'] as List?) ?? []).cast<Map>();
    return [
      if (single && '${q['header'] ?? ''}'.isNotEmpty) _QHeader('${q['header']}'),
      Text('${q['question']}', style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
      const SizedBox(height: 10),
      for (var n = 0; n < options.length; n++)
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: _QOption(
            index: n + 1,
            label: '${options[n]['label']}',
            description: options[n]['description'] as String?,
            multi: multi,
            selected: sel.contains('${options[n]['label']}'),
            onTap: () => _pick(i, q, '${options[n]['label']}'),
          ),
        ),
      const SizedBox(height: 2),
      TextField(
        controller: _otherFor(i),
        textInputAction: TextInputAction.next,
        onChanged: (v) {
          if (v.trim().isNotEmpty) setState(() => _selected[i]?.clear());
        },
        onSubmitted: (v) {
          if (v.trim().isNotEmpty) _next();
        },
        decoration: const InputDecoration(hintText: 'Other… type your own answer'),
      ),
      const SizedBox(height: 12),
      Row(children: [
        if (!single && i > 0) ...[
          OutlinedButton(onPressed: () => setState(() => _tab = i - 1), child: const Text('Back')),
          const SizedBox(width: 8),
        ],
        Expanded(
          child: FilledButton(
            onPressed: _answered(i) && !_sending ? _next : null,
            child: Text(single ? (_sending ? 'Submitting…' : 'Submit') : 'Next'),
          ),
        ),
      ]),
    ];
  }
}

class _QHeader extends StatelessWidget {
  const _QHeader(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => text.isEmpty
      ? const SizedBox.shrink()
      : Padding(
          padding: const EdgeInsets.only(bottom: 3),
          child: Text(text.toUpperCase(), style: const TextStyle(fontSize: 11, color: RiftColors.accentText, letterSpacing: 1, fontWeight: FontWeight.w600)),
        );
}

class _QTab extends StatelessWidget {
  const _QTab({required this.label, required this.selected, required this.onTap, this.badge, this.done = false});
  final String label;
  final String? badge;
  final bool selected;
  final bool done;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    child: Container(
      padding: const EdgeInsets.fromLTRB(10, 6, 10, 8),
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: selected ? RiftColors.accent : Colors.transparent, width: 2))),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        if (badge != null) ...[
          Container(
            width: 18,
            height: 18,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: done ? RiftColors.added : RiftColors.sidebar,
              border: Border.all(color: done ? RiftColors.added : RiftColors.border),
            ),
            child: Text(badge!, style: TextStyle(fontSize: 10, color: done ? Colors.black : RiftColors.textDim)),
          ),
          const SizedBox(width: 6),
        ],
        Text(label, style: TextStyle(fontSize: 13, fontWeight: selected ? FontWeight.w600 : FontWeight.w400, color: selected ? RiftColors.text : RiftColors.textDim)),
      ]),
    ),
  );
}

class _QOption extends StatelessWidget {
  const _QOption({required this.index, required this.label, required this.multi, required this.selected, required this.onTap, this.description});
  final int index;
  final String label;
  final String? description;
  final bool multi;
  final bool selected;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Material(
    color: selected ? RiftColors.accent.withValues(alpha: 0.18) : RiftColors.sidebar,
    borderRadius: BorderRadius.circular(8),
    child: InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: onTap,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          border: Border.all(color: selected ? RiftColors.accent : RiftColors.border),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(
            width: 22,
            child: multi
                ? Icon(selected ? Icons.check_box : Icons.check_box_outline_blank, size: 18, color: selected ? RiftColors.accentText : RiftColors.textDim)
                : Text('$index', style: const TextStyle(fontFamily: monoFont, fontSize: 12, color: RiftColors.textDim)),
          ),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(label, style: const TextStyle(fontWeight: FontWeight.w500)),
              if (description != null && description!.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(description!, style: const TextStyle(fontSize: 12.5, color: RiftColors.textDim)),
              ],
            ]),
          ),
        ]),
      ),
    ),
  );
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
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: Text(err ? 'Stopped: ${data['error'] ?? data['subtype']}' : 'Done in ${secs.toStringAsFixed(0)}s',
            style: TextStyle(fontSize: 11.5, color: err ? RiftColors.error : RiftColors.textDim)),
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
    return Material(
      color: RiftColors.sidebar,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
          decoration: BoxDecoration(border: Border.all(color: RiftColors.border), borderRadius: BorderRadius.circular(10)),
          child: Row(children: [
            const Icon(Icons.difference_outlined, size: 18, color: RiftColors.accentText),
            const SizedBox(width: 10),
            Expanded(child: Text('${files.length} file${files.length == 1 ? '' : 's'} changed', style: const TextStyle(fontWeight: FontWeight.w500))),
            Text('+$added ', style: const TextStyle(color: RiftColors.added, fontFamily: monoFont, fontSize: 12)),
            Text('−$removed', style: const TextStyle(color: RiftColors.removed, fontFamily: monoFont, fontSize: 12)),
            const SizedBox(width: 4),
            const Icon(Icons.chevron_right, color: RiftColors.textDim),
          ]),
        ),
      ),
    );
  }
}
