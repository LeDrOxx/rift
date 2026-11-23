import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/errors.dart';
import '../../core/host.dart';
import '../../core/rpc_client.dart';
import '../../core/theme.dart';
import '../changes/code_view.dart';
import 'chat_controller.dart';
import 'edit_diff.dart';
import 'rich_markdown.dart';
import '../../core/app_icons.dart';

/// Bottom sheets over the chat, so previews never leave the chat tab.
Future<void> _sheet(BuildContext context, {required String title, String? subtitle, List<Widget> actions = const [], required Widget body}) => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: RiftColors.bg,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (context) => SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.9,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 4, 8),
            child: Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                  if (subtitle != null && subtitle.isNotEmpty)
                    Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11.5, color: RiftColors.textDim)),
                ]),
              ),
              ...actions,
              IconButton(tooltip: 'Close', icon: const AppIcon(AppIcons.close, size: 20), onPressed: () => Navigator.of(context).pop()),
            ]),
          ),
          const Divider(height: 1),
          Expanded(child: body),
        ]),
      ),
    );

Widget _copyPath(BuildContext context, String path) => IconButton(
      tooltip: 'Copy path',
      icon: const AppIcon(AppIcons.copy, size: 18),
      onPressed: () {
        Clipboard.setData(ClipboardData(text: path));
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(const SnackBar(content: Text('Path copied'), duration: Duration(seconds: 1)));
      },
    );

/// A project file, read from the Mac, optionally scrolled to [line].
Future<void> showFilePreview(BuildContext context, ChatController chat, String path, {int? line, Set<int> changed = const {}}) => _sheet(
      context,
      title: baseName(path),
      subtitle: line != null ? '$path:$line' : path,
      actions: [_copyPath(context, path)],
      body: _FilePreview(chat: chat, path: path, line: line, changed: changed),
    );

/// The whole change of one edit.
Future<void> showDiffPreview(BuildContext context, ChatController chat, FilePatch patch) => _sheet(
      context,
      title: baseName(patch.path),
      subtitle: patch.path,
      actions: [
        Padding(padding: const EdgeInsets.only(right: 4), child: DiffCounts(patch)),
        TextButton(
          onPressed: () {
            Navigator.of(context).pop();
            final changed = patch.addedLines;
            showFilePreview(context, chat, patch.path, line: changed.isEmpty ? null : changed.reduce((a, b) => a < b ? a : b), changed: changed);
          },
          child: const Text('View file'),
        ),
      ],
      body: SingleChildScrollView(padding: const EdgeInsets.all(12), child: InlineDiff(patch: patch)),
    );

/// A list of files (search results, files a subagent read); tap one to preview it.
Future<void> showFileList(BuildContext context, ChatController chat, String title, List<String> paths) => _sheet(
      context,
      title: title,
      subtitle: '${paths.length} file${paths.length == 1 ? '' : 's'}',
      body: _FileList(chat: chat, paths: paths),
    );

/// A file name from Claude's text: a path is opened as is; a bare name is looked up in this
/// session's tool calls, then searched in the project (a picker if several match).
Future<void> openFileRef(BuildContext context, ChatController chat, String ref) async {
  final m = RegExp(r'^(.*?)(?::(\d+)(?:[-:]\d+)?|#L(\d+)(?:-L?\d+)?)?$').firstMatch(ref.trim());
  var path = m?.group(1) ?? ref;
  final line = int.tryParse(m?.group(2) ?? m?.group(3) ?? '');
  if (path.startsWith('./')) path = path.substring(2);
  if (path.contains('/') || path.contains('\\')) return showFilePreview(context, chat, path, line: line);
  final known = chat.knownPath(path);
  if (known != null) return showFilePreview(context, chat, known, line: line);
  List<String> hits;
  try {
    final r = await chat.client.call('fs.search', {'project': chat.project, 'query': path, 'limit': 30}) as List;
    hits = [for (final e in r.cast<Map>()) if (e['dir'] != true && baseName('${e['path']}') == path) '${e['path']}'];
  } catch (e) {
    if (context.mounted) ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(friendlyError(e))));
    return;
  }
  if (!context.mounted) return;
  if (hits.isEmpty) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text('$path is not in this project')));
  } else if (hits.length == 1) {
    await showFilePreview(context, chat, hits.first, line: line);
  } else {
    await showFileList(context, chat, path, hits);
  }
}

class _FileList extends StatelessWidget {
  const _FileList({required this.chat, required this.paths});
  final ChatController chat;
  final List<String> paths;
  @override
  Widget build(BuildContext context) => ListView.builder(
        itemCount: paths.length,
        itemBuilder: (context, i) {
          final p = paths[i];
          final dir = p.contains('/') ? p.substring(0, p.lastIndexOf('/')) : '';
          return ListTile(
            dense: true,
            leading: const AppIcon(AppIcons.file, size: 18, color: RiftColors.textDim),
            title: Text(baseName(p), style: const TextStyle(fontSize: 14)),
            subtitle: dir.isEmpty ? null : Text(dir, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11.5, color: RiftColors.textDim)),
            onTap: () => showFilePreview(context, chat, p),
          );
        },
      );
}

class _Message extends StatelessWidget {
  const _Message(this.text, {this.error = false});
  final String text;
  final bool error;
  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(text, textAlign: TextAlign.center, style: TextStyle(color: error ? RiftColors.error : RiftColors.textDim)),
        ),
      );
}

/// A file's uncommitted changes as in the Changes tab (git diff), with a toggle to the full file.
/// Files without changes, and jumps to a line, open on the full file.
class _FilePreview extends StatefulWidget {
  const _FilePreview({required this.chat, required this.path, this.line, this.changed = const {}});
  final ChatController chat;
  final String path;
  final int? line;
  final Set<int> changed;
  @override
  State<_FilePreview> createState() => _FilePreviewState();
}

class _FilePreviewState extends State<_FilePreview> {
  List<DiffLine>? _diff;
  Future<Object?>? _file;
  bool _full = false;

  @override
  void initState() {
    super.initState();
    _full = widget.line != null && widget.changed.isEmpty;
    widget.chat.client.call('changes.diff', {'project': widget.chat.project, 'file': widget.path}).then((r) {
      if (mounted) setState(() => _diff = parseUnifiedDiff((r as Map)['diff'] as String? ?? ''));
    }, onError: (_) {
      if (mounted) setState(() => _diff = const []);
    });
  }

  Future<Object?> get _read => _file ??= widget.chat.client.call('fs.read', {'project': widget.chat.project, 'path': widget.path});

  Widget _fullFile() => FutureBuilder(
        future: _read,
        builder: (context, snap) {
          if (snap.hasError) {
            final e = snap.error!;
            // FORBIDDEN here means the path is outside the project (a temp image, another repo…).
            final outside = e is RpcException && e.code == 'FORBIDDEN';
            return _Message(outside ? "This file is outside the project, so it can't be previewed here." : friendlyError(e), error: !outside);
          }
          if (!snap.hasData) return const Center(child: CircularProgressIndicator(strokeWidth: 2));
          final r = snap.data as Map;
          if (r['binary'] == true) return const _Message('Binary file');
          final content = '${r['content']}${r['truncated'] == true ? '\n… (truncated at 1 MB)' : ''}';
          Widget code() => CodeView(content: content, path: widget.path, line: widget.line, changed: widget.changed);
          // Markdown opens rendered, unless the preview was asked to show a particular line.
          if (isMarkdownPath(widget.path) && widget.line == null) return MarkdownFileView(content: content, chat: widget.chat, source: code);
          return code();
        },
      );

  @override
  Widget build(BuildContext context) {
    final diff = _diff;
    if (diff == null) return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    if (diff.isEmpty) return _fullFile();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        child: SegmentedButton<bool>(
          showSelectedIcon: false,
          style: const ButtonStyle(visualDensity: VisualDensity.compact),
          segments: const [ButtonSegment(value: false, label: Text('Changes')), ButtonSegment(value: true, label: Text('Full file'))],
          selected: {_full},
          onSelectionChanged: (v) => setState(() => _full = v.first),
        ),
      ),
      const Divider(height: 1),
      Expanded(child: _full ? _fullFile() : DiffView(lines: diff, path: widget.path)),
    ]);
  }
}

