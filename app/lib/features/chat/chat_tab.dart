import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../core/errors.dart';
import '../../core/file_icons.dart';
import '../../core/providers.dart';
import '../../core/skeleton.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import 'attachment_view.dart';
import 'chat_controller.dart';
import 'composer.dart';
import 'edit_diff.dart';
import 'email_card.dart';
import 'empty_chat.dart';
import 'links.dart';
import 'message_selection.dart';
import 'message_text.dart';
import 'preview_sheet.dart';
import 'prompt_actions.dart';
import 'reply_animation.dart';
import 'rich_markdown.dart';
import 'subagents_sheet.dart';
import 'working_line.dart';
import '../../core/host.dart';
import '../../core/app_icons.dart';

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
  bool _showJump = false;

  /// The row under the last touch, for the selection menu's "Copy message".
  ChatItem? _touched;

  String? _touchedMessage() => switch (_touched) {
        ChatItem(kind: ItemKind.assistant, :final text) when text.trim().isNotEmpty => plainMessage(text),
        ChatItem(kind: ItemKind.user, :final text) when text.trim().isNotEmpty => text,
        _ => null,
      };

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
      // reversed list: pixels 0 is the newest message; show the pill once scrolled up
      final far = _scroll.position.pixels > 240;
      if (far != _showJump && mounted) setState(() => _showJump = far);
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
            child: Stack(children: [
              Positioned.fill(
                // One selection area for the whole conversation, so a drag can run across
                // paragraphs, replies split by tool calls, and messages.
                child: MessageSelectionArea(
                    message: _touchedMessage,
                    child: ListView.builder(
                      controller: _scroll,
                      reverse: true,
                      padding: const EdgeInsets.fromLTRB(14, 14, 14, 8),
                      itemCount: items.length + (c.loading ? 1 : 0),
                      // New items shift every index: keys keep each row's state with its item.
                      findChildIndexCallback: (key) {
                        final i = key is ObjectKey ? items.indexWhere((it) => identical(it, key.value)) : -1;
                        return i < 0 ? null : i;
                      },
                      itemBuilder: (context, i) {
                        if (i == items.length) return SkeletonChat(turns: items.isEmpty ? 4 : 1, padding: EdgeInsets.zero);
                        final it = items[i];
                        // tighter rhythm between consecutive tool rows, like a timeline
                        final next = i > 0 ? items[i - 1] : null;
                        final gap = it.kind == ItemKind.tool && next?.kind == ItemKind.tool ? 4.0 : 14.0;
                        return Padding(
                          key: ObjectKey(it),
                          padding: EdgeInsets.only(bottom: gap),
                          child: Listener(
                            onPointerDown: (_) => _touched = it,
                            child: SelectionLines(trailingBreak: true, child: ItemEntrance(item: it, builder: (fresh) => _item(it, fresh))),
                          ),
                        );
                      },
                    ),
                  ),
              ),
              // Fades away when the first message is sent.
              Positioned.fill(
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 220),
                  child: items.isEmpty && !c.loading ? EmptyChat(chat: c, input: _input) : const IgnorePointer(child: SizedBox.expand()),
                ),
              ),
              if (_showJump)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 10,
                  child: Center(
                    child: _JumpPill(
                      onTap: () {
                        if (_scroll.hasClients) _scroll.animateTo(0, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
                      },
                    ),
                  ),
                ),
            ]),
          ),
          if (c.subagents.isNotEmpty) SubagentsStrip(chat: c),
          AnimatedSize(
            duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 200),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: c.busy ? WorkingLine(chat: c) : const SizedBox(width: double.infinity),
          ),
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

  Widget _item(ChatItem it, bool fresh) {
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
      ItemKind.assistant => _Assistant(chat: c, text: it.text, streaming: it.streaming, fresh: fresh),
      ItemKind.tool => switch (EmailInfo.from(it)) {
          final EmailInfo e => EmailCard(item: it, email: e, chat: c),
          null => _ToolRow(item: it, chat: c),
        },
      ItemKind.permission => _PermissionCard(item: it, chat: c),
      // Once answered, the AskUserQuestion row above shows the answers: don't repeat them.
      ItemKind.question when it.resolution != null && c.hasQuestionRow => const SizedBox.shrink(),
      ItemKind.question => _QuestionCard(item: it, onAnswer: (a) => c.answer(it, a).catchError(_err), onSkip: () => c.declineQuestion(it).catchError(_err)),
      ItemKind.result => _TurnResult(data: it.data),
      ItemKind.changes => _TurnChanges(data: it.data, onTap: () => widget.onShowTurnChanges(it.data['before'] as String, it.data['after'] as String)),
      ItemKind.error => _Bulleted(dot: RiftColors.error, child: Text(it.text, style: const TextStyle(color: RiftColors.error, height: 1.45))),
    };
  }
}

/// Leading timeline dot, like Claude Code's transcript.
class _Bulleted extends StatelessWidget {
  const _Bulleted({required this.dot, required this.child});
  final Color dot;
  final Widget child;
  @override
  Widget build(BuildContext context) => Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(width: 18, child: Padding(padding: const EdgeInsets.only(top: 7), child: _Dot(color: dot))),
        Expanded(child: child),
      ]);
}

class _Dot extends StatelessWidget {
  const _Dot({required this.color});
  final Color color;
  @override
  Widget build(BuildContext context) => Align(
        alignment: Alignment.topLeft,
        child: Container(width: 7, height: 7, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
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
  Widget build(BuildContext context) => Align(
        alignment: Alignment.centerRight,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.88),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: RiftColors.text.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              if (attachments.isNotEmpty || files.isNotEmpty || uploads.isNotEmpty || images > 0) ...[
                SentAttachments(chat: chat, refs: attachments, files: [for (final f in files) _parse(f)], legacyUploads: uploads, legacyImages: images),
                if (text.isNotEmpty) const SizedBox(height: 8),
              ],
              if (text.isNotEmpty) Text(text, style: const TextStyle(fontSize: 15, height: 1.4, color: RiftColors.text)),
            ]),
          ),
        ),
      );
}

class _Assistant extends StatelessWidget {
  const _Assistant({required this.chat, required this.text, required this.streaming, required this.fresh});
  final ChatController chat;
  final String text;
  final bool streaming;
  final bool fresh;
  @override
  Widget build(BuildContext context) => ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 19),
        // The reply spans the full width and keeps [claudeGutter] free itself: quotes put buttons there.
        child: Stack(children: [
          SizedBox(width: double.infinity, child: SmoothReply(text: text, chat: chat, streaming: streaming, fresh: fresh)),
          Positioned(left: 0, top: 3, child: ClaudeMark(pulsing: streaming)),
        ]),
      );
}

const _claudeSvg = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24"><path fill="#D97757" fill-rule="evenodd" clip-rule="evenodd" '
    'd="M20.998 10.949H24v3.102h-3v3.028h-1.487V20H18v-2.921h-1.487V20H15v-2.921H9V20H7.488v-2.921H6V20H4.487v-2.921H3V14.05H0V10.95h3V5h17.998v5.949z'
    'M6 10.949h1.488V8.102H6v2.847zm10.51 0H18V8.102h-1.49v2.847z"/></svg>';

/// Claude Code's mark before each of Claude's messages (same as the VS Code and JetBrains chats); pulses while streaming.
class ClaudeMark extends StatefulWidget {
  const ClaudeMark({super.key, this.size = 16, this.pulsing = false});
  final double size;
  final bool pulsing;
  @override
  State<ClaudeMark> createState() => _ClaudeMarkState();
}

class _ClaudeMarkState extends State<ClaudeMark> with SingleTickerProviderStateMixin {
  late final _anim = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100));

  @override
  void initState() {
    super.initState();
    if (widget.pulsing) _anim.repeat(reverse: true);
  }

  @override
  void didUpdateWidget(ClaudeMark old) {
    super.didUpdateWidget(old);
    if (widget.pulsing && !_anim.isAnimating) _anim.repeat(reverse: true);
    if (!widget.pulsing && _anim.isAnimating) _anim.animateTo(0, duration: const Duration(milliseconds: 150));
  }

  @override
  void dispose() {
    _anim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
        opacity: Tween(begin: 1.0, end: 0.3).animate(_anim),
        child: SvgPicture.string(_claudeSvg, width: widget.size, height: widget.size),
      );
}

/// Display name for a tool: MCP tools show their server ("Rift", "ClickUp"), not the raw id.
String toolLabel(String name) {
  if (!name.startsWith('mcp__')) return name;
  final parts = name.split('__');
  final server = parts.length > 1 ? parts[1] : name;
  if (server == 'rift') return 'Rift';
  return server.replaceFirst(RegExp('^claude_ai_'), '').replaceAll('_', ' ');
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
    'AskUserQuestion' => () {
        final n = (input['questions'] as List?)?.length ?? 0;
        return '$n question${n == 1 ? '' : 's'}';
      }(),
    'ExitPlanMode' => 'plan',
    _ => name.startsWith('mcp__') ? _mcpSummary(name, input) : input.isEmpty ? '' : jsonEncode(input),
  };
}

/// `mcp__claude_ai_ClickUp__clickup_get_task` + {task_id: …} → "get task  abc123".
String _mcpSummary(String name, Map<String, dynamic> input) {
  final parts = name.split('__');
  final server = parts.length > 1 ? parts[1].replaceFirst(RegExp('^claude_ai_'), '').toLowerCase() : '';
  var tool = parts.length > 2 ? parts.skip(2).join(' ') : name;
  if (tool.toLowerCase().startsWith('${server}_')) tool = tool.substring(server.length + 1);
  tool = tool.replaceAll('_', ' ');
  for (final k in const ['name', 'title', 'query', 'task_id', 'url', 'path', 'description']) {
    final v = input[k];
    if (v is String && v.isNotEmpty) return '$tool  ${v.replaceAll('\n', ' ')}';
  }
  return tool;
}

AppIconData toolIcon(String name) => switch (name) {
      'Bash' => AppIcons.terminal,
      'Edit' || 'MultiEdit' || 'Write' || 'NotebookEdit' => AppIcons.edit,
      'Read' => AppIcons.fileText,
      'Grep' || 'Glob' => AppIcons.search,
      'WebFetch' || 'WebSearch' => AppIcons.globe,
      'TodoWrite' => AppIcons.listChecks,
      'AskUserQuestion' => AppIcons.help,
      'ExitPlanMode' => AppIcons.clipboardList,
      'Task' || 'Agent' => AppIcons.multiAgent,
      _ => name.startsWith('mcp__rift') ? AppIcons.smartphone : AppIcons.puzzlePiece,
    };

/// Project-relative form of a path from a tool call.
String _rel(ChatController chat, String p) {
  final root = chat.project.endsWith('/') ? chat.project : '${chat.project}/';
  return p.startsWith(root) ? p.substring(root.length) : p;
}

/// Files a Grep or Glob found, from its text output.
List<String> foundFiles(ChatItem it, ChatController chat) {
  if (!(it.text == 'Grep' || it.text == 'Glob') || !it.done || it.isError) return const [];
  final content = it.text == 'Grep' && it.data['output_mode'] == 'content';
  final seen = <String>{};
  final lines = (it.output ?? '').split('\n');
  for (final raw in lines.take(3000)) {
    final l = raw.trim();
    if (l.isEmpty || l.startsWith('Found ') || l.startsWith('No ') || l.startsWith('(') || l.startsWith('[')) continue;
    String? p;
    if (content) {
      p = RegExp(r'^(.+?):\d+[:-]').firstMatch(l)?.group(1);
    } else if (!l.contains(': ')) {
      p = l;
    }
    if (p != null && (p.contains('/') || p.contains('.'))) seen.add(_rel(chat, p));
  }
  return seen.toList();
}

const _editTools = {'Edit', 'MultiEdit', 'Write', 'NotebookEdit'};

final _cmdFile = RegExp(r'''(?<![\w/.@\-])((?:/|\.{1,2}/)?(?:[\w@.\-]+/)*[\w@\-][\w@.\-]*\.(?:dart|ts|tsx|mts|js|jsx|mjs|cjs|json|yaml|yml|toml|md|swift|kt|kts|java|gradle|py|rb|go|rs|c|h|cc|cpp|m|mm|css|scss|html|xml|plist|sh|lock|txt|sql|arb|proto|env))(?![\w/\-])''');

/// Files a Bash command names (`sed -n 1,9p lib/a.dart`), relative to the project. A leading
/// `cd dir &&` is applied to relative paths.
List<String> commandFiles(ChatItem it, ChatController chat) {
  if (it.text != 'Bash') return const [];
  final cmd = (it.data['command'] ?? '').toString();
  // `cd dir && …`, `cd dir; …` or `cd dir` on its own line: later relative names are inside dir.
  final cd = RegExp(r'^\s*cd\s+([^\s&;|]+)\s*(?:&&|;|\n)').firstMatch(cmd)?.group(1)?.replaceFirst(RegExp(r'/+$'), '');
  final out = <String>{};
  for (final m in _cmdFile.allMatches(cmd)) {
    var p = m.group(1)!;
    if (p.startsWith('./')) p = p.substring(2);
    if (!p.startsWith('/') && cd != null && !cd.startsWith('/') && !p.startsWith('..')) p = '$cd/$p';
    if (cd != null && cd.startsWith('/') && !p.startsWith('/')) p = '$cd/$p';
    p = _rel(chat, p);
    if (p.startsWith('/') || p.startsWith('..') || p.startsWith('~')) continue; // outside the project
    out.add(p);
  }
  return out.toList();
}

/// Whether a Bash command looks like it writes files (in-place edits, redirects, moves), for
/// when the agent didn't report the change itself (e.g. the file was already modified).
final _writeCmd = RegExp(r'''(?:^|[;&|(]\s*|\s)(?:sed\s+(?:-\w*\s+)*-i|perl\s+(?:-\w*\s+)*-\w*i|tee\b|mv\b|cp\b|rm\b|touch\b|patch\b|git\s+(?:apply|checkout|restore|mv|rm)\b|dart\s+format\b|prettier\b.*--write)|[^<>&2]>{1,2}\s*[\w./]''');
bool _writesFiles(ChatItem it) => _writeCmd.hasMatch((it.data['command'] ?? '').toString().replaceAll(RegExp(r'[12]?>\s*/dev/null|2>&1'), ''));

const _filePrograms = {
  'cat', 'sed', 'head', 'tail', 'less', 'more', 'nl', 'wc', 'grep', 'egrep', 'fgrep', 'rg', 'awk', 'cut', 'sort', 'uniq', 'tr', 'diff', //
  'tee', 'cp', 'mv', 'touch', 'perl', 'cd', 'ls', 'pwd', 'echo', 'printf', 'sleep', 'true',
};

/// Names of the files a command changed, or names when all it does is read or edit files (`cat`,
/// `sed`, `grep`…). Empty when the command itself matters more, like `flutter test test/a.dart`.
List<String> bashFileNames(ChatItem it) {
  if (it.files.isNotEmpty) return {for (final f in it.files) baseName(f.path)}.toList();
  final cmd = '${it.data['command'] ?? ''}';
  if (cmd.contains('<<')) return const [];
  // Quoted text is mostly search patterns, which may hold separators and file names.
  final bare = cmd.replaceAll(RegExp(r""""(?:\\.|[^"\\])*"|'[^']*'"""), '""').replaceAll(RegExp(r'\d?>&\d|&>'), ' ');
  for (final part in bare.split(RegExp(r'[|&;\n]+'))) {
    final program = part.trim().split(RegExp(r'\s+')).first;
    if (program.isNotEmpty && !_filePrograms.contains(program)) return const [];
  }
  Set<String> names(String s) => {for (final m in _cmdFile.allMatches(s)) baseName(m.group(1)!)};
  final found = names(bare);
  return (found.isEmpty ? names(cmd) : found).toList();
}

/// Files a Bash command changed: name, +/− counts; tap for the diff.
/// The program a shell command really runs: `cd x; python3 - <<EOF …` → `python3`.
String _program(String cmd) {
  for (final seg in cmd.split(RegExp(r'&&|\|\||;|\n'))) {
    final words = seg.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty && !RegExp(r'^\w+=').hasMatch(w)).toList();
    if (words.isEmpty || const {'cd', 'set', 'export'}.contains(words.first)) continue;
    final w = words.first;
    return w.contains('/') ? w.substring(w.lastIndexOf('/') + 1) : w;
  }
  return 'shell';
}

class _ChangedFiles extends StatelessWidget {
  const _ChangedFiles({required this.item, required this.chat});
  final ChatItem item;
  final ChatController chat;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          for (final f in item.files)
            InkWell(
              borderRadius: BorderRadius.circular(6),
              onTap: () => f.deleted ? null : showDiffPreview(context, chat, f),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(children: [
                  Expanded(child: _FileName(path: f.path, deleted: f.deleted, onTap: () => f.deleted ? showDiffPreview(context, chat, f) : showFilePreview(context, chat, f.path))),
                  const SizedBox(width: 6),
                  DiffCounts(f),
                  const AppIcon(AppIcons.chevronRight, size: 16, color: RiftColors.textDim),
                ]),
              ),
            ),
          if (item.moreFiles > 0) Text('  +${item.moreFiles} more files', style: const TextStyle(fontSize: 12, color: RiftColors.textDim)),
        ]),
      );
}

/// What a command does to the files it names: `Edit`, `Read`, or just `Bash`.
String bashLabel(ChatItem it, {required bool hasFiles}) => it.files.isNotEmpty || (hasFiles && _writesFiles(it)) ? 'Edit' : hasFiles ? 'Read' : 'Bash';

/// File icon and name with its folder dimmed; tap to preview.
class _FileName extends StatelessWidget {
  const _FileName({required this.path, required this.onTap, this.showDir = true, this.suffix, this.deleted = false});
  final String path;
  final VoidCallback onTap;
  final bool showDir;
  final bool deleted;
  final String? suffix; // e.g. "lines 70-105"
  @override
  Widget build(BuildContext context) {
    final i = path.lastIndexOf('/');
    final dir = showDir && i > 0 ? path.substring(0, i) : '';
    final name = baseName(path);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Row(children: [
        fileBadge(name),
        const SizedBox(width: 6),
        Flexible(
          child: Text.rich(
            TextSpan(children: [
              TextSpan(
                text: name.isEmpty ? path : name,
                style: TextStyle(fontSize: 13.5, color: deleted ? RiftColors.removed : RiftColors.text, fontWeight: FontWeight.w500, decoration: deleted ? TextDecoration.lineThrough : null),
              ),
              if (dir.isNotEmpty) TextSpan(text: '  $dir', style: const TextStyle(fontFamily: monoFont, fontSize: 11.5, color: RiftColors.textDim)),
              if (suffix != null) TextSpan(text: '  $suffix', style: const TextStyle(fontSize: 12, color: RiftColors.textDim)),
            ]),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ]),
    );
  }
}

/// One tool call: "● Bash  npm test" with status dot; edits show their diff, searches the files
/// they found, Task/Agent its subagent's steps.
class _ToolRow extends StatefulWidget {
  const _ToolRow({required this.item, required this.chat});
  final ChatItem item;
  final ChatController chat;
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
    final chat = widget.chat;
    final isBash = it.text == 'Bash';
    final patch = _editTools.contains(it.text) ? it.patch : null;
    final readPath = it.text == 'Read' && it.data['file_path'] is String ? _rel(chat, it.data['file_path'] as String) : null;
    final filePath = patch?.path ?? readPath;
    final changed = it.files;
    final files = isBash ? [for (final f in commandFiles(it, chat)) if (!changed.any((c) => c.path == f)) f] : foundFiles(it, chat);
    final desc = isBash ? (it.data['description'] ?? '').toString() : '';
    final bashEdit = isBash && changed.isNotEmpty;
    final summary = desc.isNotEmpty
        ? desc
        : bashEdit
            ? '${changed.length + it.moreFiles} file${changed.length + it.moreFiles == 1 ? '' : 's'} · via ${_program('${it.data['command'] ?? ''}')}'
            : toolSummary(it.text, it.data);
    final todos = it.text == 'TodoWrite' ? (it.data['todos'] as List?) ?? [] : const [];
    final dot = !it.done ? RiftColors.accentText : it.isError ? RiftColors.error : RiftColors.textDim;
    final readLine = (it.data['offset'] as num?)?.toInt();
    final readLimit = (it.data['limit'] as num?)?.toInt();
    final range = it.text == 'Read' && readLimit != null && readLimit > 0 ? 'lines ${readLine ?? 1}-${(readLine ?? 1) + readLimit - 1}' : null;
    final label = isBash ? bashLabel(it, hasFiles: files.isNotEmpty) : toolLabel(it.text);
    void openFile() {
      final added = patch?.addedLines ?? const <int>{};
      final first = added.isEmpty ? null : added.reduce((a, b) => a < b ? a : b);
      showFilePreview(context, chat, filePath!, line: first ?? (readLine != null && readLine > 1 ? readLine : null), changed: added);
    }
    void toggle() => setState(() => _userOpen = !_open);
    final opensSheet = patch != null && !it.isError;
    return _ToolLead(
      icon: filePath != null ? null : _toolIcon(label),
      color: dot,
      pulse: !it.done,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: opensSheet ? () => showDiffPreview(context, chat, patch) : toggle,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(children: [
              Text(label, style: TextStyle(fontSize: 14, color: it.isError ? RiftColors.error : (!it.done && filePath != null) ? RiftColors.accentText : RiftColors.textDim)),
              const SizedBox(width: 8),
              Expanded(
                child: filePath != null
                    ? _FileName(path: filePath, onTap: openFile, showDir: false, suffix: range)
                    : Text(summary, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontFamily: bashEdit ? null : monoFont, fontSize: bashEdit ? 13 : 12.5, color: RiftColors.textDim)),
              ),
              if (patch != null) ...[const SizedBox(width: 6), DiffCounts(patch)],
              if (changed.length > 1) ...[
                const SizedBox(width: 6),
                DiffCounts(FilePatch.fromJson({'path': '', 'hunks': const [], 'added': changed.fold<int>(0, (a, f) => a + f.added), 'removed': changed.fold<int>(0, (a, f) => a + f.removed)})),
              ] else if (files.isNotEmpty && !isBash)
                Text('  ${files.length} file${files.length == 1 ? '' : 's'}', style: const TextStyle(fontSize: 12, color: RiftColors.textDim)),
              AppIcon(opensSheet ? AppIcons.chevronRight : _open ? AppIcons.chevronUp : AppIcons.chevronDown, size: 18, color: RiftColors.textDim),
            ]),
          ),
        ),
        if (todos.isNotEmpty) _Todos(todos: todos),
        if (it.text == 'AskUserQuestion' && it.data['questions'] is List) _AnsweredQuestions(item: it),
        if (patch != null && !it.isError)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: InlineDiff(patch: patch, maxLines: 8, onMore: () => showDiffPreview(context, chat, patch)),
          ),
        if (it.images.isNotEmpty) ToolImages(chat: chat, images: attachmentRefs(it.images)),
        if (changed.isNotEmpty) _ChangedFiles(item: it, chat: chat),
        if (files.isNotEmpty && !bashEdit) _FileChips(chat: chat, files: files, title: summary),
        if (it.children.isNotEmpty) SubagentSteps(item: it, chat: chat),
        if (_open && isBash)
          _BashBody(item: it, chat: chat)
        else if (it.text == 'ExitPlanMode' && it.data['plan'] is String && _open)
          Padding(padding: const EdgeInsets.only(top: 6), child: RichMarkdown(text: it.data['plan'] as String, chat: chat, ownSelection: false))
        else if (it.text != 'AskUserQuestion' && (_open || (patch != null && it.isError)))
          Container(
            margin: const EdgeInsets.only(top: 6),
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(color: RiftColors.sidebar, borderRadius: BorderRadius.circular(8), border: Border.all(color: RiftColors.border)),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (patch == null) _Mono(const JsonEncoder.withIndent('  ').convert(it.data), chat: chat),
              if (it.output != null && it.output!.isNotEmpty) ...[
                if (patch == null) const Divider(),
                _Mono(it.output!, chat: chat, color: it.isError ? RiftColors.error : null),
              ],
            ]),
          ),
      ]),
    );
  }
}

/// Answers to an AskUserQuestion call, by question index. Prefers `answers` on the input; otherwise
/// parses Claude Code's result text: `User has answered your questions: "Q"="A", "Q2"="A2". …`.
List<String> questionAnswers(Map<String, dynamic> input, String? output) {
  final qs = (input['questions'] as List?) ?? const [];
  final given = input['answers'];
  return [
    for (final q in qs.whereType<Map>())
      () {
        final text = '${q['question'] ?? ''}';
        if (given is Map && given[text] is String) return given[text] as String;
        if (output == null) return '';
        final key = '"$text"="';
        final i = output.indexOf(key);
        if (i < 0) return '';
        final start = i + key.length;
        for (var j = output.indexOf('"', start); j >= 0; j = output.indexOf('"', j + 1)) {
          final rest = output.substring(j + 1);
          if (rest.isEmpty || rest.startsWith(', "') || rest.startsWith('.')) return output.substring(start, j);
        }
        return output.substring(start);
      }(),
  ];
}

class _AnsweredQuestions extends StatelessWidget {
  const _AnsweredQuestions({required this.item});
  final ChatItem item;
  @override
  Widget build(BuildContext context) {
    final qs = (item.data['questions'] as List).whereType<Map>().toList();
    final answers = questionAnswers(item.data, item.output);
    return Container(
      margin: const EdgeInsets.only(top: 6),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      decoration: BoxDecoration(color: RiftColors.sidebar, borderRadius: BorderRadius.circular(8), border: Border.all(color: RiftColors.border)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        for (var i = 0; i < qs.length; i++) ...[
          if (i > 0) const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              if ('${qs[i]['header'] ?? ''}'.isNotEmpty)
                Text('${qs[i]['header']}'.toUpperCase(), style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600, letterSpacing: .8, color: RiftColors.accentText)),
              const SizedBox(height: 2),
              Text('${qs[i]['question'] ?? ''}', style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500, color: RiftColors.text)),
              const SizedBox(height: 4),
              Text(
                answers[i].isNotEmpty ? '→ ${answers[i]}' : item.done ? '(no answer)' : 'Waiting for your answer…',
                style: TextStyle(fontSize: 13, color: answers[i].isNotEmpty ? RiftColors.added : RiftColors.textDim),
              ),
            ]),
          ),
        ],
      ]),
    );
  }
}

class _Todos extends StatelessWidget {
  const _Todos({required this.todos});
  final List todos;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          for (final t in todos.cast<Map>())
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(children: [
                AppIcon(
                  t['status'] == 'completed' ? AppIcons.circleCheck : t['status'] == 'in_progress' ? AppIcons.radioButtonChecked : AppIcons.radioButton,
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
      );
}

/// The first few files a search found, as tappable chips, then "+N more".
class _FileChips extends StatelessWidget {
  const _FileChips({required this.chat, required this.files, required this.title});
  final ChatController chat;
  final List<String> files;
  final String title;
  static const _shown = 5;

  Widget _chip(String label, VoidCallback onTap, {bool dim = false, bool file = false}) {
    return Material(
      color: RiftColors.panel,
      borderRadius: BorderRadius.circular(6),
      child: InkWell(
        borderRadius: BorderRadius.circular(6),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            if (file) ...[fileBadge(label, size: 15), const SizedBox(width: 5)],
            Text(label, style: TextStyle(fontFamily: monoFont, fontSize: 11.5, color: dim ? RiftColors.textDim : RiftColors.text)),
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 5),
        child: Wrap(spacing: 5, runSpacing: 5, children: [
          for (final f in files.take(_shown)) _chip(baseName(f), () => showFilePreview(context, chat, f), file: true),
          if (files.length > _shown) _chip('+${files.length - _shown} more', () => showFileList(context, chat, title, files), dim: true),
        ]),
      );
}

/// What a Task/Agent's subagent is doing: its last steps while it runs, a summary once done.
class SubagentSteps extends StatelessWidget {
  const SubagentSteps({super.key, required this.item, required this.chat});
  final ChatItem item;
  final ChatController chat;

  /// One-line description of a subagent step (used by the subagents sheet too).
  static String stepLabel(ChatItem c, ChatController chat) => SubagentSteps(item: c, chat: chat)._label(c);

  String? _path(ChatItem c) {
    if (c.patch != null) return c.patch!.path;
    final p = c.data['file_path'] ?? c.data['notebook_path'];
    return p is String ? _rel(chat, p) : null;
  }

  String _label(ChatItem c) {
    final p = _path(c);
    final found = foundFiles(c, chat);
    return switch (c.text) {
      'Read' => 'Read ${baseName(p ?? '')}',
      'Edit' || 'MultiEdit' || 'Write' || 'NotebookEdit' => '${c.text} ${baseName(p ?? '')}${c.patch != null ? '  +${c.patch!.added} −${c.patch!.removed}' : ''}',
      'Grep' || 'Glob' => '${c.text} ${c.data['pattern'] ?? ''}${found.isNotEmpty ? '  · ${found.length} file${found.length == 1 ? '' : 's'}' : ''}',
      'Bash' => '\$ ${(c.data['description'] ?? c.data['command'] ?? '').toString().split('\n').first}',
      _ => '${toolLabel(c.text)} ${toolSummary(c.text, c.data)}',
    };
  }

  @override
  Widget build(BuildContext context) {
    final steps = item.children;
    final touched = <String>{
      for (final c in steps) ...[
        if (_path(c) != null) _path(c)!,
        ...foundFiles(c, chat),
      ],
    }.toList();
    const style = TextStyle(fontFamily: monoFont, fontSize: 12, color: RiftColors.textDim);
    if (item.done) {
      final reads = steps.where((c) => c.text == 'Read').length;
      final searches = steps.where((c) => c.text == 'Grep' || c.text == 'Glob').length;
      final edits = steps.where((c) => _editTools.contains(c.text)).length;
      final other = steps.length - reads - searches - edits;
      final parts = [
        if (reads > 0) 'Read $reads file${reads == 1 ? '' : 's'}',
        if (searches > 0) '$searches search${searches == 1 ? '' : 'es'}',
        if (edits > 0) '$edits edit${edits == 1 ? '' : 's'}',
        if (other > 0) '$other other step${other == 1 ? '' : 's'}',
      ];
      return Padding(
        padding: const EdgeInsets.only(top: 3),
        child: InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: touched.isEmpty ? null : () => showFileList(context, chat, toolSummary(item.text, item.data), touched),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(children: [
              const Text('└ ', style: style),
              Expanded(child: Text(parts.join(' · '), style: style)),
              if (touched.isNotEmpty) Text('${touched.length} files ›', style: style.copyWith(color: RiftColors.accentText)),
            ]),
          ),
        ),
      );
    }
    final recent = steps.length > 6 ? steps.sublist(steps.length - 6) : steps;
    return Padding(
      padding: const EdgeInsets.only(top: 3),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (steps.length > recent.length) Text('  … ${steps.length - recent.length} earlier steps', style: style),
        for (final c in recent)
          InkWell(
            onTap: _path(c) == null ? null : () => showFilePreview(context, chat, _path(c)!),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 1.5),
              child: Row(children: [
                AppIcon(toolIcon(c.text), size: 13, color: c.done ? (c.isError ? RiftColors.error : RiftColors.textDim) : RiftColors.accentText),
                const SizedBox(width: 6),
                Expanded(child: Text(_label(c), maxLines: 1, overflow: TextOverflow.ellipsis, style: style.copyWith(color: c.done ? RiftColors.textDim : RiftColors.text))),
              ]),
            ),
          ),
      ]),
    );
  }
}

/// Selectable text whose URLs can be tapped (tool output, commands).
class _LinkText extends StatefulWidget {
  const _LinkText(this.text, {required this.style, required this.chat, this.prefix});
  final String text;
  final TextStyle style;
  final ChatController chat;
  final InlineSpan? prefix;
  @override
  State<_LinkText> createState() => _LinkTextState();
}

class _LinkTextState extends State<_LinkText> {
  final _recognizers = <TapGestureRecognizer>[];

  void _clear() {
    for (final r in _recognizers) {
      r.dispose();
    }
    _recognizers.clear();
  }

  @override
  void dispose() {
    _clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _clear();
    final body = linkifySpans(widget.text, widget.style, (url) => openLink(context, widget.chat, url), _recognizers);
    return SelectableText.rich(widget.prefix == null ? body : TextSpan(style: widget.style, children: [widget.prefix!, body]));
  }
}

/// Terminal-style Bash body: IN (the command) and OUT (its output), each capped to a few lines
/// and scrollable.
class _BashBody extends StatelessWidget {
  const _BashBody({required this.item, required this.chat});
  final ChatItem item;
  final ChatController chat;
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
        // Padding outside the scroll view, so text clips short of the borders instead of on them.
        child: Padding(padding: const EdgeInsets.fromLTRB(0, 7, 10, 7), child: SingleChildScrollView(child: child)),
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
            : _LinkText(out, chat: chat, style: mono.copyWith(color: item.isError ? RiftColors.error : null));
    return Container(
      margin: const EdgeInsets.only(top: 6),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(color: RiftColors.sidebar, borderRadius: BorderRadius.circular(8), border: Border.all(color: RiftColors.border)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _row(
          'IN',
          _capped(4, _LinkText(cmd, chat: chat, style: mono, prefix: const TextSpan(text: '\$ ', style: TextStyle(color: RiftColors.accentText)))),
          trailing: IconButton(
            tooltip: 'Copy command',
            visualDensity: VisualDensity.compact,
            iconSize: 15,
            color: RiftColors.textDim,
            icon: const AppIcon(AppIcons.copy),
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

class _Mono extends StatelessWidget {
  const _Mono(this.text, {required this.chat, this.color});
  final String text;
  final ChatController chat;
  final Color? color;
  @override
  Widget build(BuildContext context) => ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 320),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(10),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: _LinkText(text, chat: chat, style: TextStyle(fontFamily: monoFont, fontSize: 12, height: 1.45, color: color ?? RiftColors.text)),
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

/// "Approved · Auto mode", "Rejected"… on a decided card.
class _StatusChip extends StatelessWidget {
  const _StatusChip({required this.label, required this.good});
  final String label;
  final bool good;
  @override
  Widget build(BuildContext context) {
    final c = good ? RiftColors.added : RiftColors.error;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(color: c.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(20)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        AppIcon(good ? AppIcons.check : AppIcons.close, size: 13, color: c),
        const SizedBox(width: 4),
        Text(label, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c)),
      ]),
    );
  }
}

class _PermissionCard extends ConsumerStatefulWidget {
  const _PermissionCard({required this.item, required this.chat});
  final ChatItem item;
  final ChatController chat;
  @override
  ConsumerState<_PermissionCard> createState() => _PermissionCardState();
}

class _PermissionCardState extends ConsumerState<_PermissionCard> {
  String? _busy;
  bool _explaining = false;
  final _reason = TextEditingController();

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  bool get _isPlan => widget.item.data['kind'] == 'plan';

  Future<void> _decide(String d, {String? message, String? mode}) async {
    HapticFeedback.mediumImpact();
    try {
      await widget.chat.respond(widget.item, d, message: message, mode: mode, outcome: outcomeLabel(d, mode: mode, plan: _isPlan, feedback: d == 'deny' && message != null && !message.startsWith('The user rejected')));
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  Future<void> _tap(String key, String d, {String? message}) async {
    if (_busy != null) return;
    setState(() => _busy = key);
    await _decide(d, message: message);
    if (mounted) setState(() => _busy = null);
  }

  /// "Approve" continues in the user's usual mode (never plan mode itself).
  String _defaultMode() {
    final m = ref.read(settingsProvider)['permissionMode'] as String?;
    return m == null || m == 'plan' ? 'acceptEdits' : m;
  }

  void _openPlan(String plan) => PlanReviewScreen.open(
        context,
        plan: plan,
        chat: widget.chat,
        item: widget.item,
        defaultMode: _defaultMode(),
        onDecide: widget.item.resolution == null ? _decide : null,
      );

  @override
  Widget build(BuildContext context) {
    final it = widget.item;
    final d = it.data;
    final input = (d['input'] is Map) ? Map<String, dynamic>.from(d['input'] as Map) : <String, dynamic>{};
    final isPlan = _isPlan;
    final resolved = it.resolution != null;
    final denied = it.resolution == 'deny';
    final patch = _editTools.contains(it.text) ? FilePatch.tryParse(d['patch']) : null;
    final plan = '${input['plan'] ?? ''}';
    final outcome = d['outcome'] as String? ?? (denied ? (isPlan ? 'Not approved' : 'Denied') : (isPlan ? 'Approved' : 'Allowed'));
    return _PromptCard(
      active: !resolved,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          AppIcon(isPlan ? AppIcons.map : AppIcons.shield, size: 18, color: resolved ? RiftColors.textDim : RiftColors.secondary),
          const SizedBox(width: 8),
          Expanded(
            child: Text(isPlan ? (resolved ? 'Plan' : 'Plan ready for review') : 'Allow ${it.text.startsWith('mcp__') ? '${toolLabel(it.text)} ${_mcpSummary(it.text, const {})}' : it.text}?',
                style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
          ),
          if (resolved) _StatusChip(label: outcome, good: !denied),
          if (isPlan)
            IconButton(
              tooltip: 'Open full screen',
              visualDensity: VisualDensity.compact,
              icon: const AppIcon(AppIcons.maximize, size: 18, color: RiftColors.textDim),
              onPressed: () => _openPlan(plan),
            ),
        ]),
        const SizedBox(height: 10),
        if (isPlan)
          if (resolved)
            // Decided: a short preview; the whole plan is one tap away.
            GestureDetector(
              onTap: () => _openPlan(plan),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                ShaderMask(
                  shaderCallback: (r) => const LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Colors.white, Colors.transparent], stops: [0.55, 1]).createShader(r),
                  blendMode: BlendMode.dstIn,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 110),
                    child: ClipRect(child: SingleChildScrollView(physics: const NeverScrollableScrollPhysics(), child: RichMarkdown(text: plan, chat: widget.chat, ownSelection: false))),
                  ),
                ),
                const Text('View plan', style: TextStyle(color: RiftColors.accentText, fontWeight: FontWeight.w500)),
              ]),
            )
          else
            ConstrainedBox(constraints: const BoxConstraints(maxHeight: 420), child: SingleChildScrollView(child: RichMarkdown(text: plan, chat: widget.chat, ownSelection: false)))
        else if (patch != null) ...[
          Row(children: [
            Expanded(child: _FileName(path: patch.path, onTap: () => showFilePreview(context, widget.chat, patch.path))),
            DiffCounts(patch),
          ]),
          const SizedBox(height: 6),
          InlineDiff(patch: patch, maxLines: 12, onMore: () => showDiffPreview(context, widget.chat, patch)),
          if (d['decisionReason'] != null) Padding(padding: const EdgeInsets.only(top: 6), child: Text('${d['decisionReason']}', style: const TextStyle(fontSize: 12.5, color: RiftColors.textDim))),
        ] else ...[
          Container(
            width: double.infinity,
            decoration: BoxDecoration(color: RiftColors.panel, borderRadius: BorderRadius.circular(8)),
            child: _Mono(toolSummary(it.text, input).isEmpty ? const JsonEncoder.withIndent('  ').convert(input) : toolSummary(it.text, input), chat: widget.chat),
          ),
          if (d['decisionReason'] != null) Padding(padding: const EdgeInsets.only(top: 6), child: Text('${d['decisionReason']}', style: const TextStyle(fontSize: 12.5, color: RiftColors.textDim))),
        ],
        if (!resolved) ...[
          const SizedBox(height: 12),
          if (isPlan)
            PlanActions(defaultMode: _defaultMode(), onDecide: _decide)
          else if (_explaining) ...[
            TextField(
              controller: _reason,
              autofocus: true,
              minLines: 1,
              maxLines: 4,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(hintText: 'Tell Claude what to do instead (optional)'),
            ),
            const SizedBox(height: 8),
            Row(children: [
              Expanded(child: ActionButton(label: 'Cancel', kind: ActionKind.text, onTap: _busy != null ? null : () => setState(() => _explaining = false))),
              const SizedBox(width: 8),
              Expanded(
                flex: 2,
                child: ActionButton(
                  label: 'Deny',
                  kind: ActionKind.dangerFilled,
                  busy: _busy == 'deny',
                  onTap: () => _tap('deny', 'deny', message: _reason.text.trim().isEmpty ? null : _reason.text.trim()),
                ),
              ),
            ]),
          ] else ...[
            ActionButton(label: 'Yes', icon: AppIcons.check, kind: ActionKind.primary, busy: _busy == 'allow', onTap: () => _tap('allow', 'allow')),
            if (d['canAlways'] == true) ...[
              const SizedBox(height: 8),
              ActionButton(label: "Yes, and don't ask again", kind: ActionKind.tonal, busy: _busy == 'always', onTap: () => _tap('always', 'always')),
            ],
            const SizedBox(height: 8),
            Row(children: [
              Expanded(child: ActionButton(label: 'No', icon: AppIcons.close, kind: ActionKind.danger, busy: _busy == 'deny', onTap: () => _tap('deny', 'deny'))),
              const SizedBox(width: 8),
              Expanded(child: ActionButton(label: 'No, explain…', kind: ActionKind.outlined, onTap: _busy != null ? null : () => setState(() => _explaining = true))),
            ]),
          ],
        ],
      ]),
    );
  }
}

/// "(Recommended)" at the end of an option label becomes a pill.
final _recommended = RegExp(r'\s*\(recommended\)\s*$', caseSensitive: false);

class _QuestionCard extends StatefulWidget {
  const _QuestionCard({required this.item, required this.onAnswer, required this.onSkip});
  final ChatItem item;
  final Future<void> Function(Map<String, String>) onAnswer;
  final Future<void> Function() onSkip;
  @override
  State<_QuestionCard> createState() => _QuestionCardState();
}

class _QuestionCardState extends State<_QuestionCard> {
  /// Selected option labels per question index.
  final _selected = <int, Set<String>>{};
  final _other = <int, TextEditingController>{};
  /// Questions whose "type your own answer" field is open.
  final _otherOpen = <int>{};
  int _tab = 0;
  bool _sending = false;
  bool _skipping = false;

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
  bool get _allAnswered => List.generate(_qs.length, _answered).every((a) => a);

  Future<void> _submit() async {
    final qs = _qs;
    if (_sending || !_allAnswered) return;
    setState(() => _sending = true);
    HapticFeedback.mediumImpact();
    try {
      await widget.onAnswer({for (var i = 0; i < qs.length; i++) '${qs[i]['question']}': _answerOf(i)});
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _skip() async {
    if (_skipping || _sending) return;
    setState(() => _skipping = true);
    try {
      await widget.onSkip();
    } finally {
      if (mounted) setState(() => _skipping = false);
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
      _otherOpen.remove(i);
    });
    // One tap answers a single-choice question: go on (or send, when it was the only one).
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
      final skipped = widget.item.resolution == 'deny';
      return _PromptCard(
        active: false,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (skipped) const Padding(padding: EdgeInsets.only(bottom: 8), child: _StatusChip(label: 'Skipped', good: false)),
          for (final q in qs) ...[
            _QHeader('${q['header'] ?? ''}'),
            Text('${q['question']}', style: const TextStyle(fontWeight: FontWeight.w600)),
            if (!skipped) ...[
              const SizedBox(height: 2),
              Text('→ ${given[q['question']] ?? ''}', style: const TextStyle(color: RiftColors.added)),
            ],
            const SizedBox(height: 10),
          ],
        ]),
      );
    }
    final single = qs.length == 1;
    final onSubmitTab = !single && _tab >= qs.length;
    return _PromptCard(
      active: true,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          const AppIcon(AppIcons.help, size: 18, color: RiftColors.secondary),
          const SizedBox(width: 8),
          Expanded(child: Text(single ? 'Claude has a question' : 'Claude has ${qs.length} questions', style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15))),
          TextButton(
            onPressed: _skipping || _sending ? null : _skip,
            style: TextButton.styleFrom(foregroundColor: RiftColors.textDim, visualDensity: VisualDensity.compact),
            child: Text(_skipping ? 'Skipping…' : 'Skip'),
          ),
        ]),
        const SizedBox(height: 8),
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
    return [
      const Text('Review your answers', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
      const SizedBox(height: 8),
      for (var i = 0; i < qs.length; i++)
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Material(
            color: RiftColors.panel,
            borderRadius: BorderRadius.circular(10),
            child: InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: () => setState(() => _tab = i),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(border: Border.all(color: RiftColors.border), borderRadius: BorderRadius.circular(10)),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  _QHeader('${qs[i]['header'] ?? ''}'),
                  Text('${qs[i]['question']}', style: const TextStyle(fontWeight: FontWeight.w500)),
                  const SizedBox(height: 2),
                  Text(_answered(i) ? '→ ${_answerOf(i)}' : 'Not answered yet — tap to answer', style: TextStyle(color: _answered(i) ? RiftColors.added : RiftColors.warning)),
                ]),
              ),
            ),
          ),
        ),
      const SizedBox(height: 6),
      Row(children: [
        Expanded(child: ActionButton(label: 'Back', kind: ActionKind.outlined, onTap: () => setState(() => _tab = qs.length - 1))),
        const SizedBox(width: 8),
        Expanded(flex: 2, child: ActionButton(label: 'Submit answers', icon: AppIcons.send, kind: ActionKind.primary, busy: _sending, onTap: _allAnswered ? _submit : null)),
      ]),
    ];
  }

  List<Widget> _question(int i, Map q, bool single) {
    final multi = q['multiSelect'] == true;
    final sel = _selected[i] ?? const <String>{};
    final options = ((q['options'] as List?) ?? []).cast<Map>();
    final last = single || i == _qs.length - 1;
    final otherOpen = _otherOpen.contains(i) || _otherFor(i).text.isNotEmpty;
    return [
      if (single && '${q['header'] ?? ''}'.isNotEmpty) _QHeader('${q['header']}'),
      Text('${q['question']}', style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
      if (multi) const Padding(padding: EdgeInsets.only(top: 2), child: Text('Pick any that apply', style: TextStyle(fontSize: 12, color: RiftColors.textDim))),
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
      if (otherOpen)
        TextField(
          controller: _otherFor(i),
          autofocus: _otherFor(i).text.isEmpty,
          textInputAction: TextInputAction.next,
          textCapitalization: TextCapitalization.sentences,
          onChanged: (v) {
            if (v.trim().isNotEmpty) setState(() => _selected[i]?.clear());
          },
          onSubmitted: (v) {
            if (v.trim().isNotEmpty) _next();
          },
          decoration: const InputDecoration(hintText: 'Type your own answer'),
        )
      else
        Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () => setState(() => _otherOpen.add(i)),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
              decoration: BoxDecoration(borderRadius: BorderRadius.circular(10), border: Border.all(color: RiftColors.border)),
              child: const Row(children: [
                AppIcon(AppIcons.edit, size: 16, color: RiftColors.textDim),
                SizedBox(width: 10),
                Text('Type your own answer', style: TextStyle(color: RiftColors.textDim)),
              ]),
            ),
          ),
        ),
      // Single-choice picks move on by themselves; the button is for multi-select and typed answers.
      if (multi || otherOpen || (!single && _answered(i))) ...[
        const SizedBox(height: 12),
        Row(children: [
          if (!single && i > 0) ...[
            Expanded(child: ActionButton(label: 'Back', kind: ActionKind.outlined, onTap: () => setState(() => _tab = i - 1))),
            const SizedBox(width: 8),
          ],
          Expanded(
            flex: 2,
            child: ActionButton(
              label: single ? 'Submit' : (last ? 'Review' : 'Next'),
              icon: single ? AppIcons.send : AppIcons.arrowRight,
              kind: ActionKind.primary,
              busy: _sending,
              onTap: _answered(i) ? _next : null,
            ),
          ),
        ]),
      ] else if (!single && i > 0) ...[
        const SizedBox(height: 12),
        Align(alignment: Alignment.centerLeft, child: TextButton.icon(onPressed: () => setState(() => _tab = i - 1), icon: const AppIcon(AppIcons.arrowLeft, size: 16), label: const Text('Back'))),
      ],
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
  Widget build(BuildContext context) {
    final recommended = _recommended.hasMatch(label);
    final shown = label.replaceFirst(_recommended, '');
    return Material(
      color: selected ? RiftColors.accent.withValues(alpha: 0.18) : RiftColors.panel,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () {
          HapticFeedback.selectionClick();
          onTap();
        },
        child: Container(
          width: double.infinity,
          constraints: const BoxConstraints(minHeight: 48),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
          decoration: BoxDecoration(
            border: Border.all(color: selected ? RiftColors.accent : (recommended ? RiftColors.accent.withValues(alpha: 0.45) : RiftColors.border)),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(
              width: 26,
              child: multi
                  ? AppIcon(selected ? AppIcons.checkboxChecked : AppIcons.checkbox, size: 18, color: selected ? RiftColors.accentText : RiftColors.textDim)
                  : AppIcon(selected ? AppIcons.radioButtonChecked : AppIcons.radioButton, size: 18, color: selected ? RiftColors.accentText : RiftColors.textDim),
            ),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 6, runSpacing: 4, children: [
                  Text(shown, style: const TextStyle(fontWeight: FontWeight.w500, fontSize: 14.5)),
                  if (recommended)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                      decoration: BoxDecoration(color: RiftColors.accentSoft, borderRadius: BorderRadius.circular(20)),
                      child: const Text('Recommended', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: RiftColors.accentText)),
                    ),
                ]),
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
}

class _TurnResult extends StatelessWidget {
  const _TurnResult({required this.data});
  final Map<String, dynamic> data;
  @override
  Widget build(BuildContext context) {
    // Ended by the user: said plainly, not as an error.
    final stopped = data['stopped'] == true;
    final err = data['isError'] == true && !stopped;
    final secs = ((data['durationMs'] as num?) ?? 0) / 1000;
    return Row(children: [
      const Expanded(child: Divider()),
      // Long reasons wrap instead of running off the screen.
      ConstrainedBox(
        constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.7),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          child: Text(
            stopped ? 'Stopped' : err ? 'Stopped: ${data['error'] ?? data['subtype']}' : 'Done in ${secs.toStringAsFixed(0)}s',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 11.5, color: err ? RiftColors.error : RiftColors.textDim),
          ),
        ),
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
            const AppIcon(AppIcons.gitDiff, size: 18, color: RiftColors.accentText),
            const SizedBox(width: 10),
            Expanded(child: Text('${files.length} file${files.length == 1 ? '' : 's'} changed', style: const TextStyle(fontWeight: FontWeight.w500))),
            Text('+$added ', style: const TextStyle(color: RiftColors.added, fontFamily: monoFont, fontSize: 12)),
            Text('−$removed', style: const TextStyle(color: RiftColors.removed, fontFamily: monoFont, fontSize: 12)),
            const SizedBox(width: 4),
            const AppIcon(AppIcons.chevronRight, color: RiftColors.textDim),
          ]),
        ),
      ),
    );
  }
}


/// Leading icon of a tool row (replaces the status dot); its colour shows running, error or done.
class _ToolLead extends StatefulWidget {
  const _ToolLead({required this.icon, required this.color, required this.child, this.pulse = false});
  final AppIconData? icon; // null when the row already shows a file icon
  final Color color;
  final Widget child;
  final bool pulse;
  @override
  State<_ToolLead> createState() => _ToolLeadState();
}

class _ToolLeadState extends State<_ToolLead> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100));

  @override
  void initState() {
    super.initState();
    if (widget.pulse) _c.repeat(reverse: true);
  }

  @override
  void didUpdateWidget(_ToolLead old) {
    super.didUpdateWidget(old);
    if (widget.pulse && !_c.isAnimating) _c.repeat(reverse: true);
    if (!widget.pulse) {
      _c.stop();
      _c.value = 0;
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final icon = widget.icon;
    if (icon == null) return widget.child;
    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SizedBox(
        width: 24,
        child: Padding(
          padding: const EdgeInsets.only(top: 4),
          child: FadeTransition(opacity: Tween<double>(begin: 1, end: 0.3).animate(_c), child: AppIcon(icon, size: 17, color: widget.color)),
        ),
      ),
      Expanded(child: widget.child),
    ]);
  }
}

AppIconData _toolIcon(String tool) => switch (tool) {
      'Read' => AppIcons.eye,
      'Grep' || 'Glob' || 'WebSearch' => AppIcons.search,
      'Edit' || 'Write' || 'MultiEdit' || 'NotebookEdit' => AppIcons.edit,
      'Bash' => AppIcons.terminal,
      'WebFetch' => AppIcons.globe,
      _ => AppIcons.settings,
    };

/// "Scroll to bottom" pill, shown when the conversation is scrolled up.
class _JumpPill extends StatelessWidget {
  const _JumpPill({required this.onTap});
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Material(
        color: Color.alphaBlend(RiftColors.accent.withValues(alpha: 0.3), RiftColors.sidebar),
        shape: StadiumBorder(side: BorderSide(color: RiftColors.accent.withValues(alpha: 0.8))),
        elevation: 3,
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: onTap,
          child: const Padding(
            padding: EdgeInsets.fromLTRB(14, 6, 8, 6),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Text('Scroll to bottom', style: TextStyle(fontSize: 13, color: RiftColors.text)),
              SizedBox(width: 2),
              AppIcon(AppIcons.chevronDown, size: 18, color: RiftColors.text),
            ]),
          ),
        ),
      );
}

/// File type badges: a short label on a coloured tile. The same table is used by the VS Code and JetBrains web chat.
const _badges = <String, (String, Color, Color)>{
  'dart': ('D', Color(0xFF0175C2), Colors.white), 'ts': ('TS', Color(0xFF3178C6), Colors.white), 'tsx': ('TS', Color(0xFF3178C6), Colors.white),
  'mts': ('TS', Color(0xFF3178C6), Colors.white), 'cts': ('TS', Color(0xFF3178C6), Colors.white),
  'js': ('JS', Color(0xFFF7DF1E), Color(0xFF1B1B1B)), 'jsx': ('JS', Color(0xFFF7DF1E), Color(0xFF1B1B1B)),
  'mjs': ('JS', Color(0xFFF7DF1E), Color(0xFF1B1B1B)), 'cjs': ('JS', Color(0xFFF7DF1E), Color(0xFF1B1B1B)),
  'json': ('{}', Color(0xFFCBB43A), Color(0xFF1B1B1B)), 'jsonc': ('{}', Color(0xFFCBB43A), Color(0xFF1B1B1B)),
  'yaml': ('Y', Color(0xFFCB171E), Colors.white), 'yml': ('Y', Color(0xFFCB171E), Colors.white), 'toml': ('T', Color(0xFF9C4221), Colors.white),
  'md': ('M', Color(0xFF519ABA), Colors.white), 'mdx': ('M', Color(0xFF519ABA), Colors.white),
  'kt': ('K', Color(0xFF7F52FF), Colors.white), 'kts': ('K', Color(0xFF7F52FF), Colors.white), 'java': ('J', Color(0xFFE76F00), Colors.white),
  'gradle': ('G', Color(0xFF3E8E7E), Colors.white), 'swift': ('S', Color(0xFFF05138), Colors.white), 'py': ('Py', Color(0xFF3776AB), Colors.white),
  'rb': ('Rb', Color(0xFFCC342D), Colors.white), 'go': ('Go', Color(0xFF00ADD8), Colors.white), 'rs': ('Rs', Color(0xFFCE422B), Colors.white),
  'html': ('<>', Color(0xFFE34F26), Colors.white), 'xml': ('<>', Color(0xFFE37933), Colors.white), 'plist': ('<>', Color(0xFFE37933), Colors.white),
  'css': ('#', Color(0xFF1572B6), Colors.white), 'scss': ('S', Color(0xFFCD6799), Colors.white),
  'sh': ('>_', Color(0xFF4EAA25), Colors.white), 'zsh': ('>_', Color(0xFF4EAA25), Colors.white), 'bash': ('>_', Color(0xFF4EAA25), Colors.white),
  'sql': ('Q', Color(0xFFD8A05A), Color(0xFF1B1B1B)), 'lock': ('L', Color(0xFF7A7A7A), Colors.white), 'txt': ('T', Color(0xFF7A7A7A), Colors.white),
  'png': ('▣', Color(0xFF26A69A), Colors.white), 'jpg': ('▣', Color(0xFF26A69A), Colors.white), 'jpeg': ('▣', Color(0xFF26A69A), Colors.white),
  'gif': ('▣', Color(0xFF26A69A), Colors.white), 'webp': ('▣', Color(0xFF26A69A), Colors.white), 'svg': ('▣', Color(0xFF26A69A), Colors.white),
};

/// A file's icon: the computer's VS Code icon theme when the agent has it, else its type badge.
Widget fileBadge(String name, {double size = 16}) => FileIconView(name, size: size, fallback: _typeBadge(name, size: size));

Iterable<String> get badgeTypes => _badges.keys;

/// Label, background and text colour of a file's type badge, or null for unknown types.
(String, Color, Color)? fileBadgeOf(String name) {
  final n = name.toLowerCase();
  final ext = n.contains('.') ? n.substring(n.lastIndexOf('.') + 1) : '';
  return _badges[ext] ?? (n == 'pubspec.lock' ? _badges['yaml'] : null);
}

/// A file's type badge (a plain document icon for unknown types).
Widget _typeBadge(String name, {double size = 16}) {
  final b = fileBadgeOf(name);
  if (b == null) return AppIcon(AppIcons.file, size: size, color: RiftColors.textDim);
  final (label, bg, fg) = b;
  return Container(
    constraints: BoxConstraints(minWidth: size, minHeight: size),
    height: size,
    padding: const EdgeInsets.symmetric(horizontal: 3),
    alignment: Alignment.center,
    decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(4)),
    child: Text(label, style: TextStyle(fontSize: size * 0.56, height: 1, fontWeight: FontWeight.w800, color: fg, letterSpacing: -0.2)),
  );
}
