import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';

import 'rpc_client.dart';
import 'theme.dart';

/// A file icon from the computer's VS Code icon theme (agent `fileIcons.get`), the same ones the
/// VS Code and JetBrains chats show.
sealed class HostIcon {
  const HostIcon();
}

class ImgIcon extends HostIcon {
  const ImgIcon(this.bytes, {required this.svg});
  final Uint8List bytes;
  final bool svg;
}

class GlyphIcon extends HostIcon {
  const GlyphIcon({required this.font, required this.char, this.color, this.size});
  final String font;
  final String char;
  final Color? color;
  final String? size;
}

/// Asks the agent for icons in small batches and caches them for the connection. Names that have
/// no icon (old agent, no VS Code on the computer, unknown type) map to null: callers draw a badge.
class FileIcons extends ChangeNotifier {
  FileIcons._();
  static final instance = FileIcons._();

  RiftClient? _client;
  final _icons = <String, HostIcon?>{};
  final _wanted = <String>{};
  final _inFlight = <String>{};
  final _fonts = <String, String?>{}; // loaded font id → size ("150%")
  final _fontsLoading = <String>{};
  Timer? _timer;
  bool _unsupported = false;

  /// The live client; on every (re)connect the cache starts over (the theme may have changed).
  void attach(RiftClient? c) {
    if (identical(c, _client)) return;
    _client?.removeListener(_onState);
    _client = c;
    c?.addListener(_onState);
    _reset();
  }

  ConnState? _last;
  void _onState() {
    final s = _client?.state;
    if (s == ConnState.connected && _last != ConnState.connected) _reset();
    _last = s;
  }

  void _reset() {
    _icons.clear();
    _inFlight.clear();
    _unsupported = false;
    notifyListeners();
  }

  /// The icon for [key] (a trailing "/" is a folder), or null for now. Unknown keys are requested.
  HostIcon? lookup(String key) {
    if (_icons.containsKey(key)) return _icons[key];
    if (!_unsupported && !_inFlight.contains(key)) {
      _wanted.add(key);
      _timer ??= Timer(const Duration(milliseconds: 30), _flush);
    }
    return null;
  }

  /// The font size a theme asks for, as a factor ("150%" → 1.5).
  double fontScale(String font) => _pct(_fonts[font]);

  static double _pct(String? s) => s != null && s.endsWith('%') ? (double.tryParse(s.substring(0, s.length - 1)) ?? 100) / 100 : 1;

  bool fontReady(String font) => _fonts.containsKey(font);

  Future<void> _flush() async {
    _timer = null;
    final c = _client;
    final names = _wanted.where((n) => !_icons.containsKey(n)).toList();
    _wanted.clear();
    if (c == null || !c.connected || names.isEmpty) return;
    _inFlight.addAll(names);
    try {
      final r = await c.call('fileIcons.get', {'names': names, 'haveFonts': [..._fonts.keys, ..._fontsLoading]}, const Duration(seconds: 20));
      if (!identical(c, _client)) return;
      final m = Map<String, dynamic>.from(r as Map);
      for (final f in (m['fonts'] as List? ?? const [])) {
        await _loadFont(Map<String, dynamic>.from(f as Map));
      }
      final icons = Map<String, dynamic>.from(m['icons'] as Map? ?? const {});
      for (final n in names) {
        _icons[n] = _parse(icons[n]);
      }
    } on RpcException catch (e) {
      // An agent from before fileIcons.get: stop asking until the next connection.
      if (e.code == 'NO_METHOD') _unsupported = true;
      for (final n in names) {
        _icons[n] = null;
      }
    } catch (_) {
      // Offline or a timeout: ask again next time the name is drawn.
    } finally {
      _inFlight.removeAll(names);
    }
    notifyListeners();
  }

  Future<void> _loadFont(Map<String, dynamic> f) async {
    final id = f['id'] as String?;
    final data = f['data'] as String?;
    if (id == null || data == null || _fonts.containsKey(id) || _fontsLoading.contains(id)) return;
    _fontsLoading.add(id);
    try {
      final bytes = base64Decode(data);
      final loader = FontLoader(_family(id))..addFont(Future.value(ByteData.sublistView(bytes)));
      await loader.load();
      _fonts[id] = f['size'] as String?;
    } catch (_) {
      // Unreadable font: its icons fall back to badges.
    } finally {
      _fontsLoading.remove(id);
    }
  }

  static String _family(String id) => 'rift-icons-$id';

  static HostIcon? _parse(Object? v) {
    if (v is! Map) return null;
    switch (v['kind']) {
      case 'img':
        final src = v['src'];
        if (src is! String) return null;
        final comma = src.indexOf(',');
        if (!src.startsWith('data:') || comma < 0 || !src.substring(0, comma).endsWith(';base64')) return null;
        try {
          return ImgIcon(base64Decode(src.substring(comma + 1)), svg: src.startsWith('data:image/svg+xml'));
        } catch (_) {
          return null;
        }
      case 'font':
        final font = v['font'], char = v['char'];
        if (font is! String || char is! String) return null;
        return GlyphIcon(font: font, char: char, color: _color(v['color']), size: v['size'] as String?);
    }
    return null;
  }

  static Color? _color(Object? v) {
    if (v is! String || !v.startsWith('#')) return null;
    var h = v.substring(1);
    if (h.length == 3) h = h.split('').map((c) => '$c$c').join();
    if (h.length == 6) h = 'ff$h';
    if (h.length == 8 && v.length == 9) h = h.substring(6) + h.substring(0, 6); // #rrggbbaa → aarrggbb
    final n = int.tryParse(h, radix: 16);
    return n == null ? null : Color(n);
  }
}

/// A file's (or folder's) icon: the computer's VS Code icon theme when the agent has it, else [fallback].
class FileIconView extends StatelessWidget {
  const FileIconView(this.name, {super.key, this.size = 16, this.dir = false, required this.fallback});
  final String name;
  final double size;
  final bool dir;
  final Widget fallback;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: FileIcons.instance,
        builder: (context, _) {
          final icons = FileIcons.instance;
          final ic = icons.lookup(dir ? '$name/' : name);
          final Widget? child = switch (ic) {
            ImgIcon(svg: true) => SvgPicture.memory(ic.bytes, width: size, height: size, errorBuilder: (_, _, _) => fallback),
            ImgIcon() => Image.memory(ic.bytes, width: size, height: size, fit: BoxFit.contain, errorBuilder: (_, _, _) => fallback),
            GlyphIcon() when icons.fontReady(ic.font) => Text(
                ic.char,
                style: TextStyle(
                  fontFamily: FileIcons._family(ic.font),
                  // Same as the web chat: a 13/16 base, scaled by the theme's font size (Seti: 150%).
                  fontSize: size * 13 / 16 * (ic.size != null ? FileIcons._pct(ic.size) : icons.fontScale(ic.font)),
                  height: 1,
                  color: ic.color ?? RiftColors.textDim,
                ),
              ),
            _ => null,
          };
          // The badge keeps its own width (e.g. "TS"); theme icons fill a size × size square.
          if (child == null) return fallback;
          return SizedBox(width: size, height: size, child: Center(child: OverflowBox(maxWidth: size * 2, maxHeight: size * 2, child: child)));
        },
      );
}
