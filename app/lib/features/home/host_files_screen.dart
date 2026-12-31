import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/app_icons.dart';
import '../../core/errors.dart';
import '../../core/host.dart';
import '../../core/providers.dart';
import '../../core/skeleton.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import '../changes/changes_tab.dart' show FileScreen;
import '../files/download.dart';
import '../files/file_viewer.dart' show FileSource;
import 'start_actions.dart' show newFolder;

/// Browse the computer's files: the home folder on a Mac (or Linux), the drives on Windows.
/// Read-only; any folder can be opened as a project. Pops with that project's path.
class HostFilesScreen extends ConsumerStatefulWidget {
  const HostFilesScreen({super.key});
  @override
  ConsumerState<HostFilesScreen> createState() => _HostFilesScreenState();
}

class _HostFilesScreenState extends ConsumerState<HostFilesScreen> {
  Map<String, dynamic>? _listing;
  String? _error;
  bool _loading = false;
  bool _hidden = false;

  @override
  void initState() {
    super.initState();
    _go(null);
  }

  String get _path => (_listing?['path'] as String?) ?? '';
  String? get _parent => _listing?['parent'] as String?;

  /// [refresh] keeps the current rows on screen while they reload.
  Future<void> _go(String? path, {bool refresh = false}) async {
    setState(() => _loading = !refresh);
    try {
      final r = await ref.read(clientProvider)!.call('host.browse', {'path': ?path, if (_hidden) 'hidden': true});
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
      final path = await newFolder(context, ref.read(clientProvider)!, _path);
      if (path != null && mounted) await _go(path);
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  Future<void> _openAsProject(String path) async {
    try {
      final r = await ref.read(clientProvider)!.call('host.openFolder', {'path': path});
      if (mounted) Navigator.pop(context, (r as Map)['path'] as String);
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final entries = ((_listing?['entries'] as List?) ?? const []).cast<Map>();
    final atTop = _parent == null;
    return PopScope(
      // Back goes up a folder first, then leaves.
      canPop: atTop,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !atTop) _go(_parent!.isEmpty ? null : _parent);
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(hostPathLabel(_path), style: const TextStyle(fontSize: 15), overflow: TextOverflow.ellipsis),
          actions: [
            if (_path.isNotEmpty) IconButton(tooltip: 'New folder', icon: const AppIcon(AppIcons.plus), onPressed: _newFolder),
            PopupMenuButton<String>(
              icon: const AppIcon(AppIcons.moreVertical),
              onSelected: (v) {
                if (v == 'open') _openAsProject(_path);
                if (v == 'hidden') {
                  setState(() => _hidden = !_hidden);
                  _go(_path.isEmpty ? null : _path);
                }
              },
              itemBuilder: (_) => [
                if (_path.isNotEmpty) const PopupMenuItem(value: 'open', child: ListTile(leading: AppIcon(AppIcons.folderCode), title: Text('Open this folder as project'), dense: true)),
                PopupMenuItem(value: 'hidden', child: ListTile(leading: AppIcon(_hidden ? AppIcons.checkboxChecked : AppIcons.checkbox), title: const Text('Show hidden files'), dense: true)),
              ],
            ),
          ],
        ),
        body: _error != null && _listing == null
            ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(_error!, style: const TextStyle(color: RiftColors.error), textAlign: TextAlign.center)))
            : RefreshIndicator(
                onRefresh: () => _go(_path.isEmpty ? null : _path, refresh: true),
                child: ListView(children: [
                  if (_error != null) Padding(padding: const EdgeInsets.all(16), child: Text(_error!, style: const TextStyle(color: RiftColors.error))),
                  if (!atTop)
                    ListTile(
                      dense: true,
                      leading: const AppIcon(AppIcons.arrowUp, size: 20, color: RiftColors.textDim),
                      title: const Text('..'),
                      onTap: () => _go(_parent!.isEmpty ? null : _parent),
                    ),
                  if (_loading)
                    const SkeletonList(rows: 14, leading: 20)
                  else if (_listing != null && entries.isEmpty)
                    const Padding(padding: EdgeInsets.all(24), child: Center(child: Text('Empty folder', style: TextStyle(color: RiftColors.textDim))))
                  else
                    for (final e in entries) _entry(e),
                ]),
              ),
      ),
    );
  }

  Widget _entry(Map e) {
    final dir = e['dir'] == true;
    final path = e['path'] as String;
    final drive = _path.isEmpty; // Windows top level
    return Opacity(
      opacity: e['hidden'] == true ? 0.6 : 1,
      child: ListTile(
        dense: true,
        leading: AppIcon(drive ? AppIcons.desktopComputer : dir ? AppIcons.folder : AppIcons.file, size: 20, color: dir ? RiftColors.modified : RiftColors.textDim),
        title: Text('${e['name']}', overflow: TextOverflow.ellipsis),
        trailing: dir ? const AppIcon(AppIcons.chevronRight, color: RiftColors.textDim) : Text(_size(e['size']), style: const TextStyle(fontSize: 11, color: RiftColors.textDim)),
        onTap: dir ? () => _go(path) : () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => FileScreen(project: null, path: path))),
        onLongPress: drive ? null : dir ? () => _folderMenu(e) : () => downloadFile(context, FileSource.host(ref.read(clientProvider)!, path)),
      ),
    );
  }

  Future<void> _folderMenu(Map e) async {
    final v = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: RiftColors.sidebar,
      builder: (c) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(title: Text('${e['name']}', style: const TextStyle(fontWeight: FontWeight.w600))),
          ListTile(leading: const AppIcon(AppIcons.folderCode), title: const Text('Open as project'), onTap: () => Navigator.pop(c, 'open')),
        ]),
      ),
    );
    if (v == 'open') _openAsProject(e['path'] as String);
  }

  String _size(dynamic s) {
    final n = (s as num?)?.toInt() ?? 0;
    return n > 1024 * 1024 * 1024
        ? '${(n / 1024 / 1024 / 1024).toStringAsFixed(1)} GB'
        : n > 1024 * 1024
        ? '${(n / 1024 / 1024).toStringAsFixed(1)} MB'
        : n > 1024
        ? '${(n / 1024).toStringAsFixed(0)} KB'
        : '$n B';
  }
}
