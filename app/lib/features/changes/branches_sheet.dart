import 'package:material_ui/material_ui.dart';

import '../../core/app_icons.dart';
import '../../core/rpc_client.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import 'graph_view.dart' show ago;

typedef _Branch = ({String name, bool remote, bool current, int ts, String subject});

/// Lists the project's branches to switch to one or start a new one.
/// Returns the branch now checked out, null when nothing changed.
Future<String?> showBranches(BuildContext context, RiftClient c, String project) async {
  final String? current;
  final List<_Branch> branches;
  try {
    final r = await c.call('git.branches', {'project': project}) as Map;
    current = r['current'] as String?;
    branches = [
      for (final b in (r['branches'] as List).cast<Map>())
        (name: b['name'] as String, remote: b['kind'] == 'remote', current: b['current'] == true, ts: (b['ts'] as num).toInt(), subject: b['subject'] as String? ?? ''),
    ];
  } catch (e) {
    if (context.mounted) showError(context, e);
    return null;
  }
  if (!context.mounted) return null;
  final picked = await showRiftSheet<({_Branch? branch})>(context, builder: (_) => _BranchesSheet(branches));
  if (picked == null || !context.mounted) return null;
  final b = picked.branch;
  if (b == null) return _newBranch(context, c, project, current);
  if (b.current) return null;
  return switchBranch(context, c, project, b.name, remote: b.remote);
}

Future<String?> _newBranch(BuildContext context, RiftClient c, String project, String? current) async {
  final r = await askText(
    context,
    title: 'New branch',
    description: 'Starts from ${current ?? 'the current commit'}. Uncommitted changes come along.',
    hint: 'Branch name',
    ok: 'Create and switch',
  );
  if (r == null) return null;
  final name = r.text.replaceAll(RegExp(r'\s+'), '-'); // git allows no spaces
  try {
    await c.call('git.branchCreate', {'project': project, 'name': name, 'at': 'HEAD', 'checkout': true});
    if (context.mounted) _toast(context, 'On $name');
    return name;
  } catch (e) {
    if (context.mounted) showError(context, e);
    return null;
  }
}

/// Checks out a branch, offering to stash uncommitted changes that are in the way.
/// Returns the branch now checked out, null when it didn't happen.
Future<String?> switchBranch(BuildContext context, RiftClient c, String project, String name, {bool remote = false}) async {
  const timeout = Duration(minutes: 2);
  Future<String> checkout() async =>
      (await c.call('git.checkout', {'project': project, 'ref': name, 'kind': remote ? 'remote' : 'branch'}, timeout) as Map)['branch'] as String? ?? name;
  try {
    final branch = await checkout();
    if (context.mounted) _toast(context, 'On $branch');
    return branch;
  } on RpcException catch (e) {
    if (!context.mounted) return null;
    if (e.code != 'DIRTY') {
      showError(context, e);
      return null;
    }
  } catch (e) {
    if (context.mounted) showError(context, e);
    return null;
  }
  if (!context.mounted) return null;
  final stash = await confirm(
    context,
    'Uncommitted changes in the way',
    'Switching to $name would overwrite some of them. Stash them first, and apply them again whenever you want from Graph.',
    ok: 'Stash and switch',
  );
  if (!stash) return null;
  var stashed = false;
  try {
    await c.call('git.stash', {'project': project, 'message': 'Rift: before switching to $name'}, timeout);
    stashed = true;
    final branch = await checkout();
    if (context.mounted) _toast(context, 'On $branch. Your changes are in Graph, under Stashes');
    return branch;
  } catch (e) {
    // Refused for another reason: put the changes back.
    if (stashed && e is RpcException && e.code == 'GIT_FAILED') {
      try {
        await c.call('git.stashApply', {'project': project, 'index': 0, 'pop': true}, timeout);
      } catch (_) {} // still listed under Stashes
    }
    if (context.mounted) showError(context, e);
    return null;
  }
}

void _toast(BuildContext context, String text) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

/// Pops with the picked branch, or a null one for "New branch".
class _BranchesSheet extends StatefulWidget {
  const _BranchesSheet(this.branches);
  final List<_Branch> branches;
  @override
  State<_BranchesSheet> createState() => _BranchesSheetState();
}

class _BranchesSheetState extends State<_BranchesSheet> {
  /// More than this and there's a search field.
  static const _few = 8;

  /// Rows built at once; searching finds the others.
  static const _shown = 100;
  String _query = '';

  Widget _tile(_Branch b) => OptionTile(
        icon: b.remote ? AppIcons.cloudDownload : AppIcons.gitBranch,
        title: b.name,
        subtitle: [ago(b.ts), if (b.subject.isNotEmpty) b.subject].join(' · '),
        selected: b.current,
        onTap: () => Navigator.pop(context, (branch: b)),
      );

  Widget _note(String text) => Padding(
        padding: const EdgeInsets.fromLTRB(12, 14, 12, 6),
        child: Text(text, style: const TextStyle(fontSize: 12.5, color: RiftColors.textDim)),
      );

  @override
  Widget build(BuildContext context) {
    final q = _query.trim().toLowerCase();
    final found = widget.branches.where((b) => b.name.toLowerCase().contains(q)).toList();
    final shown = found.take(_shown);
    final remote = shown.where((b) => b.remote);
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const SheetHeader(title: 'Branches'),
      if (widget.branches.isEmpty)
        _note('No commits yet. Make the first one to start using branches.')
      else
        OptionTile(icon: AppIcons.plus, title: 'New branch…', onTap: () => Navigator.pop(context, (branch: null))),
      if (widget.branches.length > _few)
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
          child: TextField(
            autocorrect: false,
            decoration: const InputDecoration(hintText: 'Search branches'),
            onChanged: (v) => setState(() => _query = v),
          ),
        ),
      for (final b in shown.where((b) => !b.remote)) _tile(b),
      if (remote.isNotEmpty) _note('Only on the remote'),
      for (final b in remote) _tile(b),
      if (widget.branches.isNotEmpty && found.isEmpty) _note('No branch matches'),
      if (found.length > _shown) _note('${found.length - _shown} more. Search to find them.'),
    ]);
  }
}
