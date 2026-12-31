import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../../core/pip.dart';
import '../../core/theme.dart';

/// Rift inside Android's floating window. Same layout as `ChatPipFrame` in `ChatPip.swift` (iOS).
class PipView extends StatefulWidget {
  const PipView({super.key, required this.snapshot, this.image, this.icons = const {}});
  final PipSnapshot? snapshot;

  /// The snapshot's image, once loaded.
  final Uint8List? image;

  /// The snapshot's file icons, by id.
  final Map<String, ui.Image> icons;
  @override
  State<PipView> createState() => _PipViewState();
}

class _PipViewState extends State<PipView> with TickerProviderStateMixin {
  late final Timer _second;
  /// A new message fades in, so it's noticed.
  late final _fade = AnimationController(vsync: this, duration: const Duration(milliseconds: 300), value: 1, lowerBound: 0.1);
  /// The dot pulses while Claude works, so a long step doesn't look stuck.
  late final _pulse = AnimationController(vsync: this, duration: const Duration(milliseconds: 600), value: 1, lowerBound: 0.15, animationBehavior: AnimationBehavior.preserve);
  ui.Image? _picture;

  void _setPulse() {
    final on = widget.snapshot?.tone == PipTone.working;
    if (on == _pulse.isAnimating) return;
    if (on) {
      _pulse.repeat(reverse: true);
    } else {
      _pulse.value = 1;
    }
  }

  @override
  void initState() {
    super.initState();
    _setPulse();
    _second = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
    unawaited(_decode());
  }

  @override
  void didUpdateWidget(PipView old) {
    super.didUpdateWidget(old);
    _setPulse();
    if (widget.snapshot?.message != old.snapshot?.message) _fade.forward(from: 0.1);
    if (!identical(widget.image, old.image)) unawaited(_decode());
  }

  Future<void> _decode() async {
    final bytes = widget.image;
    ui.Image? next;
    if (bytes != null) {
      try {
        next = (await (await ui.instantiateImageCodec(bytes, targetHeight: 450)).getNextFrame()).image;
      } catch (_) {
        // Not an image we can show: the box stays empty.
      }
    }
    if (!mounted || !identical(bytes, widget.image)) return next?.dispose();
    setState(() {
      _picture?.dispose();
      _picture = next;
    });
  }

  @override
  void dispose() {
    _second.cancel();
    _fade.dispose();
    _pulse.dispose();
    _picture?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.snapshot;
    return ColoredBox(
      color: RiftColors.bg,
      // Laid out at one size and scaled, so it looks the same however large the window is.
      child: s == null ? null : FittedBox(
        child: SizedBox.fromSize(
          size: PipPainter.sizeOf(s),
          child: Stack(fit: StackFit.expand, children: [
            RepaintBoundary(child: CustomPaint(painter: PipPainter(s, picture: _picture, icons: widget.icons, fade: _fade, now: DateTime.now()))),
            // On its own, so pulsing doesn't lay out all the text again.
            Positioned(
              left: PipPainter.pad,
              top: 15.5,
              width: 8,
              height: 8,
              child: FadeTransition(opacity: _pulse, child: DecoratedBox(decoration: BoxDecoration(shape: BoxShape.circle, color: PipPainter.tint(s.tone)))),
            ),
          ]),
        ),
      ),
    );
  }
}

/// A row in its place: how much of it shows.
class PipPiece {
  PipPiece(this.row, this.height, {this.lines = 1, this.tail = false, this.title = false, this.files = false, this.note = ''});
  final PipRow? row;
  final double height;
  final int lines;

  /// Show the last lines rather than the first.
  final bool tail;
  final bool title;
  final bool files;

  /// Text of its own, instead of a row.
  final String note;
}

class PipPainter extends CustomPainter {
  PipPainter(this.s, {this.picture, this.icons = const {}, required this.fade, required this.now}) : super(repaint: fade);
  final PipSnapshot s;
  final ui.Image? picture;
  final Map<String, ui.Image> icons;
  final Animation<double> fade;
  final DateTime now;

  /// `MainActivity` gives Android the same shapes.
  static Size sizeOf(PipSnapshot s) => Size(300, s.minimal ? 150 : 250);
  static const pad = 13.0, top = 37.0, line = 18.0, row = 17.0, code = 16.0, gap = 3.0, inset = 5.0;
  static const _icon = 13.0;
  static const _more = 'Open Rift to read more';

  static const _message = TextStyle(fontSize: 14, height: line / 14, color: RiftColors.text);
  static const _small = TextStyle(fontSize: 12.5, height: row / 12.5, color: RiftColors.textDim);
  static const _mono = TextStyle(fontFamily: 'monospace', fontFamilyFallback: ['Menlo'], fontSize: 11.5, height: code / 11.5, color: RiftColors.text);
  static const _plainStep = TextStyle(fontSize: 13, height: code / 13, color: RiftColors.text);

  static TextPainter _text(String text, TextStyle style, double width, {int? lines, bool ellipsis = true}) => TextPainter(
        text: TextSpan(text: text, style: style.copyWith(leadingDistribution: TextLeadingDistribution.even)),
        textDirection: TextDirection.ltr,
        maxLines: lines,
        ellipsis: ellipsis && lines != null ? '…' : null,
      )..layout(maxWidth: math.max(0, width));

  static int _count(String text, TextStyle style, double width) {
    final p = _text(text, style, width);
    final n = p.computeLineMetrics().length;
    p.dispose();
    return n;
  }

  /// Fits the rows into [room]: the newest message keeps three lines, the newest steps after it come
  /// next, then the rest of the message, then what came before.
  static List<PipPiece> arrange(PipSnapshot s, double width, double room) {
    final latest = s.latest;
    final after = s.rows.sublist(latest + 1);
    final total = latest < 0 ? 0 : _count(s.rows[latest].text, _message, width);
    final kept = latest < 0 ? 0.0 : math.min(total, 3) * line + gap;
    var left = room - kept;
    var hidden = s.hidden;
    final below = <PipPiece>[];
    for (var k = after.length - 1; k >= 0; k--) {
      final p = _fit(after[k], width, left - (k > 0 || hidden > 0 ? row + gap : 0), stepLines: after.length > 1 ? 2 : 4);
      if (p == null) {
        hidden += k + 1;
        break;
      }
      below.insert(0, p);
      left -= p.height + gap;
    }
    if (hidden > 0) {
      below.insert(0, PipPiece(null, row, note: '+$hidden earlier step${hidden == 1 ? '' : 's'}'));
      left -= row + gap;
    }
    if (latest < 0) return below;

    left += kept;
    final lines = math.max(1, math.min(total, (left / line).floor()));
    final cut = total > lines;
    final more = cut && s.fromStart && lines > 1;
    final message = [
      PipPiece(s.rows[latest], (more ? lines - 1 : lines) * line, lines: more ? lines - 1 : lines, tail: cut && !s.fromStart && after.isEmpty),
      if (more) PipPiece(null, line - gap, note: _more),
    ];
    left -= lines * line + gap;
    final above = <PipPiece>[];
    for (var k = latest - 1; k >= 0; k--) {
      final p = _fit(s.rows[k], width, left);
      if (p == null) break;
      above.insert(0, p);
      left -= p.height + gap;
    }
    return [...above, ...message, ...below];
  }

  static PipPiece? _fit(PipRow r, double width, double room, {int stepLines = 4}) {
    switch (r.kind) {
      case PipRowKind.user || PipRowKind.tool:
        return room < row ? null : PipPiece(r, row);
      case PipRowKind.message:
        final lines = math.min(math.min(_count(r.text, _message, width), 2), (room / line).floor());
        return lines < 1 ? null : PipPiece(r, lines * line, lines: lines);
      case PipRowKind.step:
        // The command first, then its description, the files it names, and more of its lines.
        var left = room - inset * 2 - code;
        if (left < 0) return null;
        final title = r.label.isNotEmpty && left >= row;
        if (title) left -= row;
        final files = r.files.isNotEmpty && left >= row;
        if (files) left -= row;
        final lines = math.min(1 + (left / code).floor(), math.min(stepLines, math.max(1, _count(r.text, r.mono ? _mono : _plainStep, width - 16))));
        return PipPiece(r, inset * 2 + lines * code + (title ? row : 0) + (files ? row : 0), lines: lines, title: title, files: files);
    }
  }

  static Color tint(PipTone t) => switch (t) {
        PipTone.waiting => RiftColors.warning,
        PipTone.done => RiftColors.added,
        PipTone.error => RiftColors.error,
        PipTone.offline => RiftColors.textDim,
        PipTone.working => RiftColors.accentText,
      };

  static String elapsed(DateTime since, DateTime now) {
    final sec = math.max(0, now.difference(since).inSeconds);
    return sec >= 60 ? '${sec ~/ 60}m ${sec % 60}s' : '${sec}s';
  }

  @override
  void paint(Canvas canvas, Size size) {
    /// Draws one line and returns its width; [right] aligns it to end at [x].
    double put(String text, TextStyle style, double x, double y, double width, {bool right = false}) {
      final p = _text(text, style, width, lines: 1);
      final w = p.width;
      p.paint(canvas, Offset(right ? x - w : x, y));
      p.dispose();
      return w;
    }

    /// "+12 −3", ending at [x]; returns where it starts.
    double counts(int added, int removed, double x, double y) {
      for (final (n, sign, color) in [(removed, '−', RiftColors.removed), (added, '+', RiftColors.added)]) {
        if (n > 0) x -= put('$sign$n', _small.copyWith(fontFamily: 'monospace', fontFamilyFallback: const ['Menlo'], fontSize: 12, height: row / 12, color: color), x, y, 80, right: true) + 6;
      }
      return x;
    }

    /// File names on one line, each with its icon, as far as they fit.
    void putFiles(String files, TextStyle style, double x, double y, double width) {
      final end = x + width;
      for (final name in files.split('\n')) {
        final icon = icons[s.icons[name]];
        if (end - x < 30) return;
        if (icon != null) {
          canvas.drawImageRect(icon, Rect.fromLTWH(0, 0, icon.width.toDouble(), icon.height.toDouble()), Rect.fromLTWH(x, y + (row - _icon) / 2, _icon, _icon), Paint()..filterQuality = FilterQuality.medium);
          x += _icon + 4;
        }
        x += put(name, style, x, y, end - x) + 9;
      }
    }

    const right = 300 - pad, width = 300 - pad * 2;
    final since = s.since;
    // The status first, then the time; the project's name takes what's left.
    var end = right;
    if (since != null) end -= put(elapsed(since, now), _small.copyWith(fontFeatures: const [FontFeature.tabularFigures()]), right, 11, 70, right: true) + 8;
    final status = put(s.status, TextStyle(fontSize: 16, height: 21 / 16, fontWeight: FontWeight.w600, color: tint(s.tone)), pad + 15, 9, end - pad - 15);
    final room = end - pad - 15 - status - 10;
    if (room >= 40) put(s.title, _small, end, 11, room, right: true);

    var bottom = size.height - 11;
    if (s.changes case final c?) {
      bottom -= row;
      final x = counts(c.added, c.removed, right, bottom);
      final label = c.label.isEmpty ? 0 : put(c.label, _small, pad, bottom, 90) + 8;
      putFiles(c.files, _small.copyWith(color: RiftColors.text), pad + label, bottom, x - pad - label - 4);
      bottom -= 6;
      canvas.drawRect(Rect.fromLTWH(pad, bottom, width, 1), Paint()..color = RiftColors.border);
      bottom -= 6;
    }

    var body = width;
    if (s.image != null) {
      final img = picture;
      var fit = const Size(56, 56);
      if (img != null) {
        final k = math.min(100 / img.width, math.min(150, bottom - top - 3) / img.height);
        fit = Size(img.width * k, img.height * k);
      }
      final box = Rect.fromLTWH(right - fit.width, top + 3, fit.width, fit.height);
      canvas.save();
      canvas.clipRRect(RRect.fromRectAndRadius(box, const Radius.circular(6)));
      canvas.drawRect(box, Paint()..color = RiftColors.panel);
      if (img != null) canvas.drawImageRect(img, Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()), box, Paint()..filterQuality = FilterQuality.medium);
      canvas.restore();
      if (s.moreImages > 0) {
        final p = _text('+${s.moreImages}', const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: RiftColors.text), 60);
        final pill = Rect.fromLTWH(box.right - 14 - p.width, box.bottom - 20, p.width + 10, 16);
        canvas.drawRRect(RRect.fromRectAndRadius(pill, const Radius.circular(8)), Paint()..color = RiftColors.bg.withValues(alpha: 0.8));
        p.paint(canvas, Offset(pill.left + 5, pill.center.dy - p.height / 2));
        p.dispose();
      }
      body -= fit.width + 10;
    }

    var y = top;
    for (final p in arrange(s, body, bottom - top)) {
      final r = p.row;
      if (r == null) {
        put(p.note, _small.copyWith(color: p.note == _more ? RiftColors.accentText : RiftColors.textDim), pad, y, body);
      } else {
        switch (r.kind) {
          case PipRowKind.message:
            final latest = identical(r, s.rows[math.max(0, s.latest)]) || r == s.rows[math.max(0, s.latest)];
            final color = latest ? RiftColors.text.withValues(alpha: fade.value) : RiftColors.textDim;
            final t = _text(r.text, _message.copyWith(color: color), body, lines: p.tail ? null : p.lines);
            canvas.save();
            canvas.clipRect(Rect.fromLTWH(pad, y, body, p.height));
            t.paint(canvas, Offset(pad, p.tail ? y + p.height - t.height : y));
            canvas.restore();
            t.dispose();
          case PipRowKind.user || PipRowKind.tool:
            final end = counts(r.added, r.removed, pad + body, y);
            final label = put(r.label, _small.copyWith(color: r.failed ? RiftColors.error : r.kind == PipRowKind.user ? RiftColors.accentText : RiftColors.textDim), pad, y, 90);
            final style = r.mono ? _mono.copyWith(height: row / 11.5) : _small;
            (r.text.isEmpty ? putFiles : put)(r.text.isEmpty ? r.files : r.text, style.copyWith(color: RiftColors.text.withValues(alpha: 0.85)), pad + label + 7, y, end - pad - label - 9);
          case PipRowKind.step:
            canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(pad, y, body, p.height), const Radius.circular(7)), Paint()..color = RiftColors.panel);
            var at = y + inset;
            if (p.title) {
              put(r.label, _small.copyWith(color: r.failed ? RiftColors.error : RiftColors.textDim), pad + 8, at, body - 16);
              at += row;
            }
            final t = _text(r.text, r.mono ? _mono : _plainStep, body - 16, lines: p.lines)..paint(canvas, Offset(pad + 8, at));
            t.dispose();
            if (p.files) putFiles(r.files, _small.copyWith(color: RiftColors.accentText), pad + 8, at + p.lines * code, body - 16);
        }
      }
      y += p.height + gap;
    }
  }

  @override
  bool shouldRepaint(PipPainter old) => old.s != s || old.picture != picture || old.now != now;
}

/// Swaps Rift for [PipView] while it's in Android's floating window. The app stays mounted at its
/// full size, so nothing overflows and scroll positions survive.
class PipHost extends StatefulWidget {
  const PipHost({super.key, required this.child});
  final Widget child;
  @override
  State<PipHost> createState() => _PipHostState();
}

class _PipHostState extends State<PipHost> {
  MediaQueryData? _full;

  @override
  Widget build(BuildContext context) {
    final pip = PipService.instance;
    final now = MediaQuery.of(context);
    return ListenableBuilder(
      listenable: pip,
      builder: (context, _) {
        // The window can shrink just before Android says why.
        final small = pip.active || (pip.armed && now.size.longestSide < 400);
        if (!small) _full = now;
        final full = _full ?? now;
        return Stack(fit: StackFit.expand, children: [
          Offstage(
            offstage: small,
            child: TickerMode(
              enabled: !small,
              child: OverflowBox(
                alignment: Alignment.topLeft,
                minWidth: full.size.width,
                maxWidth: full.size.width,
                minHeight: full.size.height,
                maxHeight: full.size.height,
                child: MediaQuery(data: full, child: widget.child),
              ),
            ),
          ),
          if (small)
            ListenableBuilder(
              listenable: Listenable.merge([pip.snapshot, pip.image]),
              builder: (_, _) {
                final s = pip.snapshot.value, image = pip.image.value;
                return PipView(snapshot: s, image: image != null && image.ref == s?.image ? image.bytes : null, icons: pip.icons.images);
              },
            ),
        ]);
      },
    );
  }
}
