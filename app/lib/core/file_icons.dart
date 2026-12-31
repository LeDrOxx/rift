import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';

import 'app_icons.dart';
import 'rpc_client.dart';
import 'theme.dart';

/// A file icon from the computer's VS Code icon theme (agent `fileIcons.get`), the same ones the
/// VS Code and JetBrains chats show.
sealed class HostIcon {
  const HostIcon();

  /// The same for icons that look the same.
  String get id;
}

class ImgIcon extends HostIcon {
  const ImgIcon(this.bytes, {required this.svg, required this.id});
  @override
  final String id;
  final Uint8List bytes;
  final bool svg;
}

class GlyphIcon extends HostIcon {
  const GlyphIcon({required this.font, required this.char, this.color, this.size});
  @override
  String get id => 'font $font $char ${color?.toARGB32()} $size';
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

  bool ready(HostIcon icon) => icon is! GlyphIcon || fontReady(icon.font);

  /// Same as the web chat: a 13/16 base, scaled by the theme's font size (Seti: 150%).
  TextStyle _glyphStyle(GlyphIcon ic, double size) => TextStyle(
        fontFamily: _family(ic.font),
        fontSize: size * 13 / 16 * (ic.size != null ? _pct(ic.size) : fontScale(ic.font)),
        height: 1,
        color: ic.color ?? RiftColors.textDim,
      );

  /// Draws [icon] into a [size] × [size] square, for places without widgets.
  Future<void> paint(Canvas canvas, HostIcon icon, double size) async {
    switch (icon) {
      case ImgIcon(svg: true):
        await paintSvg(canvas, SvgBytesLoader(icon.bytes), size);
      case ImgIcon():
        final image = (await (await ui.instantiateImageCodec(icon.bytes)).getNextFrame()).image;
        paintImage(canvas: canvas, rect: Offset.zero & Size.square(size), image: image, fit: BoxFit.contain, filterQuality: FilterQuality.medium);
        image.dispose();
      case GlyphIcon():
        paintCentered(canvas, icon.char, _glyphStyle(icon, size), size);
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
          return ImgIcon(base64Decode(src.substring(comma + 1)), svg: src.startsWith('data:image/svg+xml'), id: 'img ${src.length} ${src.hashCode}');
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

Future<void> paintSvg(Canvas canvas, BytesLoader svg, double size, {Color? color}) async {
  final info = await vg.loadPicture(svg, null);
  final k = size / info.size.longestSide;
  canvas.saveLayer(Offset.zero & Size.square(size), Paint()..colorFilter = color == null ? null : ColorFilter.mode(color, BlendMode.srcIn));
  canvas.translate((size - info.size.width * k) / 2, (size - info.size.height * k) / 2);
  canvas.scale(k);
  canvas.drawPicture(info.picture);
  canvas.restore();
  info.picture.dispose();
}

void paintCentered(Canvas canvas, String text, TextStyle style, double size) {
  final p = TextPainter(text: TextSpan(text: text, style: style), textDirection: TextDirection.ltr)..layout();
  p.paint(canvas, Offset((size - p.width) / 2, (size - p.height) / 2));
  p.dispose();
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
                style: icons._glyphStyle(ic, size),
              ),
            _ => null,
          };
          // The badge keeps its own width (e.g. "TS"); theme icons fill a size × size square.
          if (child == null) return fallback;
          return SizedBox(width: size, height: size, child: Center(child: OverflowBox(maxWidth: size * 2, maxHeight: size * 2, child: child)));
        },
      );
}

/// File type badges: a short label on a coloured tile. The same table is used by the VS Code and JetBrains web chat.
const _badges = <String, (String, Color, Color)>{
  'dart': ('D', Color(0xFF0175C2), Colors.white), 'ts': ('TS', Color(0xFF3178C6), Colors.white), 'tsx': ('TS', Color(0xFF3178C6), Colors.white),
  'mts': ('TS', Color(0xFF3178C6), Colors.white), 'cts': ('TS', Color(0xFF3178C6), Colors.white),
  'js': ('JS', Color(0xFFF7DF1E), Color(0xFF1B1B1B)), 'jsx': ('JS', Color(0xFFF7DF1E), Color(0xFF1B1B1B)),
  'mjs': ('JS', Color(0xFFF7DF1E), Color(0xFF1B1B1B)), 'cjs': ('JS', Color(0xFFF7DF1E), Color(0xFF1B1B1B)),
  'json': ('{}', Color(0xFFCBB43A), Color(0xFF1B1B1B)), 'jsonc': ('{}', Color(0xFFCBB43A), Color(0xFF1B1B1B)),
  'yaml': ('Y', Color(0xFFCB171E), Colors.white), 'yml': ('Y', Color(0xFFCB171E), Colors.white), 'toml': ('T', Color(0xFF9C4221), Colors.white),
  'md': ('M', Color(0xFF519ABA), Colors.white), 'mdx': ('M', Color(0xFF519ABA), Colors.white),
  'kt': ('K', Color(0xFF7F52FF), Colors.white), 'kts': ('K', Color(0xFF7F52FF), Colors.white), 'java': ('J', Color(0xFFE76F00), Colors.white),
  'gradle': ('G', Color(0xFF3E8E7E), Colors.white), 'swift': ('S', Color(0xFFF05138), Colors.white), 'py': ('Py', Color(0xFF3776AB), Colors.white),
  'rb': ('Rb', Color(0xFFCC342D), Colors.white), 'go': ('Go', Color(0xFF00ADD8), Colors.white), 'rs': ('Rs', Color(0xFFCE422B), Colors.white),
  'html': ('<>', Color(0xFFE34F26), Colors.white), 'xml': ('<>', Color(0xFFE37933), Colors.white), 'plist': ('<>', Color(0xFFE37933), Colors.white),
  'css': ('#', Color(0xFF1572B6), Colors.white), 'scss': ('S', Color(0xFFCD6799), Colors.white),
  'sh': ('>_', Color(0xFF4EAA25), Colors.white), 'zsh': ('>_', Color(0xFF4EAA25), Colors.white), 'bash': ('>_', Color(0xFF4EAA25), Colors.white),
  'sql': ('Q', Color(0xFFD8A05A), Color(0xFF1B1B1B)), 'lock': ('L', Color(0xFF7A7A7A), Colors.white), 'txt': ('T', Color(0xFF7A7A7A), Colors.white),
  'png': ('▣', Color(0xFF26A69A), Colors.white), 'jpg': ('▣', Color(0xFF26A69A), Colors.white), 'jpeg': ('▣', Color(0xFF26A69A), Colors.white),
  'gif': ('▣', Color(0xFF26A69A), Colors.white), 'webp': ('▣', Color(0xFF26A69A), Colors.white), 'svg': ('▣', Color(0xFF26A69A), Colors.white),
};

/// A file's icon: the computer's VS Code icon theme when the agent has it, else its type badge.
Widget fileBadge(String name, {double size = 16}) => FileIconView(name, size: size, fallback: _typeBadge(name, size: size));

Iterable<String> get badgeTypes => _badges.keys;

/// Label, background and text colour of a file's type badge, or null for unknown types.
(String, Color, Color)? fileBadgeOf(String name) {
  final n = name.toLowerCase();
  final ext = n.contains('.') ? n.substring(n.lastIndexOf('.') + 1) : '';
  return _badges[ext] ?? (n == 'pubspec.lock' ? _badges['yaml'] : null);
}

/// A file's type badge (a plain document icon for unknown types).
Widget _typeBadge(String name, {double size = 16}) {
  final b = fileBadgeOf(name);
  if (b == null) return AppIcon(AppIcons.file, size: size, color: RiftColors.textDim);
  final (label, bg, fg) = b;
  return Container(
    constraints: BoxConstraints(minWidth: size, minHeight: size),
    height: size,
    padding: const EdgeInsets.symmetric(horizontal: 3),
    alignment: Alignment.center,
    decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(4)),
    child: Text(label, style: TextStyle(fontSize: size * 0.56, height: 1, fontWeight: FontWeight.w800, color: fg, letterSpacing: -0.2)),
  );
}
