import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/errors.dart';
import '../../core/host.dart';
import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/rpc_client.dart';
import '../../core/skeleton.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import '../actions/actions_row.dart';
import '../chat/general_chat_screen.dart' show agoLabel;
import '../chat/usage_gauge.dart';
import 'biometric_card.dart';
import 'host_card.dart';
import 'host_files_screen.dart';
import 'start_actions.dart';
import '../../core/app_icons.dart';

/// Home: the computer and its live stats, quick actions, recent chats to continue, projects, and a
/// prompt bar to ask Claude right away.
class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});
  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  List<ProjectInfo>? _projects;
  List<SessionSummary> _chats = const [];
  /// Sessions loaded on the computer across every project and chat (`session.active`).
  List<SessionSummary> _active = const [];
  /// Live session states by id (`session.state` events), for the running dots.
  final _states = <String, String>{};
  String? _error;
  bool _loading = false;
  bool _showAll = false;
  final _search = TextEditingController();
  final _prompt = TextEditingController();
  StreamSubscription? _events;

  @override
  void initState() {
    super.initState();
    _search.addListener(() => setState(() {}));
    _prompt.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _events?.cancel();
    _search.dispose();
    _prompt.dispose();
    super.dispose();
  }

  void _listen(RiftClient c) {
    _events?.cancel();
    _events = c.events.where((e) => e.type == 'session.state' && e.sessionId != null).listen((e) {
      if (!mounted) return;
      final st = e.map['state'] as String? ?? '';
      setState(() => _states[e.sessionId!] = st);
      // A session we don't know about started working (another project, VS Code…): refetch.
      if (_working(st) && !_active.any((s) => s.id == e.sessionId)) _loadActive();
    });
  }

  static bool _working(String? st) => const {'running', 'waiting', 'starting'}.contains(st);

  Future<void> _loadActive() async {
    final c = ref.read(clientProvider);
    if (c == null || !c.connected) return;
    try {
      final r = await c.call('session.active');
      if (mounted) setState(() => _active = (r as List).map((e) => SessionSummary.fromJson(Map<String, dynamic>.from(e as Map))).toList());
    } catch (_) {
      /* older agent without session.active */
    }
  }

  Future<void> _load() async {
    final c = ref.read(clientProvider);
    if (c == null || !c.connected) return;
    _listen(c);
    setState(() => _loading = true);
    try {
      final home = Host.home;
      final results = await Future.wait([
        c.call('projects.list'),
        if (home != null && Host.claudeReady) c.call('session.list', {'project': home}).catchError((_) => const []),
      ]);
      unawaited(_loadActive());
      setState(() {
        _projects = (results[0] as List).map((e) => ProjectInfo.fromJson(Map<String, dynamic>.from(e as Map))).toList();
        _chats = results.length > 1 ? (results[1] as List).map((e) => SessionSummary.fromJson(Map<String, dynamic>.from(e as Map))).take(6).toList() : const [];
        _error = null;
      });
    } catch (e) {
      setState(() => _error = friendlyError(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _open(String path, {String? session}) async {
    await context.push(Uri(path: '/w', queryParameters: {'p': path, 'session': ?session}).toString());
    if (mounted) unawaited(_load());
  }

  Future<void> _openChat({String? session, String? text, bool fresh = false}) async {
    await context.push(Uri(path: '/chat', queryParameters: {'session': ?session, if (fresh) 'new': '1'}).toString(), extra: text);
    if (mounted) unawaited(_load());
  }

  void _sendPrompt() {
    final t = _prompt.text.trim();
    if (t.isEmpty) return;
    _prompt.clear();
    FocusScope.of(context).unfocus();
    _openChat(text: t);
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(connStateProvider, (prev, next) {
      if (next == ConnState.connected) _load();
    });
    final connected = ref.watch(connStateProvider) == ConnState.connected;
    if (_projects == null && !_loading && connected) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _load());
    }
    final account = (ref.watch(clientProvider)?.hello['account'] as Map?) ?? const {};
    final q = _search.text.trim().toLowerCase();
    final all = _projects ?? const <ProjectInfo>[];
    final recent = all.where((p) => p.source == 'recent').toList();
    final others = all.where((p) => p.source != 'recent' && (q.isEmpty || p.name.toLowerCase().contains(q) || p.path.toLowerCase().contains(q))).toList();
    final recentShown = q.isEmpty ? recent : recent.where((p) => p.name.toLowerCase().contains(q) || p.path.toLowerCase().contains(q)).toList();
    final canChat = connected && Host.claudeReady && Host.home != null;
    final canTerminal = connected && Host.supports('terminal');
    final activeNow = connected ? _active.where((s) => _working(_states[s.id] ?? s.state)).toList() : const <SessionSummary>[];

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 16,
        title: Row(children: [
          const Text('Rift', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 22, letterSpacing: -0.3)),
          if (account['subscriptionType'] != null) ...[
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(color: RiftColors.accentSoft, borderRadius: BorderRadius.circular(20)),
              child: Text(planName('${account['subscriptionType']}'), style: const TextStyle(fontSize: 11, color: RiftColors.accentText, fontWeight: FontWeight.w600)),
            ),
          ],
        ]),
        actions: [
          if (connected) const UsageGauge(),
          IconButton(
            tooltip: 'Files on your ${Host.word}',
            icon: const AppIcon(AppIcons.folderOpen),
            onPressed: connected
                ? () async {
                    final p = await Navigator.of(context).push<String>(MaterialPageRoute(builder: (_) => const HostFilesScreen()));
                    if (p != null) _open(p);
                  }
                : null,
          ),
          IconButton(onPressed: () => context.push('/settings'), icon: const AppIcon(AppIcons.settings)),
        ],
      ),
      body: Column(children: [
        Expanded(
          child: RefreshIndicator(
            onRefresh: _load,
            child: ListView(
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              padding: const EdgeInsets.only(bottom: 24),
              children: [
                const QuotaBanner(),
                const HostCard(),
                const BiometricLockCard(),
                const SizedBox(height: 8),
                // Quick actions.
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: GridView.count(
                    crossAxisCount: 2,
                    shrinkWrap: true,
                    padding: EdgeInsets.zero,
                    physics: const NeverScrollableScrollPhysics(),
                    mainAxisSpacing: 10,
                    crossAxisSpacing: 10,
                    childAspectRatio: 2.05,
                    children: [
                      if (Host.claudeReady)
                        _ActionTile(icon: AppIcons.aiSparkle, label: 'Ask Claude', hint: 'No project needed', highlight: true, onTap: canChat ? () => _openChat(fresh: true) : null)
                      else
                        _ActionTile(icon: AppIcons.aiSparkle, label: 'Set up Claude', hint: 'Install it on your ${Host.word}', onTap: null),
                      _ActionTile(icon: AppIcons.terminal, label: 'Terminal', hint: canTerminal || !connected ? 'Run commands' : 'Update Rift on your ${Host.word}', onTap: canTerminal ? () => context.push('/terminal') : null),
                      _ActionTile(
                        icon: AppIcons.folderOpen,
                        label: 'Open folder',
                        hint: 'A project on your ${Host.word}',
                        onTap: connected
                            ? () async {
                                final p = await pickFolder(context, ref, use: FolderUse.project);
                                if (p != null) _open(p);
                              }
                            : null,
                      ),
                      _ActionTile(
                        icon: AppIcons.gitBranch,
                        label: 'Clone repo',
                        hint: 'From a Git URL',
                        onTap: connected
                            ? () async {
                                final p = await cloneRepo(context, ref);
                                if (p != null) _open(p);
                              }
                            : null,
                      ),
                    ],
                  ),
                ),
                const ActionsRow(),
                if (_error != null) Padding(padding: const EdgeInsets.all(16), child: Text(_error!, style: const TextStyle(color: RiftColors.error))),
                // Sessions Claude is working on right now, anywhere on the computer.
                if (activeNow.isNotEmpty) ...[
                  _Header('Active (${activeNow.length})'),
                  for (final s in activeNow)
                    _ActiveTile(
                      s: s,
                      state: _states[s.id] ?? s.state,
                      chat: s.project == Host.home,
                      onTap: () => s.project == Host.home ? _openChat(session: s.id) : _open(s.project, session: s.id),
                    ),
                ],
                // Continue where you left off.
                if (_chats.isNotEmpty || recent.any((p) => p.lastSessionId != null)) ...[
                  const _Header('Continue'),
                  SizedBox(
                    height: 108,
                    child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 16), children: [
                      for (final s in _chats)
                        _ContinueCard(
                          icon: AppIcons.message,
                          title: s.title ?? 'Untitled chat',
                          place: 'Chat',
                          when: agoLabel(s.updatedAt),
                          active: const {'running', 'waiting', 'starting'}.contains(_states[s.id] ?? s.state),
                          waiting: (_states[s.id] ?? s.state) == 'waiting',
                          onTap: () => _openChat(session: s.id),
                        ),
                      for (final p in recent.where((p) => p.lastSessionId != null).take(4))
                        _ContinueCard(
                          icon: _kindIcon(p.kind),
                          title: p.name,
                          place: p.branch != null ? '⎇ ${p.branch}' : p.shortPath,
                          when: p.lastOpened != null ? agoLabel(p.lastOpened!) : '',
                          active: const {'running', 'waiting', 'starting'}.contains(_states[p.lastSessionId]),
                          waiting: _states[p.lastSessionId] == 'waiting',
                          onTap: () => _open(p.path),
                        ),
                    ]),
                  ),
                ],
                // Projects.
                const _Header('Projects'),
                if (_projects == null && _error == null && connected) const SkeletonList(rows: 5, rowHeight: 68, leading: 38, leadingRadius: 10, subtitle: true),
                if (all.length > 6)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
                    child: TextField(
                      controller: _search,
                      decoration: InputDecoration(
                        isDense: true,
                        prefixIcon: const AppIcon(AppIcons.search, size: 20),
                        hintText: 'Search projects',
                        suffixIcon: q.isEmpty ? null : IconButton(icon: const AppIcon(AppIcons.close, size: 18), onPressed: _search.clear),
                      ),
                    ),
                  ),
                if (_projects != null && all.isEmpty && connected)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                    child: Text('No projects yet. Open a folder on your ${Host.word} to start.', style: const TextStyle(color: RiftColors.textDim)),
                  ),
                for (final p in recentShown) _ProjectTile(p: p, onTap: () => _open(p.path)),
                if (others.isNotEmpty) ...[
                  if (q.isEmpty && !_showAll)
                    ListTile(
                      dense: true,
                      leading: const AppIcon(AppIcons.chevronsUpDown, color: RiftColors.accentText),
                      title: Text('All projects on this ${Host.word} (${others.length})', style: const TextStyle(color: RiftColors.accentText, fontSize: 14.5)),
                      onTap: () => setState(() => _showAll = true),
                    )
                  else ...[
                    if (q.isEmpty) _Header('On this ${Host.word}'),
                    for (final p in others) _ProjectTile(p: p, onTap: () => _open(p.path)),
                  ],
                ],
              ],
            ),
          ),
        ),
        if (canChat) _PromptBar(controller: _prompt, onSend: _sendPrompt),
      ]),
    );
  }
}

AppIconData _kindIcon(String kind) => switch (kind) {
  'flutter' => AppIcons.mobileDev,
  'react-native' || 'native' => AppIcons.smartphone,
  'web' => AppIcons.globe,
  'node' => AppIcons.fileCode,
  'git' => AppIcons.folderCode,
  _ => AppIcons.folder,
};

class _Header extends StatelessWidget {
  const _Header(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 16, 8),
        child: Text(text, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: RiftColors.textDim, letterSpacing: 0.3)),
      );
}

class _ActionTile extends StatelessWidget {
  const _ActionTile({required this.icon, required this.label, required this.hint, required this.onTap, this.highlight = false});
  final AppIconData icon;
  final String label;
  final String hint;
  final VoidCallback? onTap;
  final bool highlight;
  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    return Opacity(
      opacity: enabled ? 1 : 0.5,
      child: Material(
        color: highlight ? RiftColors.accentSoft : RiftColors.sidebar,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(borderRadius: BorderRadius.circular(16), border: Border.all(color: highlight ? RiftColors.accent.withValues(alpha: 0.5) : RiftColors.border)),
            child: Row(children: [
              AppIcon(icon, color: highlight ? RiftColors.secondary : RiftColors.accentText, size: 24),
              const SizedBox(width: 10),
              Expanded(
                child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                  Text(hint, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11.5, color: RiftColors.textDim)),
                ]),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

class _ActiveTile extends StatelessWidget {
  const _ActiveTile({required this.s, required this.state, required this.chat, required this.onTap});
  final SessionSummary s;
  final String state;
  final bool chat;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    final waiting = state == 'waiting';
    final color = waiting ? RiftColors.warning : RiftColors.accentText;
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 16),
      leading: Container(
        width: 38,
        height: 38,
        decoration: BoxDecoration(color: RiftColors.sidebar, borderRadius: BorderRadius.circular(10), border: Border.all(color: color.withValues(alpha: 0.6))),
        child: AppIcon(chat ? AppIcons.message : AppIcons.folderCode, size: 20, color: RiftColors.textDim),
      ),
      title: Text(s.title ?? 'Untitled chat', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w500)),
      subtitle: Text(chat ? 'Chat' : baseName(s.project), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, color: RiftColors.textDim)),
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        _Pulse(color: color),
        const SizedBox(width: 6),
        Text(waiting ? 'Needs you' : 'Working…', style: TextStyle(fontSize: 12, color: color)),
      ]),
      onTap: onTap,
    );
  }
}

class _ContinueCard extends StatelessWidget {
  const _ContinueCard({required this.icon, required this.title, required this.place, required this.when, required this.active, required this.onTap, this.waiting = false});
  final AppIconData icon;
  final String title;
  final String place;
  final String when;
  final bool active;
  final bool waiting;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(right: 10),
        child: Material(
          color: RiftColors.sidebar,
          borderRadius: BorderRadius.circular(16),
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: onTap,
            child: Container(
              width: 190,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(borderRadius: BorderRadius.circular(16), border: Border.all(color: active ? RiftColors.accent.withValues(alpha: 0.6) : RiftColors.border)),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  AppIcon(icon, size: 16, color: RiftColors.textDim),
                  const SizedBox(width: 6),
                  Expanded(child: Text(place, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11.5, color: RiftColors.textDim))),
                  if (active) _Pulse(color: waiting ? RiftColors.warning : RiftColors.accentText),
                ]),
                const SizedBox(height: 6),
                Expanded(child: Text(title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, height: 1.25))),
                Text(active ? (waiting ? 'Waiting for you' : 'Working…') : when, style: TextStyle(fontSize: 11.5, color: active ? (waiting ? RiftColors.warning : RiftColors.accentText) : RiftColors.textDim)),
              ]),
            ),
          ),
        ),
      );
}

/// A softly pulsing dot: this session is working or waiting for you.
class _Pulse extends StatefulWidget {
  const _Pulse({required this.color});
  final Color color;
  @override
  State<_Pulse> createState() => _PulseState();
}

class _PulseState extends State<_Pulse> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100))..repeat(reverse: true);
  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
        opacity: Tween(begin: 0.35, end: 1.0).animate(_c),
        child: Container(width: 8, height: 8, decoration: BoxDecoration(color: widget.color, shape: BoxShape.circle)),
      );
}

class _ProjectTile extends StatelessWidget {
  const _ProjectTile({required this.p, required this.onTap});
  final ProjectInfo p;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16),
        leading: Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(color: RiftColors.sidebar, borderRadius: BorderRadius.circular(10), border: Border.all(color: RiftColors.border)),
          child: AppIcon(_kindIcon(p.kind), size: 20, color: RiftColors.textDim),
        ),
        title: Row(children: [
          Flexible(child: Text(p.name, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w500))),
          if (p.dirty == true) const Padding(padding: EdgeInsets.only(left: 6), child: AppIcon(AppIcons.dot, size: 7, color: RiftColors.modified)),
        ]),
        subtitle: Text([p.shortPath, if (p.branch != null) '⎇ ${p.branch}'].join('   '), style: const TextStyle(fontSize: 12, color: RiftColors.textDim), overflow: TextOverflow.ellipsis),
        trailing: const AppIcon(AppIcons.chevronRight, color: RiftColors.textDim),
        onTap: onTap,
      );
}

/// Pinned at the bottom like a chat app: type and Claude starts on the computer right away.
class _PromptBar extends StatelessWidget {
  const _PromptBar({required this.controller, required this.onSend});
  final TextEditingController controller;
  final VoidCallback onSend;
  @override
  Widget build(BuildContext context) {
    final has = controller.text.trim().isNotEmpty;
    return Container(
      decoration: const BoxDecoration(color: RiftColors.bg, border: Border(top: BorderSide(color: RiftColors.border))),
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      child: SafeArea(
        top: false,
        child: Row(children: [
          Expanded(
            child: TextField(
              controller: controller,
              minLines: 1,
              maxLines: 4,
              textCapitalization: TextCapitalization.sentences,
              textInputAction: TextInputAction.send,
              onSubmitted: (_) => onSend(),
              decoration: InputDecoration(
                hintText: 'Ask Claude on your ${Host.word}…',
                prefixIcon: const AppIcon(AppIcons.aiSparkle, size: 18, color: RiftColors.accentText),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(24), borderSide: const BorderSide(color: RiftColors.border)),
                enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(24), borderSide: const BorderSide(color: RiftColors.border)),
                focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(24), borderSide: const BorderSide(color: RiftColors.accent)),
                contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                isDense: true,
              ),
            ),
          ),
          const SizedBox(width: 8),
          IconButton.filled(
            onPressed: has ? onSend : null,
            icon: const AppIcon(AppIcons.arrowUp),
            style: IconButton.styleFrom(backgroundColor: RiftColors.accent, disabledBackgroundColor: RiftColors.panel),
          ),
        ]),
      ),
    );
  }
}
