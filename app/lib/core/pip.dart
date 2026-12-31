import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState, WidgetsBinding;

import '../features/chat/attachment_view.dart';
import '../features/chat/chat_controller.dart';
import '../features/chat/chat_tab.dart';
import '../features/chat/edit_diff.dart';
import '../features/chat/message_text.dart';
import '../features/chat/working_line.dart';
import 'file_icon_images.dart';
import 'file_icons.dart';
import 'host.dart';
import 'speech.dart';
import 'storage.dart';

enum PipTone { working, waiting, done, error, offline }

enum PipRowKind { user, message, tool, step }

/// One line of the chat, in short. `step` is what Claude is on right now (or asks to do), in detail:
/// [label] is its title, [files] the files a command names. Steps about files have no [text], just
/// [files]: one name per line, maybe a last "+3". [mono] is for commands.
typedef PipRow = ({PipRowKind kind, String label, String text, String files, int added, int removed, bool mono, bool failed});

PipRow pipRow(PipRowKind kind, String text, {String label = '', String files = '', int added = 0, int removed = 0, bool mono = false, bool failed = false}) =>
    (kind: kind, label: label, text: text, files: files, added: added, removed: removed, mono: mono, failed: failed);

/// All files changed in this turn, on one line: "3 files" and their names, like [PipRow]'s.
typedef PipChanges = ({String label, String files, int added, int removed});

/// What the floating window shows: this turn of the chat in short.
@immutable
class PipSnapshot {
  const PipSnapshot({
    required this.title, required this.status, required this.tone, this.rows = const [], this.latest = -1, this.hidden = 0,
    this.message = -1, this.fromStart = false, this.changes, this.image, this.moreImages = 0, this.icons = const {}, this.since, this.minimal = false,
  });
  final String title;
  final String status;
  final PipTone tone;

  /// Oldest first.
  final List<PipRow> rows;

  /// Claude's newest message in [rows], or -1. It always stays in view.
  final int latest;

  /// Steps left out right after it.
  final int hidden;

  /// Tells one newest message from the next.
  final int message;

  /// Claude is done: when the message is too long, show its start and say there's more.
  final bool fromStart;
  final PipChanges? changes;

  /// The newest image a tool returned (its attachment ref), and how many more there are.
  final String? image;
  final int moreImages;

  /// Icons of the files named, by name (ids in [FileIconImages]).
  final Map<String, String> icons;
  final DateTime? since;

  /// The smaller window: the status and Claude's messages only.
  final bool minimal;

  Map<String, Object?> toJson() => {
        'title': title,
        'status': status,
        'tone': tone.name,
        'rows': [
          for (final r in rows)
            {'kind': r.kind.name, 'label': r.label, 'text': r.text, 'files': r.files, 'added': r.added, 'removed': r.removed, 'mono': r.mono, 'failed': r.failed},
        ],
        'latest': latest,
        'hidden': hidden,
        'message': message,
        'fromStart': fromStart,
        'changes': changes == null ? null : {'label': changes!.label, 'files': changes!.files, 'added': changes!.added, 'removed': changes!.removed},
        'image': image,
        'moreImages': moreImages,
        'icons': icons,
        'since': since?.millisecondsSinceEpoch,
        'minimal': minimal,
      };

  @override
  bool operator ==(Object other) =>
      other is PipSnapshot && other.title == title && other.status == status && other.tone == tone && listEquals(other.rows, rows) &&
      other.latest == latest && other.hidden == hidden && other.message == message && other.fromStart == fromStart && other.changes == changes &&
      other.image == image && other.moreImages == moreImages && mapEquals(other.icons, icons) && other.since == since && other.minimal == minimal;
  @override
  int get hashCode => Object.hash(title, status, tone, Object.hashAll(rows), latest, hidden, message, fromStart, changes, image, moreImages, icons.length, since, minimal);
}

/// At least this much of a long message is sent, which more than fills the window.
const _minText = 600;
const _cutStep = 1000;
const _maxAfter = 14, _maxBefore = 10;

/// The same with the app lock on: the window can only be read, and opening Rift from it still asks
/// to unlock. Images in [broken] couldn't be loaded and are left out. [icon] finds a file's icon.
/// [minimal] leaves out steps, files and images, but not what Claude is waiting for.
PipSnapshot pipSnapshot(ChatController c, {Set<String> broken = const {}, String? Function(String name)? icon, bool minimal = false}) {
  final end = c.items.reversed.where((i) => i.kind == ItemKind.result || i.kind == ItemKind.error || i.kind == ItemKind.user).firstOrNull;
  final (status, tone) = !c.client.connected
      ? ('Reconnecting', PipTone.offline)
      : c.state == 'waiting'
          ? ('Needs you', PipTone.waiting)
          : c.busy
              ? (activityLabel(c), PipTone.working)
              : end?.kind == ItemKind.error || (end?.kind == ItemKind.result && end?.data['isError'] == true)
                  ? ('Stopped', PipTone.error)
                  : ('Done', PipTone.done);
  final since = tone == PipTone.working ? c.busySince : null;

  final rows = <PipRow>[];
  var latest = -1, message = -1;
  final from = c.items.lastIndexWhere((i) => i.kind == ItemKind.user);
  for (var i = from < 0 ? 0 : from; i < c.items.length; i++) {
    final it = c.items[i];
    switch (it.kind) {
      case ItemKind.user when it.text.trim().isNotEmpty:
        rows.add(pipRow(PipRowKind.user, _line(it.text), label: 'You'));
      case ItemKind.assistant when it.text.trim().isNotEmpty:
        latest = rows.length;
        message = i;
        rows.add(pipRow(PipRowKind.message, it.text));
      case ItemKind.tool when !minimal:
        final step = i == c.items.length - 1 && c.busy ? _step(it, c) : null;
        rows.add(step ?? _toolRow(it, c));
      case ItemKind.error when !minimal:
        rows.add(pipRow(PipRowKind.tool, _line(it.text), label: 'Error', failed: true));
      default:
    }
  }
  // Until Claude says something, what it was asked.
  if (minimal && latest >= 0) {
    rows.removeWhere((r) => r.kind == PipRowKind.user);
    latest = rows.length - 1;
  }
  if (c.state == 'waiting') {
    if (_asked(c) case final ask?) rows.add(ask);
  }
  final streaming = c.busy && latest == rows.length - 1;
  for (final (i, r) in rows.indexed) {
    if (r.kind == PipRowKind.message) rows[i] = pipRow(r.kind, i == latest ? _cut(_plain(r.text), end: streaming) : _clip(_plain(r.text), 160));
  }
  final hidden = rows.length - latest - 1 - _maxAfter;
  if (hidden > 0) rows.removeRange(latest + 1, latest + 1 + hidden);
  final extra = latest - _maxBefore;
  if (extra > 0) {
    rows.removeRange(0, extra);
    latest -= extra;
  }

  final images = minimal ? const <String>[] : _images(c).where((r) => !broken.contains(r)).toList();
  final changes = minimal ? null : _changes(c);
  final names = {for (final f in [...rows.map((r) => r.files), ?changes?.files]) ...f.split('\n')}.where((n) => n.isNotEmpty && !n.startsWith('+'));
  return PipSnapshot(
    title: c.general ? 'Claude' : baseName(c.project),
    status: status,
    tone: tone,
    rows: rows,
    latest: latest,
    hidden: hidden > 0 ? hidden : 0,
    message: message,
    fromStart: !c.busy,
    changes: changes,
    image: images.lastOrNull,
    moreImages: images.isEmpty ? 0 : images.length - 1,
    icons: {if (icon != null) for (final n in names) n: ?icon(n)},
    since: since,
    minimal: minimal,
  );
}

String _plain(String markdown) => plainMessage(markdown).replaceAll(RegExp(r'\n{2,}'), '\n');

String _clip(String s, int max) => s.runes.length <= max ? s : '${String.fromCharCodes(s.runes.take(max))}…';

String _line(String s) => _clip(s.replaceAll(RegExp(r'\s+'), ' ').trim(), 120);

/// While Claude writes only the [end] of a long message matters, else its start. Whole words only
/// (this also keeps emoji in one piece).
String _cut(String text, {required bool end}) {
  if (!end) {
    if (text.length <= _minText) return text;
    final space = text.lastIndexOf(RegExp(r'\s'), _minText);
    return '${text.substring(0, space > 0 ? space : _minText)}…';
  }
  // Cut in big steps: moving the cut with every word would wrap all the lines anew.
  final cut = (text.length - _minText) ~/ _cutStep * _cutStep;
  if (cut <= 0) return text;
  final space = text.indexOf(RegExp(r'\s'), cut);
  return '…${text.substring(space < 0 ? cut : space + 1)}';
}

/// A command without the leading `cd …`: where it runs matters less than what runs.
String _command(ChatItem it) => '${it.data['command'] ?? ''}'.trim().replaceFirst(RegExp(r'^cd\s+("[^"]*"|\S+?)\s*(&&|;|\n)\s*'), '');

String _names(Iterable<String> names, int max) => [...names.take(max), if (names.length > max) '+${names.length - max}'].join('\n');

/// A step as one line, like its row in the chat. Commands that only read or edit files show their names.
PipRow _toolRow(ChatItem it, ChatController c) {
  final patch = it.patch;
  if (patch != null) return pipRow(PipRowKind.tool, '', files: baseName(patch.path), label: toolLabel(it.text), added: it.isError ? 0 : patch.added, removed: it.isError ? 0 : patch.removed, failed: it.isError);
  if (it.text == 'Bash') {
    final desc = '${it.data['description'] ?? ''}'.trim();
    final names = bashFileNames(it);
    return pipRow(
      PipRowKind.tool, names.isNotEmpty ? '' : _line(desc.isNotEmpty ? desc : _command(it)),
      files: _names(names, 2),
      label: bashLabel(it, hasFiles: names.isNotEmpty),
      added: it.files.fold(0, (a, f) => a + f.added), removed: it.files.fold(0, (a, f) => a + f.removed),
      mono: names.isEmpty && desc.isEmpty, failed: it.isError,
    );
  }
  if (it.data['file_path'] case final String path when path.isNotEmpty && !it.text.startsWith('mcp__')) {
    return pipRow(PipRowKind.tool, '', files: baseName(path), label: toolLabel(it.text), failed: it.isError);
  }
  var text = toolSummary(it.text, it.data);
  if (it.text == 'TodoWrite' && it.data['todos'] is List) {
    final todos = (it.data['todos'] as List).whereType<Map>().toList();
    final now = todos.where((t) => t['status'] == 'in_progress').firstOrNull;
    text = '${todos.where((t) => t['status'] == 'completed').length}/${todos.length}${now == null ? '' : ' · ${now['content']}'}';
  }
  // A subagent at work: what it's on.
  final child = it.done ? null : it.children.lastOrNull;
  if (child != null) {
    final sub = _toolRow(child, c);
    text = '$text · ${sub.label} ${sub.text.isEmpty ? sub.files.replaceAll('\n', ', ') : sub.text}';
  }
  return pipRow(PipRowKind.tool, _line(text), label: toolLabel(it.text), failed: it.isError);
}

/// The step Claude is on, in detail, or null when one line says it all. It stays until the next one,
/// so quick steps don't flicker.
PipRow? _step(ChatItem it, ChatController c, {bool asking = false}) {
  final bash = it.text == 'Bash';
  if (!asking && (!bash || bashFileNames(it).isNotEmpty)) return null;
  final text = bash ? _command(it) : toolSummary(it.text, it.data).trim();
  if (text.isEmpty) return null;
  final names = bash ? {for (final f in commandFiles(it, c)) baseName(f)} : const <String>{};
  return pipRow(
    PipRowKind.step, _clip(bash ? '\$ $text' : text, 300),
    label: bash ? _line('${it.data['description'] ?? ''}') : toolLabel(it.text),
    files: _names(names, 3),
    mono: bash, failed: it.isError,
  );
}

/// What Claude waits for: the tool it wants to use, or its question.
PipRow? _asked(ChatController c) {
  final it = c.items.reversed.where((i) => (i.kind == ItemKind.permission || i.kind == ItemKind.question) && i.resolution == null).firstOrNull;
  if (it == null) return null;
  if (it.kind == ItemKind.question) {
    final q = (it.data['questions'] as List?)?.whereType<Map>().firstOrNull?['question'];
    return q == null ? null : pipRow(PipRowKind.step, _clip('$q'.trim(), 300), label: 'Question');
  }
  final input = it.data['input'];
  return input is Map ? _step(ChatItem(ItemKind.tool, text: it.text, data: Map<String, dynamic>.from(input)), c, asking: true) : null;
}

/// Files changed in this turn, the latest first; several edits to one file are added up.
PipChanges? _changes(ChatController c) {
  final names = <String>{};
  var added = 0, removed = 0;
  void add(FilePatch p) {
    names.remove(p.path);
    names.add(p.path);
    added += p.added;
    removed += p.removed;
  }

  void tool(ChatItem it) {
    if (it.isError) return;
    if (it.patch != null) add(it.patch!);
    it.files.forEach(add);
    it.children.forEach(tool);
  }

  _turnTools(c).forEach(tool);
  if (names.isEmpty) return null;
  return (label: names.length == 1 ? '' : '${names.length} files', files: names.toList().reversed.take(6).map(baseName).join('\n'), added: added, removed: removed);
}

Iterable<ChatItem> _turnTools(ChatController c) => c.items.skip(c.items.lastIndexWhere((i) => i.kind == ItemKind.user) + 1).where((i) => i.kind == ItemKind.tool);

/// Images tools returned in this turn (screenshots, image files Claude read), oldest first.
Set<String> _images(ChatController c) => {
      for (final it in _turnTools(c).expand((t) => [t, ...t.children]))
        for (final a in attachmentRefs(it.images))
          if (a.isImage) a.ref,
    };

/// The floating window (Picture-in-Picture) that follows a working chat after leaving Rift.
/// iOS draws it natively (`ChatPip.swift`); on Android it's the app itself, showing `PipView`.
class PipService extends ChangeNotifier {
  static final instance = PipService();

  static const _channel = MethodChannel('rift/pip');
  static const _every = Duration(milliseconds: 250);

  bool supported = false;
  bool enabled = true;

  /// The user's choice of window: see [PipSnapshot.minimal].
  bool minimal = false;

  /// The window is open.
  bool active = false;

  /// The window opens if the user leaves Rift now.
  bool armed = false;

  final snapshot = ValueNotifier<PipSnapshot?>(null);

  /// The loaded image; shown while it's the snapshot's.
  final image = ValueNotifier<({String ref, Uint8List bytes})?>(null);
  String? _loading;

  late final icons = FileIconImages(
    // In the background iOS keeps apps off the GPU.
    canDraw: () => !Platform.isIOS || !const {AppLifecycleState.hidden, AppLifecycleState.paused, AppLifecycleState.detached}.contains(WidgetsBinding.instance.lifecycleState),
    send: (id, image) async {
      if (!Platform.isIOS) return;
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      await _send('icon', {'id': id, 'bytes': png!.buffer.asUint8List()});
    },
    onChanged: _changed,
  );
  final _broken = <String>{};

  ChatController? _chat;
  bool _leaveLater = false;
  int _holds = 0;
  Timer? _timer;

  Future<void> init() async {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'changed') _setActive(call.arguments == true);
    });
    enabled = await Prefs.floatingChat();
    minimal = await Prefs.floatingChatMinimal();
    await refreshSupported();
  }

  /// Android users can turn floating windows off for an app in the system settings.
  Future<void> refreshSupported() async {
    try {
      supported = await _channel.invokeMethod<bool>('supported') ?? false;
    } catch (_) {
      supported = false;
    }
    notifyListeners();
    _changed();
  }

  Future<void> setEnabled(bool v) async {
    enabled = v;
    notifyListeners();
    _changed();
    await Prefs.setFloatingChat(v);
  }

  Future<void> setMinimal(bool v) async {
    minimal = v;
    notifyListeners();
    _changed();
    await Prefs.setFloatingChatMinimal(v);
  }

  /// Follows [chat], the one on screen.
  void attach(ChatController chat) {
    _leaveLater = false;
    if (identical(chat, _chat)) return;
    _unfollow();
    _chat = chat;
    chat.addListener(_changed);
    chat.client.addListener(_changed);
    FileIcons.instance.addListener(_iconsChanged);
    _iconsChanged();
  }

  /// [chat] left the screen. An open window keeps following it (Claude may switch Rift to another
  /// tab meanwhile) unless it's [gone].
  void detach(ChatController chat, {bool gone = false}) {
    if (!identical(chat, _chat)) return;
    if (active && !gone) {
      _leaveLater = true;
      return;
    }
    _unfollow();
    _changed();
  }

  void _iconsChanged() {
    if (supported && enabled && Platform.isIOS) icons.prepare();
    _changed();
  }

  void _unfollow() {
    FileIcons.instance.removeListener(_iconsChanged);
    _leaveLater = false;
    _chat?.removeListener(_changed);
    _chat?.client.removeListener(_changed);
    _chat = null;
    _broken.clear();
  }

  /// Android: a picker opened by Rift isn't the user leaving it.
  Future<T> hold<T>(Future<T> Function() open) async {
    if (!Platform.isAndroid) return open();
    _holds++;
    await _arm();
    try {
      return await open();
    } finally {
      _holds--;
      _changed();
    }
  }

  void _setActive(bool v) {
    if (active == v) return;
    active = v;
    if (v) {
      unawaited(SpeechService.instance.stop());
    } else if (_leaveLater) {
      _unfollow();
    }
    _changed();
    notifyListeners();
  }

  void _changed() {
    final want = _wanted;
    if (want != armed) {
      // The window needs something to show before it can open.
      if (want) _push();
      unawaited(_arm());
    }
    if (want || active) _timer ??= Timer(_every, _flush);
  }

  void _flush() {
    _timer = null;
    if (armed || active) _push();
  }

  bool get _wanted => supported && enabled && _holds == 0 && (_chat?.busy ?? false);

  Future<void> _arm() async {
    final want = _wanted;
    if (want == armed) return;
    armed = want;
    await _send('arm', want);
  }

  void _push() {
    final c = _chat;
    if (c == null) return;
    final next = pipSnapshot(c, broken: _broken, icon: icons.idFor, minimal: minimal);
    if (next == snapshot.value) return;
    snapshot.value = next;
    unawaited(_send('update', next.toJson()));
    final ref = next.image;
    if (ref != null && ref != image.value?.ref && ref != _loading) unawaited(_load(c, ref));
  }

  Future<void> _load(ChatController c, String ref) async {
    _loading = ref;
    try {
      final bytes = await c.attachmentBytes(ref);
      // A newer image (or none) is wanted by now.
      if (_loading != ref || snapshot.value?.image != ref) return;
      image.value = (ref: ref, bytes: bytes);
      // iOS makes the thumbnail natively: Flutter can't use the GPU in the background.
      if (Platform.isIOS) await _send('image', {'ref': ref, 'bytes': bytes});
    } catch (_) {
      // Offline is temporary: the next change tries again.
      if (c.client.connected && identical(c, _chat)) _broken.add(ref);
    } finally {
      if (_loading == ref) _loading = null;
      _changed();
    }
  }

  Future<void> _send(String method, Object? args) async {
    try {
      await _channel.invokeMethod<void>(method, args);
    } catch (_) {
      // No floating window on this phone.
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _unfollow();
    snapshot.dispose();
    image.dispose();
    icons.dispose();
    super.dispose();
  }
}
