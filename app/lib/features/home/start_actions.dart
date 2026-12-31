import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/errors.dart';
import '../../core/host.dart';
import '../../core/providers.dart';
import '../../core/rpc_client.dart';
import '../../core/skeleton.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import '../../core/app_icons.dart';

/// Asks for a name and makes that folder in [path] on the computer, or in [project] when given
/// ([path] is then relative). Returns the new folder's path, null when cancelled.
Future<String?> newFolder(BuildContext context, RiftClient client, String path, {String? project}) async {
  final where = project == null ? hostPathLabel(path) : path.isEmpty ? baseName(project) : path;
  final r = await askText(context, title: 'New folder', description: 'In $where', hint: 'Folder name', ok: 'Create folder');
  if (r == null) return null;
  final made = await client.call(project == null ? 'host.mkdir' : 'fs.mkdir', {'project': ?project, 'path': path, 'name': r.text});
  return (made as Map)['path'] as String;
}

/// What a folder is picked for.
enum FolderUse {
  project('Open a folder', 'Open'),
  clone('Clone into', 'Clone here'),
  script('Run in', 'Use folder');

  const FolderUse(this.title, this.button);
  final String title, button;
}

/// Browses the computer's folders (the home folder, or the drives on Windows) and returns the
/// one picked.
Future<String?> pickFolder(BuildContext context, WidgetRef ref, {required FolderUse use}) {
  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    backgroundColor: RiftColors.sidebar,
    builder: (_) => FractionallySizedBox(heightFactor: 0.85, child: _FolderBrowser(ref: ref, use: use)),
  );
}

class _FolderBrowser extends StatefulWidget {
  const _FolderBrowser({required this.ref, required this.use});
  final WidgetRef ref;
  final FolderUse use;
  @override
  State<_FolderBrowser> createState() => _FolderBrowserState();
}

class _FolderBrowserState extends State<_FolderBrowser> {
  Map<String, dynamic>? _listing;
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _go(null);
  }

  Future<void> _go(String? path) async {
    setState(() => _loading = true);
    try {
      final r = await widget.ref.read(clientProvider)!.call('host.browse', {'path': ?path, 'folders': true});
      if (!mounted) return;
      setState(() {
        _listing = Map<String, dynamic>.from(r as Map);
        _error = null;
      });
    } catch (e) {
      if (mounted) setState(() => _error = friendlyError(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _newFolder() async {
    try {
      final path = await newFolder(context, widget.ref.read(clientProvider)!, _listing!['path'] as String);
      if (path != null && mounted) await _go(path);
    } catch (e) {
      if (mounted) setState(() => _error = friendlyError(e));
    }
  }

  Future<void> _pick(String path) async {
    // Cloning asks for no more than the new folder, and scripts may always run in the home folder.
    if (widget.use == FolderUse.clone || (widget.use == FolderUse.script && _isHome(path))) return Navigator.pop(context, path);
    try {
      final r = await widget.ref.read(clientProvider)!.call('host.openFolder', {'path': path});
      if (mounted) Navigator.pop(context, (r as Map)['path'] as String);
    } catch (e) {
      if (mounted) setState(() => _error = friendlyError(e));
    }
  }

  /// The listing only has no way up in the home folder, or above the drives on Windows.
  bool _isHome(String path) => path.isNotEmpty && path == _listing?['path'] && _listing?['parent'] == null;

  /// A whole home folder or drive isn't a project.
  bool get _canPick {
    final path = _listing?['path'] as String? ?? '', parent = _listing?['parent'] as String?;
    return path.isNotEmpty &&
        switch (widget.use) {
          FolderUse.project => parent != null && parent.isNotEmpty,
          FolderUse.clone => true,
          FolderUse.script => parent != '',
        };
  }

  @override
  Widget build(BuildContext context) {
    final path = (_listing?['path'] as String?) ?? '';
    final parent = _listing?['parent'] as String?;
    final entries = ((_listing?['entries'] as List?) ?? []).cast<Map>().where((e) => e['dir'] == true).toList();
    return Column(children: [
      ListTile(
        leading: parent == null ? null : IconButton(tooltip: 'Up', icon: const AppIcon(AppIcons.arrowUp), onPressed: () => _go(parent.isEmpty ? null : parent)),
        title: Text(widget.use.title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
        subtitle: _listing == null ? null : Text(hostPathLabel(path), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5, color: RiftColors.textDim)),
        trailing: _canPick ? FilledButton(onPressed: _loading ? null : () => _pick(path), child: Text(widget.use.button)) : null,
      ),
      const Divider(),
      if (_error != null) Padding(padding: const EdgeInsets.all(16), child: Text(_error!, style: const TextStyle(color: RiftColors.error))),
      Expanded(
        child: _loading
            ? const SkeletonList(rows: 12, leading: 24)
            : ListView(key: ValueKey(path), children: [
                // Not among the drives on Windows.
                if (path.isNotEmpty)
                  ListTile(
                    leading: const AppIcon(AppIcons.plus, color: RiftColors.accentText),
                    title: const Text('New folder', style: TextStyle(color: RiftColors.accentText)),
                    onTap: _newFolder,
                  ),
                if (entries.isEmpty && _listing != null)
                  const Padding(padding: EdgeInsets.all(24), child: Center(child: Text('No folders in here', style: TextStyle(color: RiftColors.textDim)))),
                for (final e in entries)
                  ListTile(
                    leading: AppIcon(path.isEmpty ? AppIcons.desktopComputer : e['kind'] == 'flutter' ? AppIcons.mobileDev : e['kind'] == 'react-native' || e['kind'] == 'native' ? AppIcons.smartphone : e['kind'] != null ? AppIcons.folderCode : AppIcons.folder, color: RiftColors.textDim),
                    title: Text(e['name'] as String),
                    trailing: e['kind'] != null && widget.use == FolderUse.project
                        ? TextButton(onPressed: () => _pick(e['path'] as String), child: const Text('Open'))
                        : const AppIcon(AppIcons.chevronRight, color: RiftColors.textDim),
                    onTap: () => _go(e['path'] as String),
                  ),
              ]),
      ),
    ]);
  }
}

Future<String?> cloneRepo(BuildContext context, WidgetRef ref) async {
  final root = await pickFolder(context, ref, use: FolderUse.clone);
  if (root == null || !context.mounted) return null;
  final r = await askText(
    context,
    title: 'Clone a repository',
    description: 'Into ${hostPathLabel(root)}',
    hint: 'https://github.com/you/repo.git',
    keyboardType: TextInputType.url,
    ok: 'Clone',
  );
  if (r == null || !context.mounted) return null;
  return _busy(context, () async {
    final done = await ref.read(clientProvider)!.call('projects.clone', {'root': root, 'url': r.text}, const Duration(minutes: 10));
    return (done as Map)['path'] as String;
  });
}

Future<String?> _busy(BuildContext context, Future<String> Function() fn) async {
  showDialog(context: context, barrierDismissible: false, builder: (_) => const Center(child: CircularProgressIndicator()));
  try {
    return await fn();
  } catch (e) {
    if (context.mounted) showError(context, e);
    return null;
  } finally {
    if (context.mounted) Navigator.of(context, rootNavigator: true).pop();
  }
}
