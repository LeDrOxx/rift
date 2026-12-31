import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../core/models.dart';
import '../../core/pip.dart';
import '../../core/rpc_client.dart';
import '../../core/speech.dart';
import '../../core/host.dart';
import 'edit_diff.dart';

enum ItemKind { user, assistant, tool, permission, question, result, changes, error }

/// Tools that start a subagent.
bool isSubagentTool(String name) => name == 'Agent' || name == 'Task';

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
  /// File-editing tools: what changed (from the input first, then Claude Code's real patch).
  FilePatch? patch;
  /// Bash: files the command changed (`tool.files`), and how many more weren't sent.
  List<FilePatch> files = const [];
  int moreFiles = 0;
  /// Images the tool returned (a screenshot, an image file Claude read), as attachment refs.
  List images = const [];
  /// Task/Agent: the subagent's own tool calls, live only.
  final children = <ChatItem>[];
  /// When this item arrived live (for a subagent's elapsed time); `endedAt` when its result came.
  final DateTime startedAt = DateTime.now();
  DateTime? endedAt;
  // permission/question
  String? resolution;
  bool streaming = false;

  /// Arrived live and not shown yet, so it animates in (once).
  bool fresh = false;
  bool takeFresh() {
    final f = fresh && DateTime.now().difference(startedAt) < const Duration(seconds: 3);
    fresh = false;
    return f;
  }
}

/// A model Claude Code offers (from `session.models`).
class ModelOption {
  ModelOption.fromJson(Map<String, dynamic> j)
      : value = j['value'] as String,
        resolved = j['resolvedModel'] as String?,
        name = j['displayName'] as String? ?? j['value'] as String,
        description = j['description'] as String? ?? '',
        efforts = ((j['supportedEffortLevels'] as List?) ?? const []).cast<String>();
  final String value;
  final String? resolved;
  final String name;
  final String description;
  final List<String> efforts;
}

/// A file or folder attached to the next prompt (`@path`, optionally a line range).
class Attachment {
  const Attachment(this.path, {this.dir = false, this.startLine, this.endLine});
  final String path;
  final bool dir;
  final int? startLine;
  final int? endLine;
  String get name => baseName(path);
  String get label => startLine == null ? name : '$name:$startLine${endLine != null && endLine != startLine ? '-$endLine' : ''}';
  Map<String, dynamic> toJson() => {'path': path, 'startLine': ?startLine, 'endLine': ?endLine};
  @override
  bool operator ==(Object other) => other is Attachment && other.path == path && other.startLine == startLine && other.endLine == endLine;
  @override
  int get hashCode => Object.hash(path, startLine, endLine);
}

/// A file from the phone itself (photo, camera shot, Files pick or clipboard paste), sent inline.
class Upload {
  Upload(this.name, this.mediaType, this.bytes);
  final String name;
  final String mediaType;
  final Uint8List bytes;
  bool get isImage => imageTypes.contains(mediaType);
  static const imageTypes = {'image/png', 'image/jpeg', 'image/gif', 'image/webp'};
  Map<String, dynamic> toJson() => {'name': name, 'mediaType': mediaType, 'data': base64Encode(bytes)};
}

/// The attachment fields of a user message (live `user.message` or a transcript item).
Map<String, dynamic> userAttachments(Map m) => {'files': ?m['files'], 'uploads': ?m['uploads'], 'images': ?m['images'], 'attachments': ?m['attachments']};

class SlashCommand {
  const SlashCommand(this.name, {this.description = '', this.argumentHint = ''});
  SlashCommand.fromJson(Map<String, dynamic> j)
    : name = j['name'] as String,
      description = j['description'] as String? ?? '',
      argumentHint = j['argumentHint'] as String? ?? '';
  final String name;
  final String description;
  final String argumentHint;
}

const permissionModes = ['default', 'acceptEdits', 'auto', 'plan'];
String modeLabel(String m) => switch (m) { 'acceptEdits' => 'Edit automatically', 'auto' => 'Auto mode', 'plan' => 'Plan mode', _ => 'Ask before edits' };
String effortLabel(String? e) => switch (e) { null => 'Auto', 'xhigh' => 'Extra high', 'max' => 'Max', _ => '${e[0].toUpperCase()}${e.substring(1)}' };

/// Turns the session's event stream (history + live) into chat items.
class ChatController extends ChangeNotifier {
  ChatController(this.client, this.sessionId, {required this.project});

  final RiftClient client;
  final String sessionId;
  final String project;

  // composer settings (model / effort / mode pickers)
  String? pickedModel;
  String? activeModel;
  String? effort;
  String permissionMode = 'auto';
  List<ModelOption> models = const [];
  final items = <ChatItem>[];
  final _byId = <String, ChatItem>{};
  /// Subagent steps by id, so their results find them.
  final _childById = <String, ChatItem>{};
  /// File name → project path, from this session's tool calls (resolves bare names in replies).
  final _paths = <String, String>{};

  String? knownPath(String name) => _paths[name];

  /// A free chat in the computer's home folder rather than a project.
  bool get general => Host.home != null && project == Host.home;

  /// Project files can be searched and attached (not in a free chat: home is too big and private).
  bool get filesAllowed => !general;

  void _notePath(Object? p) {
    if (p is! String || p.isEmpty) return;
    var rel = p;
    final root = project.endsWith('/') ? project : '$project/';
    if (rel.startsWith(root)) rel = rel.substring(root.length);
    _paths[baseName(rel)] = rel;
  }

  void _noteTool(ChatItem it) {
    _notePath(it.data['file_path'] ?? it.data['notebook_path']);
    if (it.patch != null) _notePath(it.patch!.path);
  }
  ChatItem? _streaming;
  String state = 'idle';

  /// When the current work started; null when idle, or when it was already going on when we joined.
  DateTime? busySince;
  String? model;
  List<String> slashCommands = const [];
  int? _oldestSeq;
  bool hasMore = true;
  bool loading = false;
  StreamSubscription<RiftEvent>? _sub;
  final _seen = <int>{};

  /// Bytes of images and files sent with prompts, by ref; the most recent few are kept.
  final _blobs = <String, Future<Uint8List>>{};
  static const _maxBlobs = 40;

  Future<Uint8List> attachmentBytes(String ref) {
    final hit = _blobs.remove(ref);
    final f = hit ?? client.call('session.attachment', {'id': sessionId, 'ref': ref}).then((r) => base64Decode((r as Map)['data'] as String));
    _blobs[ref] = f;
    // A failed fetch isn't cached, so reopening retries.
    f.catchError((Object _) {
      if (identical(_blobs[ref], f)) _blobs.remove(ref);
      return Uint8List(0);
    });
    while (_blobs.length > _maxBlobs) {
      _blobs.remove(_blobs.keys.first);
    }
    return f;
  }

  /// Opens a chat with one request: `session.open`, `session.resumeLast` or `session.start`, whose
  /// reply brings the newest messages along. The chat can show right away; older ones follow.
  static Future<ChatController> open(RiftClient client, String method, Map<String, dynamic> params, {required String project}) async {
    // Listening starts before the request, so nothing Claude does meanwhile is lost.
    ChatController? chat;
    final early = <RiftEvent>[];
    final sub = client.events.listen((e) {
      final c = chat;
      c == null ? early.add(e) : c._onEvent(e);
    });
    try {
      final s = await client.call(method, {...params, 'transcript': _firstPage}) as Map;
      final c = ChatController(client, s['id'] as String, project: s['project'] as String? ?? project).._sub = sub;
      chat = c;
      client.watchSession(c.sessionId);
      c._begin(s, early.where((e) => e.sessionId == c.sessionId).toList());
      return c;
    } catch (_) {
      unawaited(sub.cancel());
      rethrow;
    }
  }

  /// Items sent with the opening reply: a few screens' worth.
  static const _firstPage = 40;

  /// Done once the chat knows its history (or that it has none).
  late final Future<void> ready;

  void _begin(Map opened, List<RiftEvent> early) {
    final page = opened['transcript'];
    if (page is Map && (page['items'] as List).isNotEmpty) {
      for (final raw in page['items'] as List) {
        _append(_transcriptItem(Map<String, dynamic>.from(raw as Map)));
      }
      final start = (page['start'] as num?)?.toInt() ?? 0;
      _olderBefore = start > 0 ? start : null;
      hasMore = start > 0;
      _applyEarly(early);
      _applyOpen(opened);
      ready = Future.value();
      unawaited(loadMore());
    } else {
      // A new chat, or an older agent that doesn't send the page along.
      _applyEarly(early);
      _applyOpen(opened);
      ready = page is Map ? loadMore() : _loadTranscript();
    }
    _wasConnected = client.connected;
    client.addListener(_onConnChanged);
    // Display names for the composer's model chip (best effort; the label falls back to prettyModel).
    unawaited(loadModels().catchError((Object _) {}));
  }

  /// Events that arrived while the chat was opening. The transcript may already have their messages.
  void _applyEarly(List<RiftEvent> early) {
    final recent = items.length > 10 ? items.sublist(items.length - 10) : List.of(items);
    for (final e in early) {
      final kind = switch (e.type) { 'user.message' => ItemKind.user, 'assistant.message' => ItemKind.assistant, _ => null };
      if (kind != null && recent.any((it) => it.kind == kind && it.text.trim() == (e.map['text'] as String? ?? '').trim())) {
        if (e.seq > 0) _seen.add(e.seq);
        // Drop the partial copy that streamed in just before.
        if (kind == ItemKind.assistant && _streaming != null) {
          items.remove(_streaming);
          _streaming = null;
        }
        continue;
      }
      _apply(e);
    }
  }

  void _onEvent(RiftEvent e) {
    if (e.sessionId != sessionId) return;
    final dup = e.seq > 0 && _seen.contains(e.seq);
    final before = items.length;
    _apply(e);
    // Events replayed after a reconnect are old: they appear without animation.
    if (e.ts <= 0 || DateTime.now().millisecondsSinceEpoch - e.ts < _speakMaxAgeMs) {
      for (final it in items.skip(before)) {
        it.fresh = true;
      }
    }
    if (!dup) _maybeSpeak(e);
    notifyListeners();
  }

  bool _wasConnected = false;

  /// `session.state` is transient, so a phone that was asleep or offline when the turn ended never
  /// hears `idle`. On every reconnect (after the missed durable events replay) read the live state
  /// again, so the chat doesn't stay stuck on "working".
  void _onConnChanged() {
    final now = client.connected;
    if (now && !_wasConnected) {
      unawaited(_resync());
      if (_olderBefore != null) unawaited(loadMore());
    }
    _wasConnected = now;
  }

  Future<void> _resync() async {
    try {
      _applyOpen(await client.call('session.open', {'id': sessionId}) as Map);
    } catch (_) {}
  }

  /// Applies a `session.open` reply: live state, composer settings and pending prompts.
  void _applyOpen(Map s) {
    state = s['state'] as String? ?? state;
    if (!busy) busySince = null;
    if (s['settings'] is Map) _applySettings(Map<String, dynamic>.from(s['settings'] as Map));
    for (final p in (s['pending'] as List? ?? [])) {
      final m = Map<String, dynamic>.from(p as Map);
      _apply(RiftEvent(seq: 0, ts: 0, type: m['type'] as String, sessionId: sessionId, data: m));
    }
    if (!busy && _streaming != null) {
      // The final message was missed while away: keep what streamed in, but stop the cursor.
      _streaming!.streaming = false;
      _streaming = null;
    }
    notifyListeners();
  }

  /// The conversation so far comes from Claude Code's own transcript, so turns typed in VS Code or
  /// the terminal for this session show up too. Falls back to Rift's event log for brand-new ones.
  /// True while this chat is the one on screen; only then are replies read aloud.
  bool get speechActive => _speechActive;
  bool _speechActive = false;
  bool _disposed = false;
  set speechActive(bool v) {
    if (v == _speechActive || (v && _disposed)) return;
    _speechActive = v;
    // The floating window follows the chat on screen too.
    v ? PipService.instance.attach(this) : PipService.instance.detach(this);
    if (!v) unawaited(SpeechService.instance.stop());
  }

  /// Speaks Claude's prose replies as they arrive live. Transcript and history loads never come
  /// through here, and the age check keeps the replay after a reconnect silent.
  void _maybeSpeak(RiftEvent e) {
    if (!_speechActive || PipService.instance.active || e.type != 'assistant.message') return;
    final d = e.map;
    if (d['subagent'] == true) return;
    final age = DateTime.now().millisecondsSinceEpoch - e.ts;
    if (e.ts <= 0 || age > _speakMaxAgeMs) return;
    SpeechService.instance.say(d['text'] as String? ?? '');
  }

  static const _speakMaxAgeMs = 60000;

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
        _append(_transcriptItem(Map<String, dynamic>.from(raw as Map)));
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

  static ChatItem? _transcriptItem(Map<String, dynamic> m) => switch (m['kind']) {
        'user' => ChatItem(ItemKind.user, text: m['text'] as String? ?? '', data: userAttachments(m)),
        'assistant' => ChatItem(ItemKind.assistant, text: m['text'] as String? ?? ''),
        'tool' => ChatItem(ItemKind.tool, id: m['id'] as String?, text: m['name'] as String? ?? 'tool', data: _map(m['input']))
          ..output = m['output'] as String?
          ..isError = m['isError'] == true
          ..patch = FilePatch.tryParse(m['patch'])
          ..files = [for (final f in (m['changed'] as List? ?? const [])) ?FilePatch.tryParse(f)]
          ..moreFiles = (m['more'] as num?)?.toInt() ?? 0
          ..images = m['attachments'] as List? ?? const []
          ..done = true,
        _ => null,
      };

  void _append(ChatItem? it) {
    if (it == null) return;
    _noteFiles(it);
    _add(it);
  }

  void _noteFiles(ChatItem it) {
    if (it.kind != ItemKind.tool) return;
    for (final f in it.files) {
      _notePath(f.path);
    }
    _noteTool(it);
  }

  /// Where the loaded part of the transcript starts, while its older part isn't loaded yet.
  int? _olderBefore;

  /// Puts the older part of the transcript in front of what's shown.
  Future<void> _loadOlder(int before) async {
    loading = true;
    notifyListeners();
    try {
      final r = await client.call('session.transcript', {'id': sessionId, 'before': before}) as List;
      if (_disposed) return;
      final older = <ChatItem>[];
      // Names seen in newer messages win over older ones.
      final newer = Map.of(_paths);
      for (final raw in r) {
        final it = _transcriptItem(Map<String, dynamic>.from(raw as Map));
        if (it == null || (it.id != null && _byId.containsKey(it.id))) continue;
        if (it.id != null) _byId[it.id!] = it;
        _noteFiles(it);
        older.add(it);
      }
      _paths.addAll(newer);
      items.insertAll(0, older);
      _olderBefore = null;
      hasMore = false;
    } catch (_) {
      // Tried again when scrolling up, or after a reconnect.
    } finally {
      loading = false;
      notifyListeners();
    }
  }

  Future<void> loadMore() async {
    if (loading || !hasMore) return;
    final before = _olderBefore;
    if (before != null) return _loadOlder(before);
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
        final wasBusy = busy;
        state = d['state'] as String? ?? state;
        if (!busy) {
          busySince = null;
        } else if (!wasBusy) {
          busySince = DateTime.now();
        }
      case 'session.init':
        model = d['model'] as String?;
        slashCommands = ((d['slashCommands'] as List?) ?? []).cast<String>();
      case 'user.message':
        items.add(ChatItem(ItemKind.user, text: d['text'] as String? ?? '', data: userAttachments(d)));
      case 'session.settings':
        _applySettings(d);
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
        final it = ChatItem(ItemKind.tool, id: d['id'] as String?, text: d['name'] as String? ?? 'tool', data: _map(d['input']))..patch = FilePatch.tryParse(d['patch']);
        if (d['subagent'] == true) {
          // A subagent's step: shown under its Task/Agent row (dropped if that row isn't here).
          final parent = _byId[d['parentId']];
          if (parent == null || it.id == null || _childById.containsKey(it.id)) return;
          _childById[it.id!] = it;
          parent.children.add(it);
          if (d['model'] is String) parent.data['_runModel'] = d['model'];
          _noteTool(it);
          return;
        }
        _streaming = null;
        _noteTool(it);
        _add(it);
      case 'tool.result':
        final it = _byId[d['id']] ?? _childById[d['id']];
        if (it != null) {
          it.output = d['output'] as String?;
          it.isError = d['isError'] == true;
          it.images = d['attachments'] as List? ?? const [];
          it.done = true;
          it.endedAt = DateTime.now();
          final p = FilePatch.tryParse(d['patch']);
          if (p != null) {
            it.patch = p;
            _noteTool(it);
          }
        }
      case 'tool.files':
        final it = _byId[d['id']] ?? _childById[d['id']];
        if (it != null) {
          it.files = [for (final f in (d['files'] as List? ?? const [])) ?FilePatch.tryParse(f)];
          it.moreFiles = (d['more'] as num?)?.toInt() ?? 0;
          for (final f in it.files) {
            _notePath(f.path);
          }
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

  /// Task/Agent calls since the user's last message: the current turn's subagents.
  List<ChatItem> get subagents {
    final out = <ChatItem>[];
    for (var i = items.length - 1; i >= 0; i--) {
      final it = items[i];
      if (it.kind == ItemKind.user) break;
      if (it.kind == ItemKind.tool && isSubagentTool(it.text)) out.add(it);
    }
    return out.reversed.toList();
  }

  int get runningSubagents => subagents.where((s) => !s.done).length;

  void _add(ChatItem it) {
    if (it.id != null) {
      if (_byId.containsKey(it.id)) return;
      _byId[it.id!] = it;
    }
    items.add(it);
  }

  static Map<String, dynamic> _map(dynamic v) => v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};

  bool get busy => state == 'running' || state == 'waiting' || state == 'starting';

  void _applySettings(Map<String, dynamic> d) {
    pickedModel = d['model'] as String?;
    activeModel = d['activeModel'] as String? ?? activeModel;
    effort = d['effort'] as String?;
    permissionMode = d['permissionMode'] as String? ?? permissionMode;
  }

  /// The picker row for the current model: exact alias first, else the row resolving to the running id.
  ModelOption? get currentModel {
    final want = pickedModel ?? 'default';
    for (final m in models) {
      if (m.value == want) return m;
    }
    for (final m in models) {
      if (activeModel != null && m.resolved == activeModel) return m;
    }
    return null;
  }

  String get modelLabel => currentModel?.name.replaceAll(' (recommended)', '') ?? prettyModel(pickedModel ?? activeModel);

  Future<void> loadModels() async {
    if (models.isNotEmpty) return;
    final r = await client.call('session.models', {'id': sessionId}) as List;
    models = r.map((e) => ModelOption.fromJson(Map<String, dynamic>.from(e as Map))).toList();
    notifyListeners();
  }

  Future<void> configure({String? model, String? effort, bool clearEffort = false, String? mode}) async {
    final r = await client.call('session.configure', {
      'id': sessionId,
      'model': ?model,
      if (effort != null || clearEffort) 'effort': effort,
      'permissionMode': ?mode,
    }) as Map;
    _applySettings(Map<String, dynamic>.from(r));
    notifyListeners();
  }

  /// Cycles Ask → Edit automatically → Plan, like Shift+Tab in Claude Code.
  Future<void> cycleMode() => configure(mode: permissionModes[(permissionModes.indexOf(permissionMode) + 1) % permissionModes.length]);

  /// Slash commands from Claude Code (built-ins, skills, plugins), loaded once per session.
  List<SlashCommand> commands = const [];
  Future<List<SlashCommand>>? _commandsLoad;

  Future<List<SlashCommand>> loadCommands() => _commandsLoad ??= () async {
    try {
      final r = await client.call('session.commands', {'id': sessionId}) as List;
      commands = r.map((e) => SlashCommand.fromJson(Map<String, dynamic>.from(e as Map))).toList();
    } catch (_) {
      _commandsLoad = null; // retry next time; meanwhile use the names from session.init
      commands = [for (final n in slashCommands) SlashCommand(n)];
    }
    notifyListeners();
    return commands;
  }();

  /// Prefix matches first (also on the part after a plugin's `name:`), then substring matches.
  List<SlashCommand> matchCommands(String query, {int limit = 60}) {
    final q = query.toLowerCase();
    final starts = commands.where((c) => c.name.toLowerCase().startsWith(q) || c.name.toLowerCase().split(':').last.startsWith(q)).toList();
    final contains = commands.where((c) => !starts.contains(c) && c.name.toLowerCase().contains(q));
    return [...starts, ...contains].take(limit).toList();
  }

  Future<List<Attachment>> searchFiles(String query) async {
    final r = await client.call('fs.search', {'project': project, 'query': query, 'limit': 30}) as List;
    return r.map((e) => Attachment((e as Map)['path'] as String, dir: e['dir'] == true)).toList();
  }

  Future<void> send(String text, {List<Attachment> files = const [], List<Upload> uploads = const []}) {
    unawaited(SpeechService.instance.stop());
    final images = uploads.where((u) => u.isImage).toList();
    final others = uploads.where((u) => !u.isImage).toList();
    return client.call('session.send', {
      'id': sessionId,
      'text': text,
      if (files.isNotEmpty) 'files': files.map((f) => f.toJson()).toList(),
      if (images.isNotEmpty) 'images': images.map((u) => u.toJson()).toList(),
      if (others.isNotEmpty) 'uploads': others.map((u) => u.toJson()).toList(),
    });
  }

  Future<void> interrupt() {
    unawaited(SpeechService.instance.stop());
    return client.call('session.interrupt', {'id': sessionId});
  }

  /// `mode` (plans) is the permission mode Claude continues in after approval. [outcome] is what
  /// the card shows once decided ("Approved · Auto mode", "Feedback sent"…).
  Future<void> respond(ChatItem it, String decision, {String? message, String? mode, String? outcome}) async {
    await client.call('permission.respond', {'sessionId': sessionId, 'id': it.id, 'decision': decision, 'message': ?message, 'mode': ?mode});
    it.resolution = decision == 'deny' ? 'deny' : 'allow';
    if (outcome != null) it.data = {...it.data, 'outcome': outcome};
    notifyListeners();
  }

  Future<void> answer(ChatItem it, Map<String, String> answers) async {
    await client.call('question.answer', {'sessionId': sessionId, 'id': it.id, 'answers': answers});
    it.resolution = 'allow';
    it.data = {...it.data, 'answers': answers};
    // The AskUserQuestion row shows the answers from here on (and after reopening, from its
    // result), so the card itself can step aside instead of repeating them.
    final row = _openQuestionRow();
    if (row != null) row.data = {...row.data, 'answers': answers};
    notifyListeners();
  }

  /// Skips a question: Claude continues with its best judgment.
  Future<void> declineQuestion(ChatItem it) async {
    await client.call('question.decline', {'sessionId': sessionId, 'id': it.id});
    it.resolution = 'deny';
    notifyListeners();
  }

  /// The newest AskUserQuestion tool row still waiting for its result.
  ChatItem? _openQuestionRow() {
    for (final i in items.reversed) {
      if (i.kind == ItemKind.tool && i.text == 'AskUserQuestion' && !i.done) return i;
    }
    return null;
  }

  /// True when the chat has an AskUserQuestion row, which shows the answers itself.
  bool get hasQuestionRow => items.any((i) => i.kind == ItemKind.tool && i.text == 'AskUserQuestion');

  /// Replies can still arrive after the chat was closed.
  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    speechActive = false;
    _disposed = true;
    PipService.instance.detach(this, gone: true);
    client.removeListener(_onConnChanged);
    if (_sub != null) client.unwatchSession(sessionId);
    _sub?.cancel();
    super.dispose();
  }
}

/// `claude-opus-5-5` → `Opus 5.5`, `sonnet[1m]` → `Sonnet (1M)`; used until the model list loads.
String prettyModel(String? id) {
  if (id == null || id.isEmpty) return 'Default';
  final m = RegExp(r'^(?:claude-)?([a-z]+)(?:-(\d+(?:-\d{1,2})*))?(?:-\d{8})?(\[1m\])?$', caseSensitive: false).firstMatch(id);
  if (m == null) return id;
  final name = m[1]![0].toUpperCase() + m[1]!.substring(1);
  return [name, m[2]?.replaceAll('-', '.'), if (m[3] != null) '(1M)'].whereType<String>().join(' ');
}
