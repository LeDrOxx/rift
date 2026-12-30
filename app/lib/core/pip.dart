import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../features/chat/attachment_view.dart';
import '../features/chat/chat_controller.dart';
import '../features/chat/chat_tab.dart';
import '../features/chat/edit_diff.dart';
import '../features/chat/message_text.dart';
import '../features/chat/working_line.dart';
import 'host.dart';
import 'speech.dart';
import 'storage.dart';

enum PipTone { working, waiting, done, error, offline }

/// What a tool is doing: a command with its description and the files it names, a search, a web page.
typedef PipStep = ({String title, String detail, String files});
typedef PipFile = ({String name, int added, int removed});

/// What the floating window shows.
@immutable
class PipSnapshot {
  const PipSnapshot({required this.title, required this.status, required this.tone, this.text = '', this.message = -1, this.fromStart = false, this.files = const [], this.moreFiles = 0, this.image, this.moreImages = 0, this.step, this.since});
  final String title;
  final String status;
  final String text;
  /// Tells one message from the next.
  final int message;

  /// Show the start of [text] rather than its end.
  final bool fromStart;

  /// The latest changed files, and how many more there are.
  final List<PipFile> files;
  final int moreFiles;

  /// The newest image a tool returned (its attachment ref), and how many more there are.
  final String? image;
  final int moreImages;
  final PipStep? step;
  final PipTone tone;
  final DateTime? since;

  Map<String, Object?> toJson() => {'title': title, 'status': status, 'text': text,
        'message': message,
        'fromStart': fromStart,
        'files': [for (final f in files) {'name': f.name, 'added': f.added, 'removed': f.removed}],
        'moreFiles': moreFiles,
        'image': image,
        'moreImages': moreImages,
        'step': step == null ? null : {'title': step!.title, 'detail': step!.detail, 'files': step!.files},
        'tone': tone.name, 'since': since?.millisecondsSinceEpoch};

  @override
  bool operator ==(Object other) =>
      other is PipSnapshot && other.title == title && other.status == status && other.text == text && other.tone == tone && other.since == since &&
      other.message == message && other.fromStart == fromStart && other.moreFiles == moreFiles && other.image == image && other.moreImages == moreImages && other.step == step && listEquals(other.files, files);
  @override
  int get hashCode => Object.hash(title, status, text, tone, since, message, fromStart, moreFiles, image, moreImages, step, Object.hashAll(files));
}

/// At least this much of a long message is sent, which more than fills the window.
const _minText = 500;
const _cutStep = 1000;
const _maxFiles = 2;

/// With the app lock on ([locked]) only a generic status shows: the window is visible to anyone
/// holding the phone.
/// Images in [broken] couldn't be loaded and are left out.
PipSnapshot pipSnapshot(ChatController c, {required bool locked, Set<String> broken = const {}}) {
  final end = c.items.reversed.where((i) => i.kind == ItemKind.result || i.kind == ItemKind.error || i.kind == ItemKind.user).firstOrNull;
  final (status, tone) = !c.client.connected
      ? ('Reconnecting', PipTone.offline)
      : c.state == 'waiting'
          ? ('Needs you', PipTone.waiting)
          : c.busy
              ? (locked ? 'Working' : activityLabel(c), PipTone.working)
              : end?.kind == ItemKind.error || (end?.kind == ItemKind.result && end?.data['isError'] == true)
                  ? ('Stopped', PipTone.error)
                  : ('Done', PipTone.done);
  final ended = !c.busy;
  final (text, message) = locked ? ('', -1) : _latestReply(c, fromStart: ended);
  final files = locked ? const <PipFile>[] : _changedFiles(c);
  final images = locked ? const <String>[] : _images(c).where((r) => !broken.contains(r)).toList();
  return PipSnapshot(
    title: locked || c.general ? 'Claude' : baseName(c.project),
    status: status,
    tone: tone,
    text: text,
    message: message,
    fromStart: ended,
    files: files.take(_maxFiles).toList(),
    moreFiles: files.length > _maxFiles ? files.length - _maxFiles : 0,
    image: images.lastOrNull,
    moreImages: images.isEmpty ? 0 : images.length - 1,
    step: locked || ended ? null : _currentStep(c),
    since: tone == PipTone.working ? c.busySince : null,
  );
}

/// Claude's newest message in this turn as plain text, and its number (so a new one can fade in).
/// While Claude works only the end matters; once done, the start, where the answer usually is.
(String, int) _latestReply(ChatController c, {required bool fromStart}) {
  for (var i = c.items.length - 1; i >= 0; i--) {
    final it = c.items[i];
    if (it.kind == ItemKind.user) break;
    if (it.kind != ItemKind.assistant || it.text.trim().isEmpty) continue;
    final text = plainMessage(it.text).replaceAll(RegExp(r'\n{2,}'), '\n');
    // Whole words only (this also keeps emoji in one piece).
    if (fromStart) {
      if (text.length <= _minText) return (text, i);
      final space = text.lastIndexOf(RegExp(r'\s'), _minText);
      return ('${text.substring(0, space > 0 ? space : _minText)}…', i);
    }
    // Cut in big steps: moving the cut with every word would wrap all the lines anew.
    final cut = (text.length - _minText) ~/ _cutStep * _cutStep;
    if (cut <= 0) return (text, i);
    final space = text.indexOf(RegExp(r'\s'), cut);
    return ('…${text.substring(space < 0 ? cut : space + 1)}', i);
  }
  return ('', -1);
}

/// Files changed in this turn, the latest first; several edits to one file are added up.
List<PipFile> _changedFiles(ChatController c) {
  final out = <String, PipFile>{};
  void add(FilePatch p) {
    final old = out.remove(p.path);
    out[p.path] = (name: baseName(p.path), added: p.added + (old?.added ?? 0), removed: p.removed + (old?.removed ?? 0));
  }

  void tool(ChatItem it) {
    if (it.isError) return;
    if (it.patch != null) add(it.patch!);
    it.files.forEach(add);
    it.children.forEach(tool);
  }

  _turnTools(c).forEach(tool);
  return out.values.toList().reversed.toList();
}

/// The step Claude is on, or asks to take. It stays until the next one, so quick steps don't flicker.
/// Null when the status says it all already ("Editing main.dart").
PipStep? _currentStep(ChatController c) {
  if (c.state == 'waiting') {
    final ask = c.items.reversed.where((i) => i.kind == ItemKind.permission && i.resolution == null).firstOrNull;
    final input = ask?.data['input'];
    if (ask == null || input is! Map) return null;
    return _step(ChatItem(ItemKind.tool, text: ask.text, data: Map<String, dynamic>.from(input)), c, asking: true);
  }
  final last = c.items.lastOrNull;
  return last?.kind == ItemKind.tool ? _step(last!, c) : null;
}

const _saidByStatus = {'Read', 'Edit', 'MultiEdit', 'NotebookEdit', 'Write'};
const _maxDetail = 300;

PipStep? _step(ChatItem it, ChatController c, {bool asking = false}) {
  final bash = it.text == 'Bash';
  if (const {'TodoWrite', 'AskUserQuestion', 'ExitPlanMode'}.contains(it.text) || (!asking && _saidByStatus.contains(it.text))) return null;
  var detail = toolSummary(it.text, it.data).trim();
  // Where it runs matters less than what runs.
  if (bash) detail = detail.replaceFirst(RegExp(r'^cd\s+("[^"]*"|\S+?)\s*(&&|;|\n)\s*'), '');
  if (detail.isEmpty) return null;
  if (detail.length > _maxDetail) detail = '${String.fromCharCodes(detail.runes.take(_maxDetail))}…';
  final names = bash ? {for (final f in commandFiles(it, c)) baseName(f)} : const <String>{};
  return (
    title: bash ? '${it.data['description'] ?? ''}'.trim() : toolLabel(it.text),
    detail: bash ? '\$ $detail' : detail,
    files: [...names.take(3), if (names.length > 3) '+${names.length - 3}'].join(', '),
  );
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

  /// The window is open.
  bool active = false;

  /// The window opens if the user leaves Rift now.
  bool armed = false;

  final snapshot = ValueNotifier<PipSnapshot?>(null);

  /// The loaded image; shown while it's the snapshot's.
  final image = ValueNotifier<({String ref, Uint8List bytes})?>(null);
  String? _loading;
  final _broken = <String>{};

  ChatController? _chat;
  bool _locked = false;
  bool _leaveLater = false;
  int _holds = 0;
  Timer? _timer;

  Future<void> init() async {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'changed') _setActive(call.arguments == true);
    });
    Prefs.lockChanged.addListener(_readLock);
    enabled = await Prefs.floatingChat();
    await _readLock();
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

  Future<void> _readLock() async {
    _locked = await Prefs.faceIdLock() == true;
    _changed();
  }

  Future<void> setEnabled(bool v) async {
    enabled = v;
    notifyListeners();
    _changed();
    await Prefs.setFloatingChat(v);
  }

  /// Follows [chat], the one on screen.
  void attach(ChatController chat) {
    _leaveLater = false;
    if (identical(chat, _chat)) return;
    _unfollow();
    _chat = chat;
    chat.addListener(_changed);
    chat.client.addListener(_changed);
    _changed();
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

  void _unfollow() {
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
    final next = pipSnapshot(c, locked: _locked, broken: _broken);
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
    Prefs.lockChanged.removeListener(_readLock);
    snapshot.dispose();
    image.dispose();
    super.dispose();
  }
}
