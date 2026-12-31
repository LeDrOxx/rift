import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/errors.dart';
import '../../core/file_icons.dart';
import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/rpc_client.dart';
import '../../core/skeleton.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import '../files/download.dart';
import '../files/file_viewer.dart';
import '../home/start_actions.dart' show newFolder;
import 'code_view.dart';
import 'graph_view.dart';
import '../../core/host.dart';
import '../../core/app_icons.dart';

/// Turn selected from the chat ("N files changed in this prompt").
class TurnRange {
  const TurnRange(this.before, this.after);
  final String before;
  final String after;
}

class ChangesTab extends ConsumerStatefulWidget {
  const ChangesTab({super.key, required this.project, required this.turn, required this.onClearTurn, this.onCount, this.onBranch});
  final String project;
  /// Number of uncommitted files in the working tree (for the tab badge), on load and on change.
  final ValueChanged<int>? onCount;

  /// Checked-out branch (or short commit id when detached), on load and on change.
  final ValueChanged<String?>? onBranch;
  final TurnRange? turn;
  final VoidCallback onClearTurn;
  @override
  ConsumerState<ChangesTab> createState() => _ChangesTabState();
}

class _ChangesTabState extends ConsumerState<ChangesTab> with AutomaticKeepAliveClientMixin {
  List<ChangedFile> _files = [];
  bool _isRepo = true;
  bool _loading = false;

  /// Showing the commit graph instead of the uncommitted files or the last prompt.
  bool _graph = false;
  StreamSubscription? _sub;

  /// Bumped by every load and live update, so a slow reply can't overwrite newer files.
  int _rev = 0;

  @override
  bool get wantKeepAlive => true;

  RiftClient get _c => ref.read(clientProvider)!;

  @override
  void initState() {
    super.initState();
    _load();
    _sub = _c.events.where((e) => e.type == 'changes.updated' && e.project == widget.project).listen((e) {
      final files = ((e.map['files'] as List?) ?? []).map((f) => ChangedFile.fromJson(Map<String, dynamic>.from(f as Map))).toList();
      if (!_isRepo) {
        _load(quiet: true); // git may just have been initialized on the computer
        return;
      }
      widget.onCount?.call(files.length);
      if (e.map.containsKey('branch')) widget.onBranch?.call(e.map['branch'] as String?);
      if (widget.turn == null) {
        _rev++;
        setState(() => _files = files);
      }
    });
  }

  @override
  void didUpdateWidget(ChangesTab old) {
    super.didUpdateWidget(old);
    if (old.turn?.after != widget.turn?.after) {
      // A prompt's changes were opened from the chat: show them.
      if (widget.turn != null) _graph = false;
      _load();
    }
  }

  @override
  void dispose() {
    _sub?.cancel();
    _message.dispose();
    super.dispose();
  }

  /// [quiet]: a background refresh, whose errors aren't worth interrupting for.
  Future<void> _load({bool quiet = false}) async {
    final rev = ++_rev;
    setState(() => _loading = true);
    try {
      if (widget.turn != null) {
        final r = await _c.call('changes.between', {'project': widget.project, 'from': widget.turn!.before, 'to': widget.turn!.after}) as List;
        if (!mounted || rev != _rev) return;
        _files = r.map((f) => ChangedFile.fromJson(Map<String, dynamic>.from(f as Map))).toList();
      } else {
        final r = await _c.call('changes.get', {'project': widget.project}) as Map;
        if (!mounted || rev != _rev) return;
        _isRepo = r['isRepo'] == true;
        _files = ((r['files'] as List?) ?? []).map((f) => ChangedFile.fromJson(Map<String, dynamic>.from(f as Map))).toList();
        widget.onCount?.call(_files.length);
        if (r.containsKey('branch')) widget.onBranch?.call(r['branch'] as String?);
      }
    } catch (e) {
      if (mounted && !quiet) showError(context, e);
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
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Discarded ${f.path.split('/').last}'),
          duration: const Duration(seconds: 8),
          action: SnackBarAction(label: 'Undo', onPressed: () => _c.call('changes.undoDiscard', {'project': widget.project, 'tree': undo, 'file': f.path}).then((_) => _load())),
        ),
      );
      await _load();
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  final _message = TextEditingController();
  bool _committing = false;

  Future<void> _commit() async {
    final msg = _message.text.trim();
    if (msg.isEmpty || _files.isEmpty || _committing) return;
    setState(() => _committing = true);
    try {
      final r = await _c.call('changes.commit', {'project': widget.project, 'message': msg}) as Map;
      _message.clear();
      FocusManager.instance.primaryFocus?.unfocus();
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Committed ${r['commit']}')));
      await _load();
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _committing = false);
    }
  }

  /// Commit message box under the uncommitted files.
  Widget _commitBar() {
    final canCommit = !_committing && _message.text.trim().isNotEmpty;
    return Material(
      color: RiftColors.sidebar,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: TextField(
                  controller: _message,
                  minLines: 1,
                  maxLines: 4,
                  textCapitalization: TextCapitalization.sentences,
                  style: const TextStyle(fontSize: 14),
                  decoration: InputDecoration(isDense: true, contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12), hintText: 'Commit message (${_files.length} file${_files.length == 1 ? '' : 's'})'),
                  onChanged: (_) => setState(() {}),
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                height: 44,
                child: FilledButton(
                  onPressed: canCommit ? _commit : null,
                  style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 16)),
                  child: _committing ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Text('Commit'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _push() async {
    if (!await confirm(context, 'Push?', 'Push the current branch to its remote.', ok: 'Push')) return;
    if (mounted) await pushBranch(context, _c, widget.project);
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    // Updates sent while the phone was away aren't replayed: catch up on every reconnection.
    ref.listen(connStateProvider, (_, next) {
      if (next == ConnState.connected) _load(quiet: true);
    });
    final turn = widget.turn;
    final added = _files.fold<int>(0, (a, f) => a + (f.added ?? 0));
    final removed = _files.fold<int>(0, (a, f) => a + (f.removed ?? 0));
    return Column(
      children: [
        Material(
          color: RiftColors.sidebar,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
            child: Row(
              children: [
                Expanded(
                  child: SegmentedButton<String>(
                    showSelectedIcon: false,
                    style: SegmentedButton.styleFrom(visualDensity: VisualDensity.compact, padding: const EdgeInsets.symmetric(horizontal: 4), textStyle: const TextStyle(fontSize: 13)),
                    segments: [
                      const ButtonSegment(value: 'work', label: Text('Uncommitted')),
                      ButtonSegment(value: 'prompt', label: const Text('Prompt'), enabled: turn != null),
                      const ButtonSegment(value: 'graph', label: Text('Graph')),
                    ],
                    selected: {_graph ? 'graph' : (turn != null ? 'prompt' : 'work')},
                    onSelectionChanged: (s) {
                      final v = s.first;
                      setState(() => _graph = v == 'graph');
                      if (v == 'work' && turn != null) widget.onClearTurn();
                    },
                  ),
                ),
                if (turn == null && !_graph && _isRepo) ...[
                  const SizedBox(width: 4),
                  IconButton(visualDensity: VisualDensity.compact, tooltip: 'Push', icon: const AppIcon(AppIcons.cloudUpload), onPressed: _push),
                ] else
                  const SizedBox(width: 8),
              ],
            ),
          ),
        ),
        if (_graph && _isRepo)
          Expanded(
            child: GraphView(
              project: widget.project,
              onChanged: _load,
              // Uncommitted files are only known while the working-tree list is loaded.
              uncommitted: turn == null ? _files.length : 0,
              onShowUncommitted: () => setState(() => _graph = false),
            ),
          )
        else if (!_isRepo)
          Expanded(
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('This folder is not a git repository.', style: TextStyle(color: RiftColors.textDim)),
                  const SizedBox(height: 12),
                  FilledButton(onPressed: () => _c.call('changes.init', {'project': widget.project}).then((_) => _load()), child: const Text('Initialize git')),
                ],
              ),
            ),
          )
        else
          Expanded(
            child: RefreshIndicator(
              onRefresh: _load,
              child: _files.isEmpty
                  ? ListView(
                      children: [
                        if (_loading)
                          const SkeletonList(rows: 10, rowHeight: 50, leading: 22, gap: 12, subtitle: true)
                        else
                          const Padding(
                            padding: EdgeInsets.all(40),
                            child: Center(child: Text('No changes', style: TextStyle(color: RiftColors.textDim))),
                          ),
                      ],
                    )
                  : ListView(
                      padding: const EdgeInsets.only(bottom: 8),
                      children: [
                        ChangesSummary(files: _files.length, added: added, removed: removed),
                        for (final f in _files)
                          FileChangeRow(
                            file: f,
                            onTap: () => Navigator.of(context).push(
                              MaterialPageRoute(
                                builder: (_) => DiffScreen(project: widget.project, file: f, from: turn?.before, to: turn?.after),
                              ),
                            ),
                            onDiscard: turn == null ? () => _discard(f) : null,
                          ),
                      ],
                    ),
            ),
          ),
        if (turn == null && !_graph && _isRepo && _files.isNotEmpty) _commitBar(),
      ],
    );
  }
}

/// "9 files · +694 −10" line above a list of changed files.
class ChangesSummary extends StatelessWidget {
  const ChangesSummary({super.key, required this.files, required this.added, required this.removed});
  final int files;
  final int added;
  final int removed;
  @override
  Widget build(BuildContext context) {
    const dim = TextStyle(fontSize: 12, color: RiftColors.textDim);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
      child: Row(
        children: [
          Text('$files file${files == 1 ? '' : 's'}', style: dim),
          const Spacer(),
          Text(
            '+$added',
            style: const TextStyle(fontSize: 12, color: RiftColors.added, fontFamily: monoFont),
          ),
          const SizedBox(width: 8),
          Text(
            '−$removed',
            style: const TextStyle(fontSize: 12, color: RiftColors.removed, fontFamily: monoFont),
          ),
        ],
      ),
    );
  }
}

/// One changed file: its icon, name over folder, +/− counts, status letter (as in VS Code) and an
/// optional discard button.
class FileChangeRow extends StatelessWidget {
  const FileChangeRow({super.key, required this.file, required this.onTap, this.onDiscard});
  final ChangedFile file;
  final VoidCallback onTap;
  final VoidCallback? onDiscard;

  static String _statusWord(String s) => switch (s) { 'A' => 'added', '?' => 'new, untracked', 'D' => 'deleted', 'R' => 'renamed', 'M' => 'modified', _ => s };

  @override
  Widget build(BuildContext context) {
    final f = file;
    final slash = f.path.lastIndexOf('/');
    final name = slash < 0 ? f.path : f.path.substring(slash + 1);
    final dir = slash < 0 ? null : f.path.substring(0, slash);
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, 8, onDiscard == null ? 16 : 4, 8),
        child: Row(
          children: [
            SizedBox(width: 22, child: Center(child: fileBadge(name, size: 20))),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 14, decoration: f.status == 'D' ? TextDecoration.lineThrough : null, decorationColor: RiftColors.textDim),
                  ),
                  if (dir != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        dir,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 11, color: RiftColors.textDim),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (f.added != null && f.added! > 0)
                  Text(
                    '+${f.added}',
                    style: const TextStyle(color: RiftColors.added, fontSize: 12, fontFamily: monoFont),
                  ),
                if (f.removed != null && f.removed! > 0)
                  Text(
                    '−${f.removed}',
                    style: const TextStyle(color: RiftColors.removed, fontSize: 12, fontFamily: monoFont),
                  ),
              ],
            ),
            const SizedBox(width: 10),
            SizedBox(
              width: 14,
              child: Text(
                f.label,
                semanticsLabel: _statusWord(f.status),
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: statusColor(f.status), fontFamily: monoFont),
              ),
            ),
            if (onDiscard != null)
              IconButton(
                visualDensity: VisualDensity.compact,
                icon: const AppIcon(AppIcons.undo, size: 18, color: RiftColors.textDim),
                tooltip: 'Discard',
                onPressed: onDiscard,
              ),
          ],
        ),
      ),
    );
  }
}

class DiffScreen extends ConsumerStatefulWidget {
  const DiffScreen({super.key, required this.project, required this.file, this.from, this.to, this.committed = false});
  final String project;
  final ChangedFile file;
  final String? from;
  final String? to;

  /// A past commit: "Full file" would show the working tree, which may differ, so it is hidden.
  final bool committed;
  @override
  ConsumerState<DiffScreen> createState() => _DiffScreenState();
}

class _DiffScreenState extends ConsumerState<DiffScreen> {
  List<DiffLine>? _lines;
  late final FileSource _src = FileSource.project(ref.read(clientProvider)!, widget.project, widget.file.path);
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
      setState(() => _error = friendlyError(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final name = widget.file.path.split('/').last;
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                fileBadge(name),
                const SizedBox(width: 8),
                Flexible(child: Text(name, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 16))),
              ],
            ),
            Text(widget.file.path, style: const TextStyle(fontSize: 11, color: RiftColors.textDim)),
          ],
        ),
        actions: [
          if (widget.file.status != 'D' && !widget.committed)
            TextButton(
              onPressed: () => setState(() => _full = !_full),
              child: Text(_full ? 'Diff' : 'Full file'),
            ),
        ],
      ),
      body: _error != null
          ? Center(
              child: Text(_error!, style: const TextStyle(color: RiftColors.error)),
            )
          : _full
          ? FileViewer(source: _src)
          : (_lines == null
                ? const SkeletonCode()
                // A binary change (an image, a PDF…): show the file itself rather than an empty diff.
                : _lines!.isEmpty && previewKindOf(widget.file.path) != PreviewKind.text && widget.file.status != 'D' && !widget.committed
                ? FileViewer(source: _src)
                : _lines!.isEmpty
                ? const Center(
                    child: Text('No textual changes', style: TextStyle(color: RiftColors.textDim)),
                  )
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
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await ref.read(clientProvider)!.call('fs.list', {'project': widget.project, 'path': widget.path});
      if (mounted) setState(() => _entries = (r as List).cast<Map>());
    } catch (e) {
      if (mounted) setState(() => _error = friendlyError(e));
    }
  }

  Future<void> _newFolder() async {
    try {
      final path = await newFolder(context, ref.read(clientProvider)!, widget.path, project: widget.project);
      if (path == null || !mounted) return;
      unawaited(_load());
      await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => FileBrowser(project: widget.project, path: path)));
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.path.isEmpty ? baseName(widget.project) : widget.path, style: const TextStyle(fontSize: 15)),
        actions: [IconButton(tooltip: 'New folder', icon: const AppIcon(AppIcons.plus), onPressed: _newFolder)],
      ),
      body: _error != null
          ? Center(
              child: Text(_error!, style: const TextStyle(color: RiftColors.error)),
            )
          : _entries == null
          ? const SkeletonList(rows: 14, leading: 20)
          : _entries!.isEmpty
          ? const Center(child: Text('Empty folder', style: TextStyle(color: RiftColors.textDim)))
          : ListView(
              children: [
                for (final e in _entries!)
                  ListTile(
                    dense: true,
                    leading: e['dir'] == true
                        ? FileIconView('${e['name']}', dir: true, size: 20, fallback: const AppIcon(AppIcons.folder, size: 20, color: RiftColors.modified))
                        : fileBadge('${e['name']}', size: 20),
                    title: Text('${e['name']}'),
                    trailing: e['dir'] == true ? const AppIcon(AppIcons.chevronRight, color: RiftColors.textDim) : Text(_size(e['size']), style: const TextStyle(fontSize: 11, color: RiftColors.textDim)),
                    onLongPress: e['dir'] == true ? null : () => downloadFile(context, FileSource.project(ref.read(clientProvider)!, widget.project, '${e['path']}')),
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => e['dir'] == true ? FileBrowser(project: widget.project, path: '${e['path']}') : FileScreen(project: widget.project, path: '${e['path']}'),
                      ),
                    ),
                  ),
              ],
            ),
    );
  }

  String _size(dynamic s) {
    final n = (s as num?)?.toInt() ?? 0;
    return n > 1024 * 1024
        ? '${(n / 1024 / 1024).toStringAsFixed(1)} MB'
        : n > 1024
        ? '${(n / 1024).toStringAsFixed(0)} KB'
        : '$n B';
  }
}

class FileScreen extends ConsumerStatefulWidget {
  const FileScreen({super.key, required this.project, required this.path});
  /// null = any file on the computer (`host.read`, absolute [path]) instead of a project file.
  final String? project;
  final String path;
  @override
  ConsumerState<FileScreen> createState() => _FileScreenState();
}

class _FileScreenState extends ConsumerState<FileScreen> {
  late final FileSource _src = widget.project == null
      ? FileSource.host(ref.read(clientProvider)!, widget.path)
      : FileSource.project(ref.read(clientProvider)!, widget.project!, widget.path);
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(_src.name, style: const TextStyle(fontSize: 15)),
      actions: [DownloadButton(source: _src)],
    ),
    body: FileViewer(source: _src),
  );
}
