import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../core/models.dart';
import '../../core/rpc_client.dart';

enum ItemKind { user, assistant, tool, permission, question, result, changes, error }

class ChatItem {
  ChatItem(this.kind, {this.id, this.text = '', this.data = const {}});
  final ItemKind kind;
  final String? id;
  String text;
  Map<String, dynamic> data;
  // tool
  String? output;
  bool isError = false;
  bool done = false;
  // permission/question
  String? resolution;
  bool streaming = false;
}

/// Turns the session's event stream (history + live) into chat items.
class ChatController extends ChangeNotifier {
  ChatController(this.client, this.sessionId);

  final RiftClient client;
  final String sessionId;
  final items = <ChatItem>[];
  final _byId = <String, ChatItem>{};
  ChatItem? _streaming;
  String state = 'idle';
  String? model;
  List<String> slashCommands = const [];
  int? _oldestSeq;
  bool hasMore = true;
  bool loading = false;
  StreamSubscription<RiftEvent>? _sub;
  final _seen = <int>{};

  Future<void> start() async {
    _sub = client.events.where((e) => e.sessionId == sessionId).listen((e) {
      _apply(e);
      notifyListeners();
    });
    await _loadTranscript();
    try {
      final s = await client.call('session.open', {'id': sessionId}) as Map;
      state = s['state'] as String? ?? state;
      for (final p in (s['pending'] as List? ?? [])) {
        final m = Map<String, dynamic>.from(p as Map);
        _apply(RiftEvent(seq: 0, ts: 0, type: m['type'] as String, sessionId: sessionId, data: m));
      }
      notifyListeners();
    } catch (_) {}
  }

  /// The conversation so far comes from Claude Code's own transcript, so turns typed in VS Code or
  /// the terminal for this session show up too. Falls back to Rift's event log for brand-new ones.
  Future<void> _loadTranscript() async {
    loading = true;
    notifyListeners();
    try {
      final r = await client.call('session.transcript', {'id': sessionId}) as List;
      if (r.isEmpty) {
        loading = false;
        await loadMore();
        return;
      }
      for (final raw in r) {
        final m = Map<String, dynamic>.from(raw as Map);
        switch (m['kind']) {
          case 'user':
            items.add(ChatItem(ItemKind.user, text: m['text'] as String? ?? ''));
          case 'assistant':
            items.add(ChatItem(ItemKind.assistant, text: m['text'] as String? ?? ''));
          case 'tool':
            final it = ChatItem(ItemKind.tool, id: m['id'] as String?, text: m['name'] as String? ?? 'tool', data: _map(m['input']))
              ..output = m['output'] as String?
              ..isError = m['isError'] == true
              ..done = true;
            _add(it);
        }
      }
      hasMore = false;
    } catch (_) {
      loading = false;
      return loadMore();
    } finally {
      loading = false;
      notifyListeners();
    }
  }

  Future<void> loadMore() async {
    if (loading || !hasMore) return;
    loading = true;
    notifyListeners();
    try {
      final r = await client.call('session.history', {'id': sessionId, 'beforeSeq': ?_oldestSeq, 'limit': 300}) as List;
      final evs = r.map((e) => RiftEvent.fromJson(Map<String, dynamic>.from(e as Map))).toList();
      hasMore = evs.length >= 300;
      if (evs.isNotEmpty) _oldestSeq = evs.first.seq;
      // Rebuild: older history goes in front of what we have.
      final current = List<ChatItem>.from(items);
      items.clear();
      _byId.clear();
      for (final e in evs) {
        _apply(e);
      }
      for (final it in current) {
        if (it.id == null || !_byId.containsKey(it.id)) items.add(it);
        if (it.id != null) _byId[it.id!] = it;
      }
    } catch (_) {
      hasMore = false;
    } finally {
      loading = false;
      notifyListeners();
    }
  }

  void _apply(RiftEvent e) {
    if (e.seq > 0 && !_seen.add(e.seq)) return; // replay dedupe
    final d = e.map;
    switch (e.type) {
      case 'session.state':
        state = d['state'] as String? ?? state;
      case 'session.init':
        model = d['model'] as String?;
        slashCommands = ((d['slashCommands'] as List?) ?? []).cast<String>();
      case 'user.message':
        items.add(ChatItem(ItemKind.user, text: d['text'] as String? ?? ''));
      case 'assistant.delta':
        if (_streaming == null) {
          _streaming = ChatItem(ItemKind.assistant)..streaming = true;
          items.add(_streaming!);
        }
        _streaming!.text += d['text'] as String? ?? '';
      case 'assistant.message':
        if (d['subagent'] == true) return;
        final text = d['text'] as String? ?? '';
        if (_streaming != null) {
          _streaming!
            ..text = text
            ..streaming = false;
          _streaming = null;
        } else {
          items.add(ChatItem(ItemKind.assistant, text: text));
        }
      case 'tool.start':
        if (d['subagent'] == true) return;
        _streaming = null;
        final it = ChatItem(ItemKind.tool, id: d['id'] as String?, text: d['name'] as String? ?? 'tool', data: _map(d['input']));
        _add(it);
      case 'tool.result':
        final it = _byId[d['id']];
        if (it != null) {
          it.output = d['output'] as String?;
          it.isError = d['isError'] == true;
          it.done = true;
        }
      case 'permission.request':
        _add(ChatItem(ItemKind.permission, id: d['id'] as String?, text: d['toolName'] as String? ?? '', data: d));
      case 'question.request':
        _add(ChatItem(ItemKind.question, id: d['id'] as String?, data: d));
      case 'permission.resolved':
        _byId[d['id']]?.resolution ??= d['behavior'] as String?;
      case 'turn.result':
        _streaming = null;
        items.add(ChatItem(ItemKind.result, data: d));
      case 'turn.changes':
        final files = (d['files'] as List?) ?? [];
        if (files.isNotEmpty) items.add(ChatItem(ItemKind.changes, data: d));
      case 'session.error':
        items.add(ChatItem(ItemKind.error, text: d['message'] as String? ?? 'Error'));
    }
  }

  void _add(ChatItem it) {
    if (it.id != null) {
      if (_byId.containsKey(it.id)) return;
      _byId[it.id!] = it;
    }
    items.add(it);
  }

  static Map<String, dynamic> _map(dynamic v) => v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};

  bool get busy => state == 'running' || state == 'waiting' || state == 'starting';

  Future<void> send(String text) => client.call('session.send', {'id': sessionId, 'text': text});

  Future<void> interrupt() => client.call('session.interrupt', {'id': sessionId});

  Future<void> respond(ChatItem it, String decision, {String? message}) async {
    await client.call('permission.respond', {'sessionId': sessionId, 'id': it.id, 'decision': decision, 'message': ?message});
    it.resolution = decision == 'deny' ? 'deny' : 'allow';
    notifyListeners();
  }

  Future<void> answer(ChatItem it, Map<String, String> answers) async {
    await client.call('question.answer', {'sessionId': sessionId, 'id': it.id, 'answers': answers});
    it.resolution = 'allow';
    it.data = {...it.data, 'answers': answers};
    notifyListeners();
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }
}
