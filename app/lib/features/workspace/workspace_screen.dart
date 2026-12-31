import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/errors.dart';
import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/rpc_client.dart';
import '../../core/speech.dart';
import '../../core/storage.dart';
import '../../core/skeleton.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import '../changes/branches_sheet.dart';
import '../changes/changes_tab.dart';
import '../chat/chat_controller.dart';
import '../chat/chat_tab.dart';
import '../chat/usage_gauge.dart';
import '../device/device_tab.dart';
import '../preview/browser_tab.dart';
import '../../core/host.dart';
import '../../core/swipe_back.dart';
import '../../core/app_icons.dart';

const _tabs = ['chat', 'changes', 'device'];

class WorkspaceScreen extends ConsumerStatefulWidget {
  const WorkspaceScreen({super.key, required this.project, this.initialTab = 'chat', this.sessionId});
  final String project;
  final String initialTab;
  final String? sessionId;
  @override
  ConsumerState<WorkspaceScreen> createState() => _WorkspaceScreenState();
}

class _WorkspaceScreenState extends ConsumerState<WorkspaceScreen> {
  // Without Claude Code on the computer there's no chat: open on the preview.
  late int _tab = widget.initialTab == 'chat' && !Host.claudeReady ? 2 : _tabs.indexOf(widget.initialTab).clamp(0, 2);
  ProjectInfo? _info;
  ChatController? _chat;
  String? _error;
  TurnRange? _turn;
  /// Uncommitted files, shown as a badge on the Changes tab.
  int _changedCount = 0;

  /// Checked-out branch, kept current by the Changes tab.
  String? _branch;
  String? _navDevice;
  /// Which preview shows when the preview mode is "both" (`device` or `browser`).
  String _previewKind = 'device';
  StreamSubscription? _nav;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _open());
    Prefs.previewKind(widget.project).then((k) {
      if (k != null && mounted) setState(() => _previewKind = k);
    });
  }

  Future<void> _open({String? sessionId, String? resumeSdkId, bool fresh = false}) async {
    final c = ref.read(clientProvider);
    if (c == null || !c.connected) return;
    try {
      final id = sessionId ?? widget.sessionId;
      final (method, params) = fresh || resumeSdkId != null
          ? ('session.start', {'project': widget.project, 'resumeSdkId': ?resumeSdkId})
          : id != null
              ? ('session.open', {'id': id})
              : ('session.resumeLast', {'project': widget.project});
      // Both at once: neither needs the other's answer.
      final opening = ChatController.open(c, method, params, project: widget.project)..ignore(); // awaited below; its error waits until then
      final Map r;
      try {
        r = await c.call('projects.open', {'path': widget.project}) as Map;
      } catch (_) {
        unawaited(opening.then((chat) => chat.dispose(), onError: (_) {}));
        rethrow;
      }
      final chat = await opening;
      if (!mounted) return chat.dispose();
      _info = ProjectInfo.fromJson(Map<String, dynamic>.from(r['project'] as Map));
      _branch = _info!.branch ?? _branch;
      _chat?.dispose();
      _chat = chat;
      _nav?.cancel();
      _nav = c.events.where((e) => e.type == 'ui.navigate' && e.project == _info!.path).listen((e) {
        final tab = _tabs.indexOf(e.map['tab'] as String? ?? '');
        if (tab >= 0) setState(() => _tab = tab);
        _navDevice = e.map['deviceId'] as String?;
        // Claude opened the web preview (or booted a device): show that preview when both are on.
        final kind = e.map['preview'] == 'browser' ? 'browser' : (_navDevice != null ? 'device' : null);
        if (kind != null) _setPreviewKind(kind);
      });
      setState(() => _error = null);
    } catch (e) {
      if (mounted) setState(() => _error = friendlyError(e));
    }
  }

  void _setPreviewKind(String kind) {
    if (kind == _previewKind) return;
    setState(() => _previewKind = kind);
    Prefs.setPreviewKind(widget.project, kind);
  }

  /// The preview tab, by the user's preview mode: devices, the browser, or a switch between them.
  /// Only one is built at a time: they share this connection's single video peer.
  Widget _preview(ProjectInfo info, String mode) {
    final kind = mode == 'both' ? _previewKind : (mode == 'web' ? 'browser' : 'device');
    final tab = kind == 'browser'
        ? BrowserTab(key: ValueKey('browser:${info.path}'), project: info.path)
        : DeviceTab(key: ValueKey('device:${info.path}'), project: info.path, projectKind: info.kind, preferDeviceId: _navDevice);
    return tab;
  }

  @override
  void dispose() {
    _nav?.cancel();
    _chat?.dispose();
    super.dispose();
  }

  Future<void> _sessions() async {
    final c = ref.read(clientProvider)!;
    final r = await c.call('session.list', {'project': _info!.path}) as List;
    final list = r.map((e) => SessionSummary.fromJson(Map<String, dynamic>.from(e as Map))).toList();
    if (!mounted) return;
    final picked = await showModalBottomSheet<Object>(
      context: context,
      backgroundColor: RiftColors.sidebar,
      isScrollControlled: true,
      builder: (c) => FractionallySizedBox(
        heightFactor: 0.7,
        child: ListView(children: [
          ListTile(leading: const AppIcon(AppIcons.plus, color: RiftColors.accentText), title: const Text('New session', style: TextStyle(color: RiftColors.accentText)), onTap: () => Navigator.pop(c, 'new')),
          const Divider(),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Text('All Claude Code sessions for ${_info!.name}', style: const TextStyle(fontSize: 11, color: RiftColors.textDim)),
          ),
          for (final s in list)
            ListTile(
              leading: AppIcon(s.origin == 'desk' ? AppIcons.monitor : AppIcons.smartphone, size: 20, color: s.id == _chat?.sessionId ? RiftColors.accentText : RiftColors.textDim),
              title: Text(s.title ?? 'Untitled', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: s.id == _chat?.sessionId ? FontWeight.w600 : null)),
              subtitle: Text(
                '${_ago(s.updatedAt)} · ${s.origin == 'desk' ? '${Host.word} (VS Code / terminal)' : 'Rift'}${s.state == 'running' || s.state == 'waiting' ? ' · running' : ''}',
                style: const TextStyle(fontSize: 12, color: RiftColors.textDim),
              ),
              trailing: s.state == 'running' || s.state == 'waiting' ? const AppIcon(AppIcons.dot, size: 8, color: RiftColors.accentText) : null,
              onTap: () => Navigator.pop(c, s),
            ),
        ]),
      ),
    );
    if (!mounted || picked == null) return; // dismissed
    if (picked == 'new') return _newSession();
    if (picked is! SessionSummary) return;
    if (picked.origin == 'desk') {
      await _open(resumeSdkId: picked.sdkSessionId);
    } else {
      await _open(sessionId: picked.id);
    }
  }

  Future<void> _branches() async {
    final branch = await showBranches(context, ref.read(clientProvider)!, _info!.path);
    // The Changes tab reloads on the computer's own update.
    if (branch != null && mounted) setState(() => _branch = branch);
  }

  Future<void> _newSession() async {
    if (_chat?.busy == true && !await confirm(context, 'Start a new session?', 'Claude is still working in the current one. It keeps running on the ${Host.word}.', ok: 'New session')) return;
    await _open(fresh: true);
  }

  String _ago(int ms) {
    final d = DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(ms));
    if (d.inMinutes < 1) return 'just now';
    if (d.inHours < 1) return '${d.inMinutes}m ago';
    if (d.inDays < 1) return '${d.inHours}h ago';
    return '${d.inDays}d ago';
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(connStateProvider, (prev, next) {
      if (next == ConnState.connected && _chat == null) _open();
    });
    final info = _info;
    final mode = ref.watch(previewModeProvider);
    final web = mode == 'web';
    // Replies are read aloud only while the chat tab is the one on screen.
    _chat?.speechActive = _tab == 0 && Host.claudeReady;
    // No iOS swipe-back on the preview tab: edge swipes there go to the device/page.
    return NoSwipeBack(disabled: _tab == 2, child: Scaffold(
      appBar: AppBar(
        title: _Title(name: info?.name ?? baseName(widget.project), branch: _branch, onBranches: info == null ? null : _branches),
        actions: [
          if (_tab == 2 && mode == 'both' && info != null)
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: _PreviewSwitch(value: _previewKind, onChanged: _setPreviewKind),
            ),
          if (_tab == 1 && info != null)
            IconButton(tooltip: 'Browse files', icon: const AppIcon(AppIcons.folder), onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => FileBrowser(project: info.path)))),
          if (_tab == 0 && Host.claudeReady) ...[
            const UsageGauge(),
            const _StopReadingButton(),
            IconButton(tooltip: 'Sessions', icon: const AppIcon(AppIcons.history), onPressed: info == null ? null : _sessions),
            IconButton(tooltip: 'New session', icon: const AppIcon(AppIcons.messagePlus), onPressed: info == null ? null : _newSession),
          ],
        ],
      ),
      body: Column(children: [
        const ConnectionBanner(),
        const QuotaBanner(),
        if (_error != null) Padding(padding: const EdgeInsets.all(16), child: Text(_error!, style: const TextStyle(color: RiftColors.error))),
        Expanded(
          child: info == null || _chat == null
              ? (_error == null ? const SkeletonChat() : const SizedBox())
              : IndexedStack(index: _tab, children: [
                  if (!Host.claudeReady)
                    const _NoClaude()
                  else
                    ChatTab(
                      key: ValueKey(_chat!.sessionId),
                      controller: _chat!,
                      onShowTurnChanges: (b, a) => setState(() {
                        _turn = TurnRange(b, a);
                        _tab = 1;
                      }),
                    ),
                  ChangesTab(
                    project: info.path,
                    turn: _turn,
                    onClearTurn: () => setState(() => _turn = null),
                    onCount: (n) {
                      if (mounted && n != _changedCount) setState(() => _changedCount = n);
                    },
                    onBranch: (b) {
                      if (mounted && b != _branch) setState(() => _branch = b);
                    },
                  ),
                  _preview(info, mode),
                ]),
        ),
      ]),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (i) => setState(() => _tab = i),
        destinations: [
          const NavigationDestination(icon: AppIcon(AppIcons.message), selectedIcon: AppIcon(AppIcons.message), label: 'Chat'),
          NavigationDestination(
            icon: Badge(label: Text(_changedCount > 99 ? '99+' : '$_changedCount'), isLabelVisible: _changedCount > 0, child: const AppIcon(AppIcons.gitDiff)),
            selectedIcon: Badge(label: Text(_changedCount > 99 ? '99+' : '$_changedCount'), isLabelVisible: _changedCount > 0, child: const AppIcon(AppIcons.gitDiff)),
            label: 'Changes',
          ),
          NavigationDestination(
            icon: AppIcon(web ? AppIcons.browser : AppIcons.smartphone),
            selectedIcon: AppIcon(web ? AppIcons.browser : AppIcons.smartphone),
            label: mode == 'mobile' ? 'Device' : 'Preview',
          ),
        ],
      ),
    ));
  }
}

/// Project name over its branch; tapping it lists the branches.
class _Title extends StatelessWidget {
  const _Title({required this.name, required this.branch, required this.onBranches});
  final String name;
  final String? branch;
  final VoidCallback? onBranches;

  @override
  Widget build(BuildContext context) {
    final title = Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 16));
    if (branch == null) return title;
    return Semantics(
      button: true,
      hint: 'Switch branch',
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onBranches,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Column(mainAxisSize: MainAxisSize.min, mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
            title,
            Row(mainAxisSize: MainAxisSize.min, children: [
              Flexible(child: Text('⎇ $branch', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11, color: RiftColors.textDim))),
              const SizedBox(width: 3),
              const AppIcon(AppIcons.chevronDown, size: 12, color: RiftColors.textDim),
            ]),
          ]),
        ),
      ),
    );
  }
}

/// Compact Device / Web pill in the app bar (preview mode "both").
class _PreviewSwitch extends StatelessWidget {
  const _PreviewSwitch({required this.value, required this.onChanged});
  final String value;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    Widget seg(String v, AppIconData icon, String label) {
      final on = v == value;
      return Semantics(
        button: true,
        selected: on,
        label: label,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => onChanged(v),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(color: on ? RiftColors.accentSoft : null, borderRadius: BorderRadius.circular(8)),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              AppIcon(icon, size: 15, color: on ? RiftColors.accentText : RiftColors.textDim),
              const SizedBox(width: 5),
              Text(label, style: TextStyle(fontSize: 13, fontWeight: on ? FontWeight.w600 : FontWeight.w500, color: on ? RiftColors.accentText : RiftColors.textDim)),
            ]),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(color: RiftColors.panel, borderRadius: BorderRadius.circular(11), border: Border.all(color: RiftColors.border)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        seg('device', AppIcons.smartphone, 'Device'),
        seg('browser', AppIcons.globe, 'Web'),
      ]),
    );
  }
}

/// Stops the reply being read aloud. Only in the app bar while one is playing, so it stays one tap away.
class _StopReadingButton extends StatelessWidget {
  const _StopReadingButton();

  @override
  Widget build(BuildContext context) {
    final s = SpeechService.instance;
    return ListenableBuilder(
      listenable: s,
      builder: (context, _) => s.speaking
          ? IconButton(tooltip: 'Stop reading', icon: const AppIcon(AppIcons.stopCircle), onPressed: s.stop)
          : const SizedBox.shrink(),
    );
  }
}

/// Shown in place of the chat when the computer has no Claude Code (or isn't signed in).
class _NoClaude extends StatelessWidget {
  const _NoClaude();

  @override
  Widget build(BuildContext context) {
    final missing = Host.claudeProblem == 'missing';
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const AppIcon(AppIcons.message, size: 40, color: RiftColors.textDim),
            const SizedBox(height: 16),
            Text(
              missing ? 'Claude Code isn\'t set up on your ${Host.word}' : 'Claude Code isn\'t signed in on your ${Host.word}',
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            Text(
              missing
                  ? 'To chat with Claude, install Claude Code on your ${Host.word} and sign in with your Claude subscription. The Rift desktop app has the steps under Setup › Claude Code.'
                  : 'Run `claude` on your ${Host.word} and sign in with /login using your Claude subscription.',
              textAlign: TextAlign.center,
              style: const TextStyle(color: RiftColors.textDim, height: 1.5),
            ),
            const SizedBox(height: 8),
            const Text(
              'Devices, previews and changes work without it.',
              textAlign: TextAlign.center,
              style: TextStyle(color: RiftColors.textDim, height: 1.5),
            ),
          ],
        ),
      ),
    );
  }
}
