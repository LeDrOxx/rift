import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/errors.dart';
import '../../core/providers.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import '../../core/app_icons.dart';

/// Folder browser limited to the agent's allowed roots. Returns the chosen folder path.
Future<String?> pickFolder(BuildContext context, WidgetRef ref, {bool forParent = false}) {
  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    backgroundColor: RiftColors.sidebar,
    builder: (_) => FractionallySizedBox(heightFactor: 0.85, child: _FolderBrowser(ref: ref, forParent: forParent)),
  );
}

class _FolderBrowser extends StatefulWidget {
  const _FolderBrowser({required this.ref, required this.forParent});
  final WidgetRef ref;
  final bool forParent;
  @override
  State<_FolderBrowser> createState() => _FolderBrowserState();
}

class _FolderBrowserState extends State<_FolderBrowser> {
  Map<String, dynamic>? _listing;
  String? _error;

  @override
  void initState() {
    super.initState();
    _go(null);
  }

  Future<void> _go(String? path) async {
    try {
      final r = await widget.ref.read(clientProvider)!.call('projects.browse', {'path': ?path});
      setState(() {
        _listing = Map<String, dynamic>.from(r as Map);
        _error = null;
      });
    } catch (e) {
      setState(() => _error = friendlyError(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = _listing;
    final path = (l?['path'] as String?) ?? '';
    final entries = ((l?['entries'] as List?) ?? []).cast<Map>();
    return Column(children: [
      ListTile(
        leading: path.isEmpty ? null : IconButton(icon: const AppIcon(AppIcons.arrowUp), onPressed: () => _go((l?['parent'] as String?)?.isEmpty ?? true ? null : l!['parent'] as String)),
        title: Text(path.isEmpty ? 'Allowed folders' : path.replaceFirst(RegExp(r'^/Users/[^/]+'), '~'), style: const TextStyle(fontSize: 14)),
        trailing: path.isEmpty ? null : FilledButton(onPressed: () => Navigator.pop(context, path), child: Text(widget.forParent ? 'Use here' : 'Open')),
      ),
      const Divider(),
      if (_error != null) Padding(padding: const EdgeInsets.all(16), child: Text(_error!, style: const TextStyle(color: RiftColors.error))),
      Expanded(
        child: ListView(children: [
          for (final e in entries)
            ListTile(
              leading: AppIcon(e['kind'] == 'flutter' ? AppIcons.mobileDev : e['kind'] == 'react-native' || e['kind'] == 'native' ? AppIcons.smartphone : e['kind'] != null ? AppIcons.folderCode : AppIcons.folder, color: RiftColors.textDim),
              title: Text(e['name'] as String),
              trailing: e['kind'] != null && !widget.forParent
                  ? TextButton(onPressed: () => Navigator.pop(context, e['path'] as String), child: const Text('Open'))
                  : const AppIcon(AppIcons.chevronRight, color: RiftColors.textDim),
              onTap: () => _go(e['path'] as String),
            ),
        ]),
      ),
    ]);
  }
}

Future<String?> cloneRepo(BuildContext context, WidgetRef ref) async {
  final url = TextEditingController();
  final root = await pickFolder(context, ref, forParent: true);
  if (root == null || !context.mounted) return null;
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: const Text('Clone repository'),
      content: TextField(controller: url, autofocus: true, decoration: const InputDecoration(hintText: 'https://github.com/you/repo.git'), keyboardType: TextInputType.url, autocorrect: false),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Clone')),
      ],
    ),
  );
  if (ok != true || !context.mounted) return null;
  return _busy(context, () async {
    final r = await ref.read(clientProvider)!.call('projects.clone', {'root': root, 'url': url.text.trim()}, const Duration(minutes: 10));
    return (r as Map)['path'] as String;
  });
}

Future<String?> newFlutterProject(BuildContext context, WidgetRef ref) async {
  final name = TextEditingController();
  final root = await pickFolder(context, ref, forParent: true);
  if (root == null || !context.mounted) return null;
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: const Text('New Flutter project'),
      content: TextField(controller: name, autofocus: true, decoration: const InputDecoration(hintText: 'my_app'), autocorrect: false),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Create')),
      ],
    ),
  );
  if (ok != true || !context.mounted) return null;
  return _busy(context, () async {
    final r = await ref.read(clientProvider)!.call('projects.createFlutter', {'root': root, 'name': name.text.trim()}, const Duration(minutes: 5));
    return (r as Map)['path'] as String;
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
