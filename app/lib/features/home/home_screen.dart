import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/errors.dart';
import '../../core/host.dart';
import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/rpc_client.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import '../chat/general_chat_screen.dart' show agoLabel;
import '../chat/usage_gauge.dart';
import 'biometric_card.dart';
import 'host_card.dart';
import 'start_actions.dart';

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
      if (mounted) setState(() => _states[e.sessionId!] = e.map['state'] as String? ?? '');
    });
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
              child: Text('Claude ${account['subscriptionType']}', style: const TextStyle(fontSize: 11, color: RiftColors.accentText, fontWeight: FontWeight.w600)),
            ),
          ],
        ]),
        actions: [
          if (connected) const UsageGauge(),
          PopupMenuButton<String>(
            tooltip: 'New',
            icon: const Icon(Icons.add_rounded),
            onSelected: (v) async {
              if (v == 'flutter') {
                final p = await newFlutterProject(context, ref);
                if (p != null) _open(p);
              }
            },
            itemBuilder: (_) => const [PopupMenuItem(value: 'flutter', child: ListTile(leading: Icon(Icons.flutter_dash), title: Text('New Flutter project'), dense: true))],
          ),
          IconButton(onPressed: () => context.push('/settings'), icon: const Icon(Icons.settings_outlined)),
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
                const HostCard(),
                const QuotaBanner(),
                const BiometricLockCard(),
                const SizedBox(height: 8),
                // Quick actions.
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: GridView.count(
                    crossAxisCount: 2,
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    mainAxisSpacing: 10,
                    crossAxisSpacing: 10,
                    childAspectRatio: 2.05,
                    children: [
                      if (Host.claudeReady)
                        _ActionTile(icon: Icons.auto_awesome_rounded, label: 'Ask Claude', hint: 'No project needed', highlight: true, onTap: canChat ? () => _openChat(fresh: true) : null)
                      else
                        _ActionTile(icon: Icons.auto_awesome_outlined, label: 'Set up Claude', hint: 'Install it on your ${Host.word}', onTap: null),
                      _ActionTile(icon: Icons.terminal_rounded, label: 'Terminal', hint: canTerminal || !connected ? 'Run commands' : 'Update Rift on your ${Host.word}', onTap: canTerminal ? () => context.push('/terminal') : null),
                      _ActionTile(
                        icon: Icons.folder_open_rounded,
                        label: 'Open folder',
                        hint: 'A project on your ${Host.word}',
                        onTap: connected
                            ? () async {
                                final p = await pickFolder(context, ref);
                                if (p != null) _open(p);
                              }
                            : null,
                      ),
                      _ActionTile(
                        icon: Icons.call_split_rounded,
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
                if (_error != null) Padding(padding: const EdgeInsets.all(16), child: Text(_error!, style: const TextStyle(color: RiftColors.error))),
                // Continue where you left off.
                if (_chats.isNotEmpty || recent.any((p) => p.lastSessionId != null)) ...[
                  const _Header('Continue'),
                  SizedBox(
                    height: 108,
                    child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 16), children: [
                      for (final s in _chats)
                        _ContinueCard(
                          icon: Icons.chat_bubble_outline_rounded,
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
                _Header('Projects', trailing: _loading ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)) : null),
                if (all.length > 6)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
                    child: TextField(
                      controller: _search,
                      decoration: InputDecoration(
                        isDense: true,
                        prefixIcon: const Icon(Icons.search_rounded, size: 20),
                        hintText: 'Search projects',
                        suffixIcon: q.isEmpty ? null : IconButton(icon: const Icon(Icons.close_rounded, size: 18), onPressed: _search.clear),
                      ),
                    ),
                  ),
                if (all.isEmpty && !_loading && connected)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                    child: Text('No projects yet. Open a folder on your ${Host.word} to start.', style: const TextStyle(color: RiftColors.textDim)),
                  ),
                for (final p in recentShown) _ProjectTile(p: p, onTap: () => _open(p.path)),
                if (others.isNotEmpty) ...[
                  if (q.isEmpty && !_showAll)
                    ListTile(
                      dense: true,
                      leading: const Icon(Icons.unfold_more_rounded, color: RiftColors.accentText),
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

IconData _kindIcon(String kind) => switch (kind) {
  'flutter' => Icons.flutter_dash,
  'react-native' || 'native' => Icons.smartphone_rounded,
  'web' => Icons.language_rounded,
  'node' => Icons.javascript_rounded,
  'git' => Icons.source_outlined,
  _ => Icons.folder_outlined,
};

class _Header extends StatelessWidget {
  const _Header(this.text, {this.trailing});
  final String text;
  final Widget? trailing;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 16, 8),
        child: Row(children: [
          Text(text, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: RiftColors.textDim, letterSpacing: 0.3)),
          const Spacer(),
          ?trailing,
        ]),
      );
}

class _ActionTile extends StatelessWidget {
  const _ActionTile({required this.icon, required this.label, required this.hint, required this.onTap, this.highlight = false});
  final IconData icon;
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
              Icon(icon, color: highlight ? RiftColors.secondary : RiftColors.accentText, size: 24),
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

class _ContinueCard extends StatelessWidget {
  const _ContinueCard({required this.icon, required this.title, required this.place, required this.when, required this.active, required this.onTap, this.waiting = false});
  final IconData icon;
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
                  Icon(icon, size: 16, color: RiftColors.textDim),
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
          child: Icon(_kindIcon(p.kind), size: 20, color: RiftColors.textDim),
        ),
        title: Row(children: [
          Flexible(child: Text(p.name, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w500))),
          if (p.dirty == true) const Padding(padding: EdgeInsets.only(left: 6), child: Icon(Icons.circle, size: 7, color: RiftColors.modified)),
        ]),
        subtitle: Text([p.shortPath, if (p.branch != null) '⎇ ${p.branch}'].join('   '), style: const TextStyle(fontSize: 12, color: RiftColors.textDim), overflow: TextOverflow.ellipsis),
        trailing: const Icon(Icons.chevron_right_rounded, color: RiftColors.textDim),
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
                prefixIcon: const Icon(Icons.auto_awesome_rounded, size: 18, color: RiftColors.accentText),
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
            icon: const Icon(Icons.arrow_upward_rounded),
            style: IconButton.styleFrom(backgroundColor: RiftColors.accent, disabledBackgroundColor: RiftColors.panel),
          ),
        ]),
      ),
    );
  }
}
