import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/errors.dart';
import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/rpc_client.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import '../chat/usage_gauge.dart';
import 'start_actions.dart';
import '../../core/host.dart';

/// VS Code-style welcome: Start actions + Recent projects on the Mac.
class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});
  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  List<ProjectInfo>? _projects;
  String? _error;
  bool _loading = false;

  Future<void> _load() async {
    final c = ref.read(clientProvider);
    if (c == null || !c.connected) return;
    setState(() => _loading = true);
    try {
      final r = await c.call('projects.list') as List;
      setState(() {
        _projects = r.map((e) => ProjectInfo.fromJson(Map<String, dynamic>.from(e as Map))).toList();
        _error = null;
      });
    } catch (e) {
      setState(() => _error = friendlyError(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void open(String path) => context.push(Uri(path: '/w', queryParameters: {'p': path}).toString());

  @override
  Widget build(BuildContext context) {
    ref.listen(connStateProvider, (prev, next) {
      if (next == ConnState.connected) _load();
    });
    if (_projects == null && !_loading && ref.watch(connStateProvider) == ConnState.connected) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _load());
    }
    final account = (ref.watch(clientProvider)?.hello['account'] as Map?) ?? const {};
    final recent = (_projects ?? []).where((p) => p.source == 'recent').toList();
    final others = (_projects ?? []).where((p) => p.source != 'recent').toList();

    return Scaffold(
      appBar: AppBar(
        title: Row(children: [
          const Text('Rift', style: TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(width: 10),
          _StatusDot(state: ref.watch(connStateProvider)),
          if (ref.watch(connStateProvider) == ConnState.connected) ...[const SizedBox(width: 8), const UsageGauge()],
        ]),
        actions: [IconButton(onPressed: () => context.push('/settings'), icon: const Icon(Icons.settings_outlined))],
      ),
      body: Column(children: [
        const ConnectionBanner(),
        const QuotaBanner(),
        Expanded(
          child: RefreshIndicator(
            onRefresh: _load,
            child: ListView(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 20, 16, 0),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const Text('Rift', style: TextStyle(fontSize: 34, fontWeight: FontWeight.w300, color: RiftColors.text)),
                    Text(
                      account['subscriptionType'] != null ? 'Claude ${account['subscriptionType']} · ${ref.watch(pairingProvider).value?.host ?? ''}' : 'Code on your ${Host.word} from anywhere',
                      style: const TextStyle(color: RiftColors.textDim, fontSize: 13),
                    ),
                  ]),
                ),
                const SectionHeader('Start'),
                _StartTile(icon: Icons.folder_open_outlined, label: 'Open Folder…', onTap: () async {
                  final p = await pickFolder(context, ref);
                  if (p != null) open(p);
                }),
                _StartTile(icon: Icons.call_split, label: 'Clone Git Repository…', onTap: () async {
                  final p = await cloneRepo(context, ref);
                  if (p != null) open(p);
                }),
                _StartTile(icon: Icons.flutter_dash, label: 'New Flutter Project…', onTap: () async {
                  final p = await newFlutterProject(context, ref);
                  if (p != null) open(p);
                }),
                if (_error != null) Padding(padding: const EdgeInsets.all(16), child: Text(_error!, style: const TextStyle(color: RiftColors.error))),
                SectionHeader('Recent', trailing: _loading ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)) : null),
                if (recent.isEmpty && !_loading) const Padding(padding: EdgeInsets.fromLTRB(16, 0, 16, 8), child: Text('Nothing opened from Rift yet.', style: TextStyle(color: RiftColors.textDim))),
                for (final p in recent) _ProjectTile(p: p, onTap: () => open(p.path)),
                if (others.isNotEmpty) SectionHeader('On this ${Host.word}'),
                for (final p in others) _ProjectTile(p: p, onTap: () => open(p.path)),
                const SizedBox(height: 40),
              ],
            ),
          ),
        ),
      ]),
    );
  }
}

class _StatusDot extends StatelessWidget {
  const _StatusDot({required this.state});
  final ConnState state;
  @override
  Widget build(BuildContext context) {
    final (color, label) = switch (state) {
      ConnState.connected => (RiftColors.added, '${Host.word} online'),
      ConnState.connecting => (RiftColors.warning, 'connecting'),
      _ => (RiftColors.error, 'offline'),
    };
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Container(width: 8, height: 8, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
      const SizedBox(width: 6),
      Text(label, style: const TextStyle(fontSize: 12, color: RiftColors.textDim)),
    ]);
  }
}

class _StartTile extends StatelessWidget {
  const _StartTile({required this.icon, required this.label, required this.onTap});
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => ListTile(
        dense: true,
        leading: Icon(icon, color: RiftColors.accentText),
        title: Text(label, style: const TextStyle(color: RiftColors.accentText, fontSize: 15)),
        onTap: onTap,
      );
}

class _ProjectTile extends StatelessWidget {
  const _ProjectTile({required this.p, required this.onTap});
  final ProjectInfo p;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    final icon = switch (p.kind) { 'flutter' => Icons.flutter_dash, 'react-native' || 'native' => Icons.smartphone, 'web' => Icons.language, 'node' => Icons.javascript, 'git' => Icons.source_outlined, _ => Icons.folder_outlined };
    return ListTile(
      leading: Icon(icon, color: RiftColors.textDim),
      title: Row(children: [
        Flexible(child: Text(p.name, overflow: TextOverflow.ellipsis)),
        if (p.dirty == true) const Padding(padding: EdgeInsets.only(left: 6), child: Icon(Icons.circle, size: 7, color: RiftColors.modified)),
      ]),
      subtitle: Text([p.shortPath, if (p.branch != null) '⎇ ${p.branch}'].join('   '), style: const TextStyle(fontSize: 12, color: RiftColors.textDim), overflow: TextOverflow.ellipsis),
      onTap: onTap,
    );
  }
}
