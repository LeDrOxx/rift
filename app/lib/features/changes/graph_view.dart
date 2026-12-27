import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/errors.dart';
import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/rpc_client.dart';
import '../../core/skeleton.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import 'changes_tab.dart';
import '../../core/app_icons.dart';

const _rowHeight = 60.0;
const _laneGap = 14.0;
const _maxLanes = 10;
const _laneColors = [Color(0xFFA9ACE6), Color(0xFF7FC89A), Color(0xFFE2C08D), Color(0xFFE5776B), Color(0xFF7FB8E5), Color(0xFFE2D5EB), Color(0xFFD99BC8), Color(0xFF8FD3CF)];
Color _laneColor(int lane) => _laneColors[lane % _laneColors.length];

String ago(int ms) {
  final d = DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(ms));
  if (d.inMinutes < 1) return 'just now';
  if (d.inHours < 1) return '${d.inMinutes}m ago';
  if (d.inDays < 1) return '${d.inHours}h ago';
  if (d.inDays < 60) return '${d.inDays}d ago';
  return '${d.inDays ~/ 30}mo ago';
}

String _errText(Object e) => friendlyError(e);

/// Pushes the current branch. When the remote has commits we no longer have (after a reset or a
/// renamed commit), offers a force push with lease.
Future<void> pushBranch(BuildContext context, RiftClient c, String project) async {
  try {
    await c.call('changes.push', {'project': project}, const Duration(minutes: 3));
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Pushed')));
  } on RpcException catch (e) {
    if (!context.mounted) return;
    if (e.code != 'PUSH_REJECTED') return showError(context, e);
    final force = await confirm(
      context,
      'Push was rejected',
      'The remote has commits this branch doesn\'t (the history was changed here, or someone else pushed). Force push replaces the remote branch with yours; it stops if someone pushed since your last fetch.',
      ok: 'Force push',
      destructive: true,
    );
    if (!force || !context.mounted) return;
    try {
      await c.call('changes.push', {'project': project, 'force': true}, const Duration(minutes: 3));
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Force-pushed')));
    } catch (e) {
      if (context.mounted) showError(context, e);
    }
  } catch (e) {
    if (context.mounted) showError(context, e);
  }
}

/// The commit graph of every branch, tag and remote branch, with git operations on each commit.
class GraphView extends ConsumerStatefulWidget {
  const GraphView({super.key, required this.project, required this.uncommitted, required this.onShowUncommitted, required this.onChanged});
  final String project;

  /// Files changed but not committed (a row at the top opens that list).
  final int uncommitted;
  final VoidCallback onShowUncommitted;

  /// The working tree may have changed (checkout, reset, stash…): reload the uncommitted list.
  final VoidCallback onChanged;
  @override
  ConsumerState<GraphView> createState() => _GraphViewState();
}

class _GraphViewState extends ConsumerState<GraphView> {
  List<Commit> _commits = [];
  RepoState _repo = const RepoState();
  bool _hasMore = false;
  bool _isRepo = true;
  bool _loading = true;
  bool _busy = false;
  int _limit = 200;
  String? _error;
  StreamSubscription? _sub;

  /// Number of the latest load: the reply of an older one is dropped.
  int _rev = 0;

  RiftClient get _c => ref.read(clientProvider)!;
  String get _p => widget.project;

  @override
  void initState() {
    super.initState();
    _load();
    // A commit, checkout, fetch… made anywhere. Our own operations reload when they end.
    _sub = _c.events.where((e) => e.type == 'changes.updated' && e.project == _p && e.map['refs'] == true).listen((_) {
      if (!_busy) _load();
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final rev = ++_rev;
    setState(() => _loading = true);
    try {
      final results = await Future.wait([
        _c.call('changes.log', {'project': _p, 'limit': _limit}),
        _c.call('git.state', {'project': _p}).catchError((_) => null),
      ]);
      final r = results[0] as Map;
      if (!mounted || rev != _rev) return;
      setState(() {
        _isRepo = r['isRepo'] != false;
        _hasMore = r['hasMore'] == true;
        _commits = [for (final c in (r['commits'] as List? ?? const [])) Commit.fromJson(Map<String, dynamic>.from(c as Map))];
        if (results[1] is Map) _repo = RepoState.fromJson(Map<String, dynamic>.from(results[1] as Map));
        _error = null;
      });
    } catch (e) {
      if (mounted) setState(() => _error = _errText(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _toast(String text, {SnackBarAction? action}) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(text),
          action: action,
          duration: Duration(seconds: action == null ? 3 : 8),
        ),
      );
    }
  }

  /// Runs one git RPC, reports a stop on conflicts, then reloads the graph and the uncommitted list.
  Future<dynamic> _run(String method, Map<String, dynamic> params, {String? done, Duration timeout = const Duration(minutes: 2)}) async {
    if (_busy) return null;
    setState(() => _busy = true);
    dynamic r;
    try {
      r = await _c.call(method, {'project': _p, ...params}, timeout);
      if (r is Map && r['ok'] == false && r['conflicts'] is List) {
        final n = (r['conflicts'] as List).length;
        _toast(n > 0 ? 'Stopped on $n conflict${n == 1 ? '' : 's'}: resolve them, then Continue' : 'Stopped: ${r['message']}');
      } else if (done != null) {
        _toast(done);
      }
    } catch (e) {
      setState(() => _busy = false);
      rethrow;
    }
    if (mounted) setState(() => _busy = false);
    widget.onChanged();
    await _load();
    return r;
  }

  /// [_run] that shows errors instead of throwing.
  Future<dynamic> _try(String method, Map<String, dynamic> params, {String? done, Duration timeout = const Duration(minutes: 2)}) async {
    try {
      return await _run(method, params, done: done, timeout: timeout);
    } catch (e) {
      if (mounted) showError(context, e);
      return null;
    }
  }

  /// Commits reachable from HEAD among those loaded (for "is this on my branch").
  Set<String> _onHead() {
    final head = _repo.head ?? _commits.where((c) => c.refs.any((r) => r.current)).firstOrNull?.sha;
    if (head == null) return {};
    final bySha = {for (final c in _commits) c.sha: c};
    final seen = <String>{};
    final todo = [head];
    while (todo.isNotEmpty) {
      final s = todo.removeLast();
      if (!seen.add(s)) continue;
      todo.addAll(bySha[s]?.parents ?? const []);
    }
    return seen;
  }

  // ---- actions ----------------------------------------------------------------------------------

  Future<void> _actions(Commit c) async {
    final cur = _repo.branch;
    final isHead = c.sha == _repo.head;
    final onHead = _onHead().contains(c.sha);
    final locals = c.refs.where((r) => r.kind == 'branch' && r.name != 'HEAD').toList();
    final remotes = c.refs.where((r) => r.kind == 'remote').toList();
    final tags = c.refs.where((r) => r.kind == 'tag').toList();
    final name = locals.firstOrNull?.name ?? remotes.firstOrNull?.name ?? tags.firstOrNull?.name;
    final label = name ?? c.shortSha;
    final curLabel = cur ?? 'HEAD';

    final items = <_Action>[
      _Action(AppIcons.gitDiff, 'View changes', () async => _open(c)),
      for (final b in locals.where((b) => b.name != cur)) _Action(AppIcons.gitBranch, 'Check out ${b.name}', () => _try('git.checkout', {'ref': b.name, 'kind': 'branch'}, done: 'On ${b.name}')),
      for (final r in remotes) _Action(AppIcons.cloudDownload, 'Check out ${r.name}', () => _try('git.checkout', {'ref': r.name, 'kind': 'remote'}, done: 'Checked out ${r.name}')),
      if (locals.isEmpty && !isHead) _Action(AppIcons.gitCheckout, 'Check out this commit (detached)', () => _try('git.checkout', {'ref': c.sha, 'kind': 'commit'}, done: 'Detached at ${c.shortSha}')),
      _Action(AppIcons.plus, 'New branch here…', () => _newBranch(c)),
      _Action(AppIcons.tag, 'New tag here…', () => _newTag(c)),
      if (onHead) _Action(AppIcons.edit, 'Edit commit message…', () => _reword(c)),
      if (!isHead) _Action(AppIcons.gitMerge, 'Merge $label into $curLabel', () => _merge(name ?? c.sha, label, curLabel)),
      if (!onHead && cur != null) _Action(AppIcons.gitRebase, 'Rebase $cur onto $label', () => _rebase(c, label, cur)),
      if (!onHead) _Action(AppIcons.copy, 'Cherry-pick into $curLabel', () => _try('git.cherryPick', {'sha': c.sha}, done: 'Cherry-picked ${c.shortSha}')),
      if (onHead) _Action(AppIcons.undo, 'Revert (new commit that undoes it)', () => _revert(c)),
      if (!isHead) _Action(AppIcons.rollback, 'Reset $curLabel to here…', () => _reset(c, curLabel), destructive: true),
      for (final b in locals) ...[
        _Action(AppIcons.fileRename, 'Rename branch ${b.name}…', () => _renameBranch(b.name)),
        if (b.name != cur) _Action(AppIcons.trash, 'Delete branch ${b.name}', () => _deleteBranch(b.name), destructive: true),
      ],
      for (final t in tags) _Action(AppIcons.trash, 'Delete tag ${t.name}', () => _deleteTag(t.name), destructive: true),
      _Action(AppIcons.hash, 'Copy commit hash', () async {
        await Clipboard.setData(ClipboardData(text: c.sha));
        _toast('Copied ${c.shortSha}');
      }),
    ];

    final picked = await showModalBottomSheet<_Action>(
      context: context,
      backgroundColor: RiftColors.sidebar,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.75),
          child: ListView(
            shrinkWrap: true,
            children: [
              ListTile(
                title: Text(
                  c.subject.isEmpty ? '(no message)' : c.subject,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: Text('${c.shortSha} · ${c.author} · ${ago(c.ts)}', style: const TextStyle(fontSize: 12, color: RiftColors.textDim)),
              ),
              const Divider(height: 1),
              for (final a in items)
                ListTile(
                  dense: true,
                  leading: AppIcon(a.icon, size: 20, color: a.destructive ? RiftColors.error : RiftColors.textDim),
                  title: Text(a.label, style: TextStyle(color: a.destructive ? RiftColors.error : null)),
                  onTap: () => Navigator.pop(ctx, a),
                ),
            ],
          ),
        ),
      ),
    );
    if (picked != null && mounted) await picked.run();
  }

  void _open(Commit c) => Navigator.of(context).push(
    MaterialPageRoute(
      builder: (_) => CommitScreen(project: _p, commit: c, onActions: () => _actions(c)),
    ),
  );

  Future<void> _newBranch(Commit c) async {
    final r = await _ask(title: 'New branch at ${c.shortSha}', hint: 'Branch name', check: 'Check it out');
    if (r == null) return;
    await _try('git.branchCreate', {'name': r.text, 'at': c.sha, 'checkout': r.flag}, done: r.flag ? 'On ${r.text}' : 'Created ${r.text}');
  }

  Future<void> _newTag(Commit c) async {
    final r = await _ask(title: 'New tag at ${c.shortSha}', hint: 'Tag name, e.g. v1.2.0');
    if (r == null) return;
    await _try('git.tagCreate', {'name': r.text, 'at': c.sha}, done: 'Tagged ${r.text}');
  }

  Future<void> _reword(Commit c) async {
    String message = c.subject;
    try {
      message = ((await _c.call('changes.show', {'project': _p, 'sha': c.sha}) as Map)['message'] as String?) ?? c.subject;
    } catch (_) {}
    final r = await _ask(title: 'Edit commit message', initial: message, maxLines: 6);
    if (r == null || r.text == message.trim()) return;
    try {
      await _run('git.reword', {'sha': c.sha, 'message': r.text}, done: 'Message changed');
    } on RpcException catch (e) {
      if (!mounted) return;
      if (e.code != 'PUSHED') return showError(context, e);
      final ok = await confirm(context, 'Already pushed', '${e.message} Change it anyway? This commit and the ones after it get new hashes.', ok: 'Change it', destructive: true);
      if (ok) await _try('git.reword', {'sha': c.sha, 'message': r.text, 'force': true}, done: 'Message changed. Push will need a force push.');
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  Future<void> _merge(String ref, String label, String into) async {
    if (!await confirm(context, 'Merge?', 'Merge $label into $into. If both changed the same lines, it stops so you can resolve the conflicts.', ok: 'Merge')) return;
    await _try('git.merge', {'ref': ref}, done: 'Merged $label');
  }

  Future<void> _rebase(Commit c, String label, String cur) async {
    if (!await confirm(context, 'Rebase $cur?', 'Replays the commits of $cur on top of $label. They get new hashes; if $cur was pushed, the next push needs a force push.', ok: 'Rebase')) return;
    await _try('git.rebase', {'onto': c.sha}, done: 'Rebased $cur onto $label');
  }

  Future<void> _revert(Commit c) async {
    if (!await confirm(context, 'Revert ${c.shortSha}?', 'Adds a new commit that undoes "${c.subject}". History is kept.', ok: 'Revert')) return;
    await _try('git.revert', {'sha': c.sha}, done: 'Reverted ${c.shortSha}');
  }

  Future<void> _reset(Commit c, String cur) async {
    final mode = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text('Reset $cur to ${c.shortSha}'),
        children: [
          for (final (m, title, body) in const [
            ('soft', 'Soft', 'Keep the changes of the removed commits, staged'),
            ('mixed', 'Mixed', 'Keep the changes of the removed commits, unstaged'),
            ('hard', 'Hard', 'Drop them. Uncommitted changes are saved as a stash first'),
          ])
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, m),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(fontWeight: FontWeight.w600, color: m == 'hard' ? RiftColors.error : null),
                  ),
                  Text(body, style: const TextStyle(fontSize: 12, color: RiftColors.textDim)),
                ],
              ),
            ),
        ],
      ),
    );
    if (mode == null) return;
    final r = await _try('git.reset', {'sha': c.sha, 'mode': mode});
    if (r is! Map) return;
    final prev = r['previous'] as String;
    _toast(
      r['stashed'] == true ? 'Reset. Uncommitted changes saved as a stash' : 'Reset to ${c.shortSha}',
      action: SnackBarAction(
        label: 'Undo',
        onPressed: () => _try('git.reset', {'sha': prev, 'mode': mode == 'hard' ? 'hard' : mode}, done: 'Back to ${prev.substring(0, 7)}'),
      ),
    );
  }

  Future<void> _renameBranch(String from) async {
    final r = await _ask(title: 'Rename branch', initial: from, hint: 'New name');
    if (r == null || r.text == from) return;
    await _try('git.branchRename', {'from': from, 'to': r.text}, done: 'Renamed to ${r.text}');
  }

  Future<void> _deleteBranch(String name) async {
    if (!await confirm(context, 'Delete $name?', 'Deletes the local branch. Its commits stay if another branch has them.', ok: 'Delete', destructive: true)) return;
    try {
      await _run('git.branchDelete', {'name': name}, done: 'Deleted $name');
    } on RpcException catch (e) {
      if (!mounted) return;
      if (e.code != 'NOT_MERGED') return showError(context, e);
      if (await confirm(context, 'Not merged', '${e.message} Delete it anyway? Those commits are only reachable through the reflog after this.', ok: 'Delete anyway', destructive: true)) {
        await _try('git.branchDelete', {'name': name, 'force': true}, done: 'Deleted $name');
      }
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  Future<void> _deleteTag(String name) async {
    if (!await confirm(context, 'Delete tag $name?', 'Deletes the local tag only.', ok: 'Delete', destructive: true)) return;
    await _try('git.tagDelete', {'name': name}, done: 'Deleted tag $name');
  }

  Future<void> _stash() async {
    final r = await _ask(title: 'Stash uncommitted changes', hint: 'Description (optional)', allowEmpty: true);
    if (r == null) return;
    await _try('git.stash', {'message': r.text}, done: 'Stashed');
  }

  Future<void> _stashAction(({int index, String message, int ts}) s, String action) async {
    switch (action) {
      case 'apply':
        await _try('git.stashApply', {'index': s.index}, done: 'Applied');
      case 'pop':
        await _try('git.stashApply', {'index': s.index, 'pop': true}, done: 'Applied and removed');
      case 'drop':
        if (await confirm(context, 'Drop stash?', s.message, ok: 'Drop', destructive: true)) await _try('git.stashDrop', {'index': s.index}, done: 'Dropped');
    }
  }

  /// Text input dialog, optionally with a checkbox.
  Future<({String text, bool flag})?> _ask({required String title, String initial = '', String? hint, int maxLines = 1, String? check, bool allowEmpty = false}) async {
    final ctl = TextEditingController(text: initial);
    var flag = true;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          title: Text(title),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: ctl,
                autofocus: true,
                autocorrect: maxLines > 1,
                maxLines: maxLines,
                minLines: 1,
                decoration: InputDecoration(hintText: hint),
                onSubmitted: maxLines == 1 ? (_) => Navigator.pop(ctx, true) : null,
              ),
              if (check != null) CheckboxListTile(contentPadding: EdgeInsets.zero, value: flag, title: Text(check), onChanged: (v) => set(() => flag = v ?? false)),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('OK')),
          ],
        ),
      ),
    );
    final text = ctl.text.trim();
    if (ok != true || (text.isEmpty && !allowEmpty)) return null;
    return (text: text, flag: flag);
  }

  // ---- build ------------------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    ref.listen(connStateProvider, (_, next) {
      if (next == ConnState.connected) _load();
    });
    if (!_isRepo) {
      return const Center(
        child: Text('This folder is not a git repository.', style: TextStyle(color: RiftColors.textDim)),
      );
    }
    final lanes = _commits.fold<int>(0, (a, c) => math.max(a, c.graph.maxLane + 1)).clamp(1, _maxLanes);
    final graphWidth = lanes * _laneGap + 12;
    final header = <Widget>[
      _BranchBar(
        repo: _repo,
        busy: _busy,
        onFetch: () => _try('git.fetch', {}, done: 'Fetched', timeout: const Duration(minutes: 3)),
        onPull: () => _try('git.pull', {}, done: 'Pulled', timeout: const Duration(minutes: 3)),
        onPush: () async {
          await pushBranch(context, _c, _p);
          await _load();
        },
      ),
      if (_busy) const LinearProgressIndicator(minHeight: 2),
      if (_repo.op != null)
        _OpBanner(
          project: _p,
          repo: _repo,
          onContinue: () => _try('git.continue', {}, done: 'Done'),
          onAbort: () async {
            if (await confirm(context, 'Abort the ${_repo.op}?', 'Goes back to how things were before it started.', ok: 'Abort', destructive: true)) await _try('git.abort', {}, done: 'Aborted');
          },
        ),
      if (_repo.stashes.isNotEmpty)
        ExpansionTile(
          dense: true,
          leading: const AppIcon(AppIcons.archive, size: 20),
          title: Text('Stashes (${_repo.stashes.length})', style: const TextStyle(fontSize: 14)),
          children: [
            for (final s in _repo.stashes)
              ListTile(
                dense: true,
                title: Text(s.message, maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Text(ago(s.ts), style: const TextStyle(fontSize: 11, color: RiftColors.textDim)),
                trailing: PopupMenuButton<String>(
                  onSelected: (a) => _stashAction(s, a),
                  itemBuilder: (_) => const [PopupMenuItem(value: 'pop', child: Text('Apply and remove')), PopupMenuItem(value: 'apply', child: Text('Apply, keep stash')), PopupMenuItem(value: 'drop', child: Text('Drop'))],
                ),
              ),
          ],
        ),
      if (widget.uncommitted > 0)
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
          child: Material(
            color: RiftColors.modified.withValues(alpha: 0.08),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: RiftColors.modified.withValues(alpha: 0.3)),
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: widget.onShowUncommitted,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
                child: Row(
                  children: [
                    const AppIcon(AppIcons.noteEdit, size: 20, color: RiftColors.modified),
                    const SizedBox(width: 10),
                    Expanded(child: Text('${widget.uncommitted} uncommitted file${widget.uncommitted == 1 ? '' : 's'}', style: const TextStyle(fontSize: 13))),
                    TextButton(onPressed: _busy ? null : _stash, child: const Text('Stash')),
                  ],
                ),
              ),
            ),
          ),
        ),
      const Divider(height: 1),
    ];
    return RefreshIndicator(
      onRefresh: _load,
      child: _commits.isEmpty
          ? ListView(
              children: [
                ...header,
                if (_loading)
                  const SkeletonList(rows: 14, rowHeight: _rowHeight, leading: 10, leadingRadius: 5, gap: 14, subtitle: true)
                else
                  Padding(
                    padding: const EdgeInsets.all(40),
                    child: Center(
                      child: Text(
                        _error ?? 'No commits yet',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: _error == null ? RiftColors.textDim : RiftColors.error),
                      ),
                    ),
                  ),
              ],
            )
          : ListView.builder(
              itemCount: header.length + _commits.length + (_hasMore ? 1 : 0),
              itemBuilder: (context, i) {
                if (i < header.length) return header[i];
                final n = i - header.length;
                if (n >= _commits.length) {
                  return Padding(
                    padding: const EdgeInsets.all(12),
                    child: Center(
                      child: TextButton(
                        onPressed: _loading
                            ? null
                            : () {
                                _limit += 200;
                                _load();
                              },
                        child: Text(_loading ? 'Loading…' : 'Load older commits'),
                      ),
                    ),
                  );
                }
                final c = _commits[n];
                return _CommitRow(commit: c, graphWidth: graphWidth, onTap: () => _open(c), onLongPress: _busy ? null : () => _actions(c));
              },
            ),
    );
  }
}

class _Action {
  _Action(this.icon, this.label, this.run, {this.destructive = false});
  final AppIconData icon;
  final String label;
  final Future<void> Function() run;
  final bool destructive;
}

/// Current branch, its upstream with ahead/behind counts, and fetch / pull / push.
class _BranchBar extends StatelessWidget {
  const _BranchBar({required this.repo, required this.busy, required this.onFetch, required this.onPull, required this.onPush});
  final RepoState repo;
  final bool busy;
  final VoidCallback onFetch;
  final VoidCallback onPull;
  final VoidCallback onPush;

  @override
  Widget build(BuildContext context) {
    final where = repo.branch ?? (repo.head == null ? 'No commits' : 'Detached at ${repo.head!.substring(0, 7)}');
    final sync = repo.upstream == null ? (repo.branch == null ? '' : 'No upstream') : '${repo.upstream}${repo.ahead > 0 ? '  ↑${repo.ahead}' : ''}${repo.behind > 0 ? '  ↓${repo.behind}' : ''}';
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
      child: Row(
        children: [
          const AppIcon(AppIcons.gitBranch, size: 18, color: RiftColors.accentText),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  where,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                if (sync.isNotEmpty)
                  Text(
                    sync,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 11, color: RiftColors.textDim),
                  ),
              ],
            ),
          ),
          IconButton(visualDensity: VisualDensity.compact, tooltip: 'Fetch', icon: const AppIcon(AppIcons.sync), onPressed: busy ? null : onFetch),
          IconButton(visualDensity: VisualDensity.compact, tooltip: 'Pull', icon: const AppIcon(AppIcons.cloudDownload), onPressed: busy || repo.upstream == null ? null : onPull),
          IconButton(visualDensity: VisualDensity.compact, tooltip: 'Push', icon: const AppIcon(AppIcons.cloudUpload), onPressed: busy || repo.branch == null ? null : onPush),
        ],
      ),
    );
  }
}

/// A merge/rebase/cherry-pick/revert that stopped: its conflicted files, Continue and Abort.
class _OpBanner extends StatelessWidget {
  const _OpBanner({required this.project, required this.repo, required this.onContinue, required this.onAbort});
  final String project;
  final RepoState repo;
  final VoidCallback onContinue;
  final VoidCallback onAbort;

  @override
  Widget build(BuildContext context) {
    final n = repo.conflicts.length;
    final op = repo.op!;
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 6, 12, 6),
      padding: const EdgeInsets.fromLTRB(12, 10, 8, 6),
      decoration: BoxDecoration(
        color: RiftColors.warning.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: RiftColors.warning.withValues(alpha: 0.5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${op[0].toUpperCase()}${op.substring(1)} in progress',
            style: const TextStyle(fontWeight: FontWeight.w600, color: RiftColors.warning),
          ),
          const SizedBox(height: 2),
          Text(n > 0 ? '$n conflicted file${n == 1 ? '' : 's'}. Fix them (or ask Claude to), then Continue.' : 'No conflicts left. Continue to finish.', style: const TextStyle(fontSize: 12, color: RiftColors.textDim)),
          for (final f in repo.conflicts)
            InkWell(
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => FileScreen(project: project, path: f),
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: [
                    const AppIcon(AppIcons.alert, size: 16, color: RiftColors.warning),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        f,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 13, fontFamily: monoFont),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(onPressed: onAbort, child: const Text('Abort')),
              const SizedBox(width: 4),
              FilledButton(onPressed: onContinue, child: const Text('Continue')),
            ],
          ),
        ],
      ),
    );
  }
}

class _CommitRow extends StatelessWidget {
  const _CommitRow({required this.commit, required this.graphWidth, required this.onTap, this.onLongPress});
  final Commit commit;
  final double graphWidth;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final c = commit;
    final isHead = c.refs.any((r) => r.current);
    return InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      child: SizedBox(
        height: _rowHeight,
        child: Row(
          children: [
            const SizedBox(width: 4),
            CustomPaint(
              size: Size(graphWidth, _rowHeight),
              painter: _GraphPainter(c.graph, head: isHead, merge: c.isMerge),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(right: 12),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(c.subject.isEmpty ? '(no message)' : c.subject, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14)),
                    const SizedBox(height: 3),
                    Row(
                      children: [
                        for (final r in c.refs.take(3)) Padding(padding: const EdgeInsets.only(right: 4), child: _RefChip(r)),
                        Expanded(
                          child: Text(
                            '${c.shortSha} · ${c.author} · ${ago(c.ts)}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 11, color: RiftColors.textDim),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RefChip extends StatelessWidget {
  const _RefChip(this.r);
  final CommitRef r;
  @override
  Widget build(BuildContext context) {
    final color = r.kind == 'tag'
        ? RiftColors.modified
        : r.kind == 'remote'
        ? RiftColors.textDim
        : (r.current ? RiftColors.accentText : RiftColors.added);
    return Container(
      constraints: const BoxConstraints(maxWidth: 110),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        border: Border.all(color: color.withValues(alpha: 0.6)),
        borderRadius: BorderRadius.circular(8),
        color: r.current ? color.withValues(alpha: 0.15) : null,
      ),
      child: Text(
        r.kind == 'tag' ? '⌗ ${r.name}' : r.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: 10, color: color, fontWeight: r.current ? FontWeight.w600 : null),
      ),
    );
  }
}

/// Draws one row of the graph. Lines join up across rows because every row is [_rowHeight] tall.
class _GraphPainter extends CustomPainter {
  _GraphPainter(this.row, {required this.head, required this.merge});
  final GraphRow row;
  final bool head;
  final bool merge;

  double _x(int lane) => 8 + math.min(lane, _maxLanes - 1) * _laneGap;

  @override
  void paint(Canvas canvas, Size size) {
    final h = size.height;
    final mid = h / 2;
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    final xc = _x(row.col);

    for (final i in row.pass) {
      canvas.drawLine(Offset(_x(i), 0), Offset(_x(i), h), line..color = _laneColor(i));
    }
    for (final i in row.ins) {
      final path = Path()..moveTo(_x(i), 0);
      if (i == row.col) {
        path.lineTo(xc, mid);
      } else {
        path.cubicTo(_x(i), mid * 0.8, xc, mid * 0.2, xc, mid);
      }
      canvas.drawPath(path, line..color = _laneColor(i));
    }
    for (final j in row.outs) {
      final path = Path()..moveTo(xc, mid);
      if (j == row.col) {
        path.lineTo(xc, h);
      } else {
        path.cubicTo(xc, mid + (h - mid) * 0.8, _x(j), mid + (h - mid) * 0.2, _x(j), h);
      }
      canvas.drawPath(path, line..color = _laneColor(j));
    }

    final color = _laneColor(row.col);
    if (head) {
      canvas.drawCircle(
        Offset(xc, mid),
        8,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = RiftColors.text,
      );
    }
    if (merge) {
      canvas.drawCircle(Offset(xc, mid), 5, Paint()..color = RiftColors.bg);
      canvas.drawCircle(
        Offset(xc, mid),
        5,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = color,
      );
    } else {
      canvas.drawCircle(Offset(xc, mid), 5, Paint()..color = color);
    }
  }

  @override
  bool shouldRepaint(_GraphPainter old) => old.row != row || old.head != head || old.merge != merge;
}

/// One commit: its message, refs and the files it changed (against its first parent).
class CommitScreen extends ConsumerStatefulWidget {
  const CommitScreen({super.key, required this.project, required this.commit, this.onActions});
  final String project;
  final Commit commit;

  /// Opens the commit's actions (checkout, branch, revert…) back on the graph.
  final VoidCallback? onActions;
  @override
  ConsumerState<CommitScreen> createState() => _CommitScreenState();
}

class _CommitScreenState extends ConsumerState<CommitScreen> {
  List<ChangedFile>? _files;
  String? _message;
  String? _from;
  String? _to;
  String? _error;

  @override
  void initState() {
    super.initState();
    ref
        .read(clientProvider)!
        .call('changes.show', {'project': widget.project, 'sha': widget.commit.sha})
        .then(
          (r) {
            final m = r as Map;
            if (!mounted) return;
            setState(() {
              _from = m['from'] as String;
              _to = m['to'] as String;
              _message = m['message'] as String?;
              _files = [for (final f in (m['files'] as List)) ChangedFile.fromJson(Map<String, dynamic>.from(f as Map))];
            });
          },
          onError: (Object e) {
            if (mounted) setState(() => _error = _errText(e));
          },
        );
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.commit;
    final files = _files;
    final added = files?.fold<int>(0, (a, f) => a + (f.added ?? 0)) ?? 0;
    final removed = files?.fold<int>(0, (a, f) => a + (f.removed ?? 0)) ?? 0;
    return Scaffold(
      appBar: AppBar(
        title: Text(c.shortSha, style: const TextStyle(fontFamily: monoFont, fontSize: 15)),
        actions: [
          if (widget.onActions != null)
            IconButton(
              tooltip: 'Actions',
              icon: const AppIcon(AppIcons.moreVertical),
              onPressed: () {
                Navigator.pop(context);
                widget.onActions!();
              },
            ),
        ],
      ),
      body: ListView(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SelectableText(_message ?? (c.subject.isEmpty ? '(no message)' : c.subject), style: const TextStyle(fontSize: 15, height: 1.4)),
                const SizedBox(height: 6),
                Text('${c.author} · ${ago(c.ts)}${c.isMerge ? ' · merge' : ''}', style: const TextStyle(fontSize: 12, color: RiftColors.textDim)),
                if (c.refs.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Wrap(spacing: 4, runSpacing: 4, children: [for (final r in c.refs) _RefChip(r)]),
                ],
                if (c.isMerge)
                  const Padding(
                    padding: EdgeInsets.only(top: 6),
                    child: Text('Showing changes against the first parent.', style: TextStyle(fontSize: 11, color: RiftColors.textDim)),
                  ),
              ],
            ),
          ),
          const Divider(height: 1),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.all(24),
              child: Text(_error!, style: const TextStyle(color: RiftColors.error)),
            )
          else if (files == null)
            const SkeletonList(rows: 6, rowHeight: 50, leading: 22, gap: 12, subtitle: true)
          else ...[
            if (files.isEmpty)
              const Padding(
                padding: EdgeInsets.all(24),
                child: Center(
                  child: Text('No file changes', style: TextStyle(color: RiftColors.textDim)),
                ),
              )
            else
              ChangesSummary(files: files.length, added: added, removed: removed),
            for (final f in files)
              FileChangeRow(
                file: f,
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => DiffScreen(project: widget.project, file: f, from: _from, to: _to, committed: true),
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }
}
