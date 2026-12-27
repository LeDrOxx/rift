import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/errors.dart';
import '../../core/host.dart';
import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/rpc_client.dart';
import '../../core/skeleton.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import 'chat_controller.dart';
import 'chat_tab.dart';
import 'usage_gauge.dart';
import '../../core/app_icons.dart';

/// "2m ago" style age for session lists.
String agoLabel(int ms) {
  final d = DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(ms));
  if (d.inMinutes < 1) return 'just now';
  if (d.inHours < 1) return '${d.inMinutes}m ago';
  if (d.inDays < 1) return '${d.inHours}h ago';
  return '${d.inDays}d ago';
}

/// Chat with Claude on the computer without a project: it runs in the home folder. The same chat
/// as a project's, minus files/changes (there is no project to show).
class GeneralChatScreen extends ConsumerStatefulWidget {
  const GeneralChatScreen({super.key, this.sessionId, this.firstMessage, this.fresh = false});
  final String? sessionId;
  /// Sent as soon as the chat is open (typed in the home screen's prompt bar).
  final String? firstMessage;
  /// Start a new chat instead of continuing the last one.
  final bool fresh;
  @override
  ConsumerState<GeneralChatScreen> createState() => _GeneralChatScreenState();
}

class _GeneralChatScreenState extends ConsumerState<GeneralChatScreen> {
  ChatController? _chat;
  String? _error;
  bool _sentFirst = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _open(sessionId: widget.sessionId, fresh: widget.fresh || widget.firstMessage != null));
  }

  @override
  void dispose() {
    _chat?.dispose();
    super.dispose();
  }

  Future<void> _open({String? sessionId, String? resumeSdkId, bool fresh = false}) async {
    final c = ref.read(clientProvider);
    final home = Host.home;
    if (c == null || !c.connected) return;
    if (home == null) {
      setState(() => _error = 'Update Rift on your ${Host.word} to chat without a project.');
      return;
    }
    try {
      final Map s;
      if (fresh || resumeSdkId != null) {
        s = await c.call('session.start', {'project': home, 'resumeSdkId': ?resumeSdkId}) as Map;
      } else if (sessionId != null) {
        s = await c.call('session.open', {'id': sessionId}) as Map;
      } else {
        s = await c.call('session.resumeLast', {'project': home}) as Map;
      }
      _chat?.dispose();
      final chat = ChatController(c, s['id'] as String, project: home);
      _chat = chat;
      setState(() => _error = null);
      await chat.start();
      chat.speechActive = true;
      final first = widget.firstMessage?.trim();
      if (!_sentFirst && first != null && first.isNotEmpty) {
        _sentFirst = true;
        await chat.send(first);
      }
      if (mounted) setState(() {});
    } catch (e) {
      if (mounted) setState(() => _error = friendlyError(e));
    }
  }

  Future<void> _history() async {
    final c = ref.read(clientProvider)!;
    final home = Host.home;
    if (home == null) return;
    final List r;
    try {
      r = await c.call('session.list', {'project': home}) as List;
    } catch (e) {
      if (mounted) showError(context, e);
      return;
    }
    final list = r.map((e) => SessionSummary.fromJson(Map<String, dynamic>.from(e as Map))).toList();
    if (!mounted) return;
    final picked = await showModalBottomSheet<Object>(
      context: context,
      backgroundColor: RiftColors.sidebar,
      isScrollControlled: true,
      builder: (c) => FractionallySizedBox(
        heightFactor: 0.7,
        child: ListView(children: [
          ListTile(leading: const AppIcon(AppIcons.plus, color: RiftColors.accentText), title: const Text('New chat', style: TextStyle(color: RiftColors.accentText)), onTap: () => Navigator.pop(c, 'new')),
          const Divider(),
          if (list.isEmpty) const Padding(padding: EdgeInsets.all(16), child: Text('No chats yet.', style: TextStyle(color: RiftColors.textDim))),
          for (final s in list)
            ListTile(
              leading: AppIcon(s.origin == 'desk' ? AppIcons.monitor : AppIcons.message, size: 20, color: s.id == _chat?.sessionId ? RiftColors.accentText : RiftColors.textDim),
              title: Text(s.title ?? 'Untitled', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: s.id == _chat?.sessionId ? FontWeight.w600 : null)),
              subtitle: Text('${agoLabel(s.updatedAt)}${s.state == 'running' || s.state == 'waiting' ? ' · running' : ''}', style: const TextStyle(fontSize: 12, color: RiftColors.textDim)),
              trailing: s.state == 'running' || s.state == 'waiting' ? const AppIcon(AppIcons.dot, size: 8, color: RiftColors.accentText) : null,
              onTap: () => Navigator.pop(c, s),
            ),
        ]),
      ),
    );
    if (!mounted || picked == null) return;
    if (picked == 'new') return _open(fresh: true);
    if (picked is! SessionSummary) return;
    picked.origin == 'desk' ? await _open(resumeSdkId: picked.sdkSessionId) : await _open(sessionId: picked.id);
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(connStateProvider, (prev, next) {
      if (next == ConnState.connected && _chat == null) _open(sessionId: widget.sessionId);
    });
    final chat = _chat;
    return Scaffold(
      appBar: AppBar(
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Ask Claude', style: TextStyle(fontSize: 16)),
          Text('On your ${Host.word} · home folder', style: const TextStyle(fontSize: 11, color: RiftColors.textDim)),
        ]),
        actions: [
          const UsageGauge(),
          IconButton(tooltip: 'Chats', icon: const AppIcon(AppIcons.history), onPressed: chat == null ? null : _history),
          IconButton(
            tooltip: 'New chat',
            icon: const AppIcon(AppIcons.messagePlus),
            onPressed: chat == null
                ? null
                : () async {
                    if (chat.busy && !await confirm(context, 'Start a new chat?', 'Claude is still working in this one. It keeps running on your ${Host.word}.')) return;
                    await _open(fresh: true);
                  },
          ),
        ],
      ),
      body: Column(children: [
        const ConnectionBanner(),
        const QuotaBanner(),
        if (_error != null) Padding(padding: const EdgeInsets.all(16), child: Text(_error!, style: const TextStyle(color: RiftColors.error))),
        Expanded(
          child: chat == null
              ? (_error == null ? const SkeletonChat() : const SizedBox())
              : ChatTab(key: ValueKey(chat.sessionId), controller: chat, onShowTurnChanges: (_, _) {}),
        ),
      ]),
    );
  }
}
