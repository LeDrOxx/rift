import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/rpc_client.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import 'code_view.dart';
import '../../core/host.dart';

/// Turn selected from the chat ("N files changed in this prompt").
class TurnRange {
  const TurnRange(this.before, this.after);
  final String before;
  final String after;
}

class ChangesTab extends ConsumerStatefulWidget {
  const ChangesTab({super.key, required this.project, required this.turn, required this.onClearTurn});
  final String project;
  final TurnRange? turn;
  final VoidCallback onClearTurn;
  @override
  ConsumerState<ChangesTab> createState() => _ChangesTabState();
}

class _ChangesTabState extends ConsumerState<ChangesTab> with AutomaticKeepAliveClientMixin {
  List<ChangedFile> _files = [];
  bool _isRepo = true;
  bool _loading = false;
  StreamSubscription? _sub;

  @override
  bool get wantKeepAlive => true;

  RiftClient get _c => ref.read(clientProvider)!;

  @override
  void initState() {
    super.initState();
    _load();
    _sub = _c.events.where((e) => e.type == 'changes.updated' && e.project == widget.project).listen((e) {
      if (widget.turn == null) {
        setState(() => _files = ((e.map['files'] as List?) ?? []).map((f) => ChangedFile.fromJson(Map<String, dynamic>.from(f as Map))).toList());
      }
    });
  }

  @override
  void didUpdateWidget(ChangesTab old) {
    super.didUpdateWidget(old);
    if (old.turn?.after != widget.turn?.after) _load();
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      if (widget.turn != null) {
        final r = await _c.call('changes.between', {'project': widget.project, 'from': widget.turn!.before, 'to': widget.turn!.after}) as List;
        _files = r.map((f) => ChangedFile.fromJson(Map<String, dynamic>.from(f as Map))).toList();
      } else {
        final r = await _c.call('changes.get', {'project': widget.project}) as Map;
        _isRepo = r['isRepo'] == true;
        _files = ((r['files'] as List?) ?? []).map((f) => ChangedFile.fromJson(Map<String, dynamic>.from(f as Map))).toList();
      }
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _discard(ChangedFile f) async {
    if (!await confirm(context, 'Discard changes?', 'Revert ${f.path} to the last commit${f.status == '?' ? ' (deletes this new file)' : ''}. You can undo right after.', ok: 'Discard', destructive: true)) return;
    try {
      final r = await _c.call('changes.discard', {'project': widget.project, 'file': f.path}) as Map;
      final undo = r['undo'] as String;
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Discarded ${f.path.split('/').last}'),
        duration: const Duration(seconds: 8),
        action: SnackBarAction(label: 'Undo', onPressed: () => _c.call('changes.undoDiscard', {'project': widget.project, 'tree': undo, 'file': f.path}).then((_) => _load())),
      ));
      await _load();
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  Future<void> _commit() async {
    final msg = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Commit ${_files.length} file${_files.length == 1 ? '' : 's'}'),
        content: TextField(controller: msg, autofocus: true, maxLines: 4, minLines: 2, decoration: const InputDecoration(hintText: 'Commit message')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Commit')),
        ],
      ),
    );
    if (ok != true || msg.text.trim().isEmpty) return;
    try {
      final r = await _c.call('changes.commit', {'project': widget.project, 'message': msg.text.trim()}) as Map;
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Committed ${r['commit']}')));
      await _load();
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  Future<void> _push() async {
    if (!await confirm(context, 'Push?', 'Push the current branch to its remote.', ok: 'Push')) return;
    try {
      await _c.call('changes.push', {'project': widget.project}, const Duration(minutes: 3));
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Pushed')));
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final turn = widget.turn;
    final added = _files.fold<int>(0, (a, f) => a + (f.added ?? 0));
    final removed = _files.fold<int>(0, (a, f) => a + (f.removed ?? 0));
    return Column(children: [
      Material(
        color: RiftColors.sidebar,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 6, 4, 6),
          child: Row(children: [
            SegmentedButton<bool>(
              style: SegmentedButton.styleFrom(visualDensity: VisualDensity.compact),
              segments: [
                const ButtonSegment(value: false, label: Text('Uncommitted')),
                ButtonSegment(value: true, label: const Text('Last prompt'), enabled: turn != null),
              ],
              selected: {turn != null},
              onSelectionChanged: (s) => s.first ? null : widget.onClearTurn(),
            ),
            const Spacer(),
            IconButton(tooltip: 'Browse files', icon: const Icon(Icons.account_tree_outlined), onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => FileBrowser(project: widget.project)))),
            if (turn == null && _isRepo) ...[
              IconButton(tooltip: 'Commit', icon: const Icon(Icons.check), onPressed: _files.isEmpty ? null : _commit),
              IconButton(tooltip: 'Push', icon: const Icon(Icons.cloud_upload_outlined), onPressed: _push),
            ],
          ]),
        ),
      ),
      if (!_isRepo)
        Expanded(
          child: Center(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Text('This folder is not a git repository.', style: TextStyle(color: RiftColors.textDim)),
              const SizedBox(height: 12),
              FilledButton(onPressed: () => _c.call('changes.init', {'project': widget.project}).then((_) => _load()), child: const Text('Initialize git')),
            ]),
          ),
        )
      else
        Expanded(
          child: RefreshIndicator(
            onRefresh: _load,
            child: _files.isEmpty
                ? ListView(children: [
                    Padding(
                      padding: const EdgeInsets.all(40),
                      child: Center(child: _loading ? const CircularProgressIndicator() : const Text('No changes', style: TextStyle(color: RiftColors.textDim))),
                    ),
                  ])
                : ListView(children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
                      child: Text('${_files.length} files  ·  +$added  −$removed', style: const TextStyle(fontSize: 12, color: RiftColors.textDim)),
                    ),
                    for (final f in _files)
                      ListTile(
                        dense: true,
                        title: Text(f.path.split('/').last, style: const TextStyle(fontSize: 14)),
                        subtitle: Text(f.path.contains('/') ? f.path.substring(0, f.path.lastIndexOf('/')) : '', style: const TextStyle(fontSize: 11, color: RiftColors.textDim)),
                        leading: SizedBox(width: 20, child: Text(f.label, style: TextStyle(fontWeight: FontWeight.bold, color: statusColor(f.status), fontFamily: monoFont))),
                        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                          if (f.added != null) Text('+${f.added} ', style: const TextStyle(color: RiftColors.added, fontSize: 12, fontFamily: monoFont)),
                          if (f.removed != null && f.removed! > 0) Text('−${f.removed}', style: const TextStyle(color: RiftColors.removed, fontSize: 12, fontFamily: monoFont)),
                          if (turn == null)
                            IconButton(icon: const Icon(Icons.undo, size: 18), tooltip: 'Discard', onPressed: () => _discard(f)),
                        ]),
                        onTap: () => Navigator.of(context).push(MaterialPageRoute(
                          builder: (_) => DiffScreen(project: widget.project, file: f, from: turn?.before, to: turn?.after),
                        )),
                      ),
                  ]),
          ),
        ),
    ]);
  }
}

class DiffScreen extends ConsumerStatefulWidget {
  const DiffScreen({super.key, required this.project, required this.file, this.from, this.to});
  final String project;
  final ChangedFile file;
  final String? from;
  final String? to;
  @override
  ConsumerState<DiffScreen> createState() => _DiffScreenState();
}

class _DiffScreenState extends ConsumerState<DiffScreen> {
  List<DiffLine>? _lines;
  String? _content;
  bool _full = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadDiff();
  }

  Future<void> _loadDiff() async {
    try {
      final r = await ref.read(clientProvider)!.call('changes.diff', {'project': widget.project, 'file': widget.file.path, 'from': ?widget.from, 'to': ?widget.to}) as Map;
      setState(() => _lines = parseUnifiedDiff(r['diff'] as String? ?? ''));
    } catch (e) {
      setState(() => _error = e.toString());
    }
  }

  Future<void> _loadFull() async {
    if (_content != null) return;
    try {
      final r = await ref.read(clientProvider)!.call('fs.read', {'project': widget.project, 'path': widget.file.path}) as Map;
      setState(() => _content = r['binary'] == true ? '(binary file)' : r['content'] as String);
    } catch (e) {
      setState(() => _error = e.toString());
    }
  }

  @override
  Widget build(BuildContext context) {
    final name = widget.file.path.split('/').last;
    return Scaffold(
      appBar: AppBar(
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(name, style: const TextStyle(fontSize: 16)),
          Text(widget.file.path, style: const TextStyle(fontSize: 11, color: RiftColors.textDim)),
        ]),
        actions: [
          if (widget.file.status != 'D')
            TextButton(
              onPressed: () {
                setState(() => _full = !_full);
                if (_full) _loadFull();
              },
              child: Text(_full ? 'Diff' : 'Full file'),
            ),
        ],
      ),
      body: _error != null
          ? Center(child: Text(_error!, style: const TextStyle(color: RiftColors.error)))
          : _full
              ? (_content == null ? const Center(child: CircularProgressIndicator()) : CodeView(content: _content!, path: widget.file.path))
              : (_lines == null
                  ? const Center(child: CircularProgressIndicator())
                  : _lines!.isEmpty
                      ? const Center(child: Text('No textual changes', style: TextStyle(color: RiftColors.textDim)))
                      : DiffView(lines: _lines!, path: widget.file.path)),
    );
  }
}

/// Read-only file tree of the project.
class FileBrowser extends ConsumerStatefulWidget {
  const FileBrowser({super.key, required this.project, this.path = ''});
  final String project;
  final String path;
  @override
  ConsumerState<FileBrowser> createState() => _FileBrowserState();
}

class _FileBrowserState extends ConsumerState<FileBrowser> {
  List<Map>? _entries;
  String? _error;

  @override
  void initState() {
    super.initState();
    ref.read(clientProvider)!.call('fs.list', {'project': widget.project, 'path': widget.path}).then(
          (r) => setState(() => _entries = (r as List).cast<Map>()),
          onError: (e) => setState(() => _error = e.toString()),
        );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.path.isEmpty ? baseName(widget.project) : widget.path, style: const TextStyle(fontSize: 15))),
      body: _error != null
          ? Center(child: Text(_error!, style: const TextStyle(color: RiftColors.error)))
          : _entries == null
              ? const Center(child: CircularProgressIndicator())
              : ListView(children: [
                  for (final e in _entries!)
                    ListTile(
                      dense: true,
                      leading: Icon(e['dir'] == true ? Icons.folder_outlined : Icons.insert_drive_file_outlined, size: 20, color: e['dir'] == true ? RiftColors.modified : RiftColors.textDim),
                      title: Text('${e['name']}'),
                      trailing: e['dir'] == true ? const Icon(Icons.chevron_right, color: RiftColors.textDim) : Text(_size(e['size']), style: const TextStyle(fontSize: 11, color: RiftColors.textDim)),
                      onTap: () => Navigator.of(context).push(MaterialPageRoute(
                        builder: (_) => e['dir'] == true ? FileBrowser(project: widget.project, path: '${e['path']}') : FileScreen(project: widget.project, path: '${e['path']}'),
                      )),
                    ),
                ]),
    );
  }

  String _size(dynamic s) {
    final n = (s as num?)?.toInt() ?? 0;
    return n > 1024 * 1024 ? '${(n / 1024 / 1024).toStringAsFixed(1)} MB' : n > 1024 ? '${(n / 1024).toStringAsFixed(0)} KB' : '$n B';
  }
}

class FileScreen extends ConsumerWidget {
  const FileScreen({super.key, required this.project, required this.path});
  final String project;
  final String path;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Scaffold(
      appBar: AppBar(title: Text(path.split('/').last, style: const TextStyle(fontSize: 15))),
      body: FutureBuilder(
        future: ref.read(clientProvider)!.call('fs.read', {'project': project, 'path': path}),
        builder: (context, snap) {
          if (snap.hasError) return Center(child: Text('${snap.error}', style: const TextStyle(color: RiftColors.error)));
          if (!snap.hasData) return const Center(child: CircularProgressIndicator());
          final r = snap.data as Map;
          if (r['binary'] == true) return const Center(child: Text('Binary file', style: TextStyle(color: RiftColors.textDim)));
          return CodeView(content: '${r['content']}${r['truncated'] == true ? '\n… (truncated at 1 MB)' : ''}', path: path);
        },
      ),
    );
  }
}
