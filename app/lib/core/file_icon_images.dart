import 'dart:ui' as ui;

import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';

import '../features/chat/chat_tab.dart';
import 'app_icons.dart';
import 'file_icons.dart';
import 'theme.dart';

/// The chat's file icons as small images, for the floating window. iOS can't make them while Rift is
/// in the background, so [prepare] makes the usual ones ahead; a new kind of file then gets its badge.
class FileIconImages {
  FileIconImages({required this.canDraw, required this.send, required this.onChanged});

  /// Whether images can be made now.
  final bool Function() canDraw;

  /// Hands over a new image; it's used once this completes.
  final Future<void> Function(String id, ui.Image image) send;
  final VoidCallback onChanged;

  static const pixels = 48;

  /// By id. Files with the same icon share one.
  final images = <String, ui.Image>{};
  final _busy = <String>{};
  final _failed = <String>{};

  /// The theme icon each name had, kept while the theme loads anew after a reconnect.
  final _themed = <String, String>{};
  bool _disposed = false;

  static const _common = ['package.json', 'README.md', 'CLAUDE.md', '.gitignore', 'Dockerfile', 'AndroidManifest.xml', 'pubspec.yaml', 'file'];

  void prepare() {
    for (final name in [..._common, for (final ext in badgeTypes) 'file.$ext']) {
      idFor(name);
      _badge(name);
    }
  }

  /// The image for a file called [name]: its theme icon, else that of its type, else its badge.
  /// Null when none is ready yet.
  String? idFor(String name) {
    final dot = name.lastIndexOf('.');
    return _theme(name) ?? (dot < 0 ? null : _theme('file${name.substring(dot).toLowerCase()}')) ?? _badge(name);
  }

  String? _theme(String name) {
    final icon = FileIcons.instance.lookup(name);
    if (icon != null && FileIcons.instance.ready(icon)) {
      final id = _ready(icon.id, (canvas) => FileIcons.instance.paint(canvas, icon, pixels.toDouble()));
      if (id != null) _themed[name] = id;
    }
    return _themed[name];
  }

  String? _badge(String name) {
    final badge = fileBadgeOf(name);
    return _ready('badge ${badge?.$1} ${badge?.$2.toARGB32()}', (canvas) => _paintBadge(canvas, badge));
  }

  String? _ready(String id, Future<void> Function(Canvas) paint) {
    if (images.containsKey(id)) return id;
    if (!_failed.contains(id) && canDraw() && _busy.add(id)) _make(id, paint);
    return null;
  }

  Future<void> _make(String id, Future<void> Function(Canvas) paint) async {
    try {
      final recorder = ui.PictureRecorder();
      await paint(Canvas(recorder));
      final picture = recorder.endRecording();
      final image = await picture.toImage(pixels, pixels);
      picture.dispose();
      await send(id, image);
      if (_disposed) return image.dispose();
      images[id] = image;
      onChanged();
    } catch (_) {
      _failed.add(id);
    } finally {
      _busy.remove(id);
    }
  }

  static Future<void> _paintBadge(Canvas canvas, (String, Color, Color)? badge) async {
    const size = pixels * 1.0;
    if (badge == null) return paintSvg(canvas, SvgAssetLoader(AppIcons.file.asset), size, color: RiftColors.textDim);
    final (label, background, color) = badge;
    canvas.drawRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(0, 0, size, size), const Radius.circular(size / 4)), Paint()..color = background);
    paintCentered(canvas, label, TextStyle(fontSize: size * 0.56, height: 1, fontWeight: FontWeight.w800, color: color, letterSpacing: -0.6), size);
  }

  void dispose() {
    _disposed = true;
    for (final i in images.values) {
      i.dispose();
    }
    images.clear();
  }
}
