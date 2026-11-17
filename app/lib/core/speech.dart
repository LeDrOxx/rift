import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_tts/flutter_tts.dart';

import 'storage.dart';

/// Reads Claude's prose replies aloud with the phone's own on-device speech engine
/// (AVSpeechSynthesizer on iOS, TextToSpeech on Android). No network, no AI, no quota.
///
/// One message speaks at a time and always finishes. A message that arrives meanwhile waits in a
/// single slot, replacing any older waiting one, so the voice lags the screen by at most one message.
class SpeechService extends ChangeNotifier {
  SpeechService._();
  static final instance = SpeechService._();

  final _tts = FlutterTts();
  AppLifecycleListener? _lifecycle;
  bool enabled = false;
  double rate = defaultRate;

  /// The chosen voice (`name`, `locale`), or null to use the phone's own voice.
  Map<String, String>? voice;
  static const _native = MethodChannel('rift/speech');
  bool _ready = false;
  List<String>? _next;
  bool _speaking = false;
  int _gen = 0;

  /// flutter_tts uses 0.5 as the normal rate on both platforms.
  static const defaultRate = 0.5;
  static const minRate = 0.3;
  static const maxRate = 0.7;

  bool get speaking => _speaking;

  Future<void> init() async {
    if (_ready) return;
    _ready = true;
    enabled = await Prefs.speakReplies();
    rate = await Prefs.speechRate();
    try {
      await _tts.awaitSpeakCompletion(true);
      await _tts.setSpeechRate(rate);
      voice = await Prefs.speechVoice();
      if (voice != null) await _tts.setVoice(voice!);
      if (Platform.isIOS) {
        // Ambient: muted by the silent switch, plays alongside other audio (and the preview's WebRTC session).
        await _tts.setSharedInstance(true);
        await _tts.setIosAudioCategory(IosTextToSpeechAudioCategory.ambient, [IosTextToSpeechAudioCategoryOptions.mixWithOthers]);
      }
    } catch (_) {}
    // Leaving the app stops speech: the connection pauses in the background anyway.
    _lifecycle = AppLifecycleListener(onHide: stop, onPause: stop);
    notifyListeners();
  }

  /// Voices for the phone's language, best quality first. On iOS this first asks for Personal Voice
  /// access, so a voice recorded in Accessibility settings shows up too.
  Future<List<Map<String, String>>> voices() async {
    if (Platform.isIOS) {
      try {
        await _native.invokeMethod('requestPersonalVoice');
      } catch (_) {}
    }
    final lang = WidgetsBinding.instance.platformDispatcher.locale.languageCode;
    final raw = await _tts.getVoices;
    return sortVoices([
      if (raw is List)
        for (final v in raw)
          if (v is Map) {for (final e in v.entries) '${e.key}': '${e.value}'},
    ], lang);
  }

  /// Sets the reply voice; null goes back to the phone's own voice.
  Future<void> setVoice(Map<String, String>? v) async {
    voice = v == null ? null : {'name': v['name']!, 'locale': v['locale']!};
    notifyListeners();
    await Prefs.setSpeechVoice(voice);
    try {
      if (voice == null) {
        await _tts.clearVoice();
      } else {
        await _tts.setVoice(voice!);
      }
    } catch (_) {}
  }

  Future<void> setEnabled(bool v) async {
    enabled = v;
    notifyListeners();
    await Prefs.setSpeakReplies(v);
    if (!v) await stop();
  }

  Future<void> setRate(double v) async {
    rate = v.clamp(minRate, maxRate);
    notifyListeners();
    await Prefs.setSpeechRate(rate);
    try {
      await _tts.setSpeechRate(rate);
    } catch (_) {}
  }

  /// Queues a markdown reply. Code, paths, URLs and tables are dropped first.
  void say(String markdown) {
    if (!enabled) return;
    final chunks = speakableChunks(markdown);
    if (chunks.isEmpty) return;
    _next = chunks;
    if (!_speaking) unawaited(_run());
  }

  Future<void> _run() async {
    final gen = _gen;
    _speaking = true;
    notifyListeners();
    try {
      while (_next != null && gen == _gen) {
        final msg = _next!;
        _next = null;
        for (final chunk in msg) {
          if (gen != _gen) break;
          await _tts.speak(chunk, focus: true);
        }
      }
    } catch (_) {
      // A failing engine shouldn't break the chat.
    } finally {
      if (gen == _gen) {
        _speaking = false;
        notifyListeners();
      }
    }
  }

  /// Stops the current message and drops the waiting one.
  Future<void> stop() async {
    _gen++;
    _next = null;
    final was = _speaking;
    _speaking = false;
    if (was) notifyListeners();
    try {
      await _tts.stop();
    } catch (_) {}
  }

  @override
  void dispose() {
    _lifecycle?.dispose();
    super.dispose();
  }
}

/// Android's engine rejects long inputs (often 4000 chars), so long replies are spoken in pieces.
const _maxChunk = 3000;

List<String> speakableChunks(String markdown) {
  final text = speakable(markdown);
  if (text.isEmpty) return const [];
  if (text.length <= _maxChunk) return [text];
  final out = <String>[];
  final buf = StringBuffer();
  for (final s in text.split(RegExp(r'(?<=[.!?])\s+'))) {
    if (buf.isNotEmpty && buf.length + s.length + 1 > _maxChunk) {
      out.add(buf.toString());
      buf.clear();
    }
    if (buf.isNotEmpty) buf.write(' ');
    // A single run-on "sentence" longer than a chunk is cut hard.
    var rest = s;
    while (rest.length > _maxChunk) {
      out.add(rest.substring(0, _maxChunk));
      rest = rest.substring(_maxChunk);
    }
    buf.write(rest);
  }
  if (buf.isNotEmpty) out.add(buf.toString());
  return out;
}

const _exts =
    'dart|ts|tsx|js|jsx|mjs|mts|cjs|json|ya?ml|md|swift|kt|kts|java|py|rb|go|rs|c|cc|cpp|h|hpp|m|mm|plist|xml|gradle|html|css|scss|sh|zsh|toml|lock|txt|log|png|jpe?g|svg|gif|env|vsix|apk|ipa';

final _fence = RegExp(r'^[ \t]*(```|~~~)[^\n]*\n[\s\S]*?(^[ \t]*\1[^\n]*$|(?![\s\S]))', multiLine: true);
final _table = RegExp(r'^[ \t]*\|.*$', multiLine: true);
final _image = RegExp(r'!\[[^\]]*\]\([^)]*\)');
final _link = RegExp(r'\[([^\]]+)\]\([^)]*\)');
final _inlineCode = RegExp(r'`+[^`\n]*`+');
final _url = RegExp(r'\b(?:https?|wss?|ftp|file)://\S+|\bwww\.\S+');
final _absPath = RegExp(r'(?<![\w/])(?:~|\.{1,2})?/[\w.@~+-]+(?:/[\w.@~+-]*)*');
final _deepPath = RegExp(r'\b[\w.@+-]+(?:/[\w.@+-]+){2,}/?');
final _filePath = RegExp('\\b[\\w.@+-]+(?:/[\\w.@+-]+)*\\.(?:$_exts)\\b(?::\\d+(?::\\d+)?)?');
final _heading = RegExp(r'^[ \t]*#{1,6}[ \t]+', multiLine: true);
final _quote = RegExp(r'^[ \t]*>+[ \t]?', multiLine: true);
final _bullet = RegExp(r'^[ \t]*(?:[-*+]|\d+[.)])[ \t]+', multiLine: true);
final _rule = RegExp(r'^[ \t]*([-*_])(?:[ \t]*\1){2,}[ \t]*$', multiLine: true);
final _emphasis = RegExp(r'\*\*|__|(?<!\w)\*(?=\S)|(?<=\S)\*(?!\w)|~~');
final _html = RegExp(r'</?[a-zA-Z][^>]*>');

/// Plain sentences from a markdown reply: code blocks, inline code, tables, URLs and file paths are
/// removed, links keep their label, and markdown punctuation goes. Empty if nothing worth saying is left.
String speakable(String markdown) {
  var t = markdown.replaceAll('\r\n', '\n');
  t = t.replaceAll(_fence, '\n');
  t = t.replaceAll(_table, '');
  t = t.replaceAll(_rule, '');
  t = t.replaceAll(_image, '');
  t = t.replaceAllMapped(_link, (m) => _looksLikeCode(m[1]!) ? '' : m[1]!);
  t = t.replaceAll(_inlineCode, '');
  t = t.replaceAll(_url, '');
  t = t.replaceAll(_absPath, '');
  t = t.replaceAll(_filePath, '');
  t = t.replaceAll(_deepPath, '');
  t = t.replaceAll(_html, '');
  t = t.replaceAll(_heading, '');
  t = t.replaceAll(_quote, '');
  t = t.replaceAll(_bullet, '');
  t = t.replaceAll(_emphasis, '');
  t = humanize(t);

  // Each line (heading, list item, paragraph) becomes a sentence so the voice pauses between them.
  final lines = <String>[];
  for (var line in t.split('\n')) {
    line = _tidy(line);
    if (!RegExp(r'[A-Za-z0-9]').hasMatch(line)) continue;
    if (!RegExp(r'[.!?:;…]$').hasMatch(line)) line = '$line.';
    lines.add(line);
  }
  return lines.join(' ').trim();
}

bool _looksLikeCode(String s) => s.startsWith('`') || _filePath.hasMatch(s) || s.contains('/');

/// Repairs the gaps left where code or paths were cut out of a sentence.
String _tidy(String s) {
  s = s.replaceAll(RegExp(r'\(\s*[,;:]?\s*\)'), '');
  s = s.replaceAll(RegExp(r'[ \t]+'), ' ');
  s = s.replaceAll(RegExp(r' +([.,;:!?)])'), r'$1');
  s = s.replaceAll(RegExp(r'\( +'), '(');
  s = s.replaceAll(RegExp(r'([,;:])(?:\s*[,;:])+'), r'$1');
  s = s.replaceAll(RegExp(r'[,;:]\s*([.!?])'), r'$1');
  s = s.replaceAll(RegExp(r'^[\s,;:.]+'), '');
  s = s.replaceAll(RegExp(r'\s*[,;]\s*$'), '');
  return s.trim();
}

/// Voices whose locale matches [lang], personal and higher-quality voices first, then by name.
/// Novelty and Eloquence voices are left out.
List<Map<String, String>> sortVoices(List<Map<String, String>> voices, String lang) {
  int rank(Map<String, String> v) {
    final q = '${v['quality']} ${v['identifier']}'.toLowerCase();
    if (q.contains('personal')) return 0;
    if (q.contains('premium')) return 1;
    if (q.contains('enhanced')) return 2;
    return 3;
  }

  final out = [
    for (final v in voices)
      if (v['name'] != null &&
          v['locale'] != null &&
          v['locale']!.toLowerCase().replaceAll('_', '-').startsWith(lang.toLowerCase()) &&
          !RegExp('eloquence|novelty').hasMatch((v['identifier'] ?? '').toLowerCase()))
        v,
  ];
  out.sort((a, b) {
    final r = rank(a).compareTo(rank(b));
    return r != 0 ? r : a['name']!.toLowerCase().compareTo(b['name']!.toLowerCase());
  });
  return out;
}

final _emoji = RegExp(r'[\u{1F000}-\u{1FAFF}\u{2600}-\u{27BF}\u{FE0F}\u{200D}]', unicode: true);
final _money = RegExp(r'\$(\d[\d,]*(?:\.\d+)?)(?:\s*([kKmMbB])\b)?');
final _scale = {'k': 'thousand', 'm': 'million', 'b': 'billion'};

/// Turns what's on screen into what a person would say: symbols become words or disappear,
/// so the engine never reads "dollar sign", "slash" or "asterisk" aloud.
String humanize(String t) {
  t = t.replaceAll(_emoji, '');
  t = t.replaceAllMapped(_money, (m) {
    final unit = _scale[m[2]?.toLowerCase()];
    return unit == null ? '${m[1]} dollars' : '${m[1]} $unit dollars';
  });
  t = t.replaceAll(RegExp(r'\$\{?\w*\}?|\$\(|\$'), ''); // shell variables, LaTeX delimiters, stray signs

  const words = <String, String>{
    r'\band/or\b': 'and or',
    r'\be\.g\.': 'for example',
    r'\bi\.e\.': 'that is',
    r'\betc\.': 'et cetera',
    r'\bvs\.?(?=\s)': 'versus',
    r'\bapprox\.': 'approximately',
    r'\bw/o\b': 'without',
    r'\bw/(?=\s)': 'with',
  };
  words.forEach((k, v) => t = t.replaceAll(RegExp(k, caseSensitive: false), v));

  t = t.replaceAll(RegExp(r'\s*(?:->|=>|→|⟶)\s*'), ' to ');
  t = t.replaceAll(RegExp(r'\s*(?:<-|←)\s*'), ' from ');
  t = t.replaceAll(RegExp(r'\s*(?:<->|↔)\s*'), ' and ');
  t = t.replaceAllMapped(RegExp(r'(\d)\s*[–-]\s*(\d)'), (m) => '${m[1]} to ${m[2]}');
  t = t.replaceAll(RegExp(r'\s*(?:—|–|--)\s*|\s+-\s+'), ', ');
  t = t.replaceAll(RegExp(r'\s*&\s*'), ' and ');
  t = t.replaceAll(RegExp(r'\s+\+\s+'), ' plus ');
  t = t.replaceAll(RegExp(r'\s+(?:==|=)\s+'), ' equals ');
  t = t.replaceAll(RegExp(r'\s*≈\s*|~(?=\d)'), ' about ');
  t = t.replaceAll('±', ' plus or minus ');
  t = t.replaceAllMapped(RegExp(r'(\d)\s*[x×](?=\s|$)'), (m) => '${m[1]} times');
  t = t.replaceAllMapped(RegExp(r'#(\d+)'), (m) => 'number ${m[1]}');
  t = t.replaceAllMapped(RegExp(r'\bv(\d+(?:\.\d+)+)\b'), (m) => 'version ${m[1]}');
  t = t.replaceAllMapped(RegExp(r'\b([A-Za-z]+)/([A-Za-z]+)\b'), (m) => '${m[1]} or ${m[2]}');
  t = t.replaceAllMapped(RegExp(r'\b(\w+)\(\)'), (m) => m[1]!);
  t = t.replaceAllMapped(RegExp(r'\b([a-z]+(?:_[a-z0-9]+)+)\b'), (m) => m[1]!.replaceAll('_', ' '));
  t = t.replaceAllMapped(RegExp(r'@(\w)'), (m) => m[1]!);
  // Parentheses become short pauses, the way you'd say an aside out loud.
  t = t.replaceAllMapped(RegExp(r'\s*\(([^()\n]*)\)'), (m) => m[1]!.trim().isEmpty ? '' : ', ${m[1]!.trim()},');
  t = t.replaceAll(RegExp(r'[*_^|\\{}<>\[\]`#~]'), ' ');
  return t;
}
