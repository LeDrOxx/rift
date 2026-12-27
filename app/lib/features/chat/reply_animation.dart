import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import 'chat_controller.dart';
import 'rich_markdown.dart';

/// Fades and lifts a chat item in when it arrives live. History, and items scrolled back into
/// view, appear at once. [builder] is told whether the item just arrived.
class ItemEntrance extends StatefulWidget {
  const ItemEntrance({super.key, required this.item, required this.builder});
  final ChatItem item;
  final Widget Function(bool fresh) builder;
  @override
  State<ItemEntrance> createState() => _ItemEntranceState();
}

class _ItemEntranceState extends State<ItemEntrance> with SingleTickerProviderStateMixin {
  late final bool _fresh = widget.item.takeFresh();
  late final _anim = AnimationController(vsync: this, duration: const Duration(milliseconds: 280), value: _fresh ? 0 : 1);
  late final _curve = CurvedAnimation(parent: _anim, curve: Curves.easeOutCubic);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_anim.value == 1) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _anim.value = 1;
    } else {
      _anim.forward();
    }
  }

  @override
  void dispose() {
    _curve.dispose();
    _anim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
    opacity: _curve,
    child: AnimatedBuilder(
      animation: _curve,
      builder: (_, child) => Transform.translate(offset: Offset(0, 8 * (1 - _curve.value)), child: child),
      child: widget.builder(_fresh),
    ),
  );
}

/// A reply that flows in at an even pace. The network delivers text in uneven bursts; this reveals
/// it steadily, a little behind, with the newest characters fading in. The further behind it is,
/// the faster it goes, so it never lags noticeably.
class SmoothReply extends StatefulWidget {
  const SmoothReply({super.key, required this.text, required this.streaming, required this.fresh, required this.chat});
  final String text;
  final bool streaming;

  /// Just arrived: reveal from the start. Otherwise what's already there shows at once.
  final bool fresh;
  final ChatController? chat;
  @override
  State<SmoothReply> createState() => _SmoothReplyState();
}

class _SmoothReplyState extends State<SmoothReply> with SingleTickerProviderStateMixin {
  static const _maxEdge = 22.0;

  late bool _live = widget.streaming || widget.fresh;
  late double _shown = widget.fresh ? 0 : widget.text.length.toDouble();
  late final Ticker _ticker = createTicker(_tick);
  double _edge = 0;
  Duration _last = Duration.zero;
  Duration _lastText = Duration.zero;
  String? _built;
  Widget? _markdown;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _wake();
  }

  @override
  void didUpdateWidget(SmoothReply old) {
    super.didUpdateWidget(old);
    if (widget.streaming) _live = true;
    _shown = math.min(_shown, widget.text.length.toDouble());
    _wake();
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  void _wake() {
    if (MediaQuery.disableAnimationsOf(context)) {
      _ticker.stop();
      _shown = widget.text.length.toDouble();
      _edge = 0;
    } else if (_live && _shown < widget.text.length && !_ticker.isActive) {
      _last = _lastText = Duration.zero;
      _ticker.start();
    }
  }

  void _tick(Duration now) {
    final dt = (now - _last).inMicroseconds / Duration.microsecondsPerSecond;
    _last = now;
    final length = widget.text.length.toDouble();
    final behind = length - _shown;
    final step = math.max(45 * dt, behind * (1 - math.exp(-dt / (widget.streaming ? 0.22 : 0.12))));
    final next = math.min(length, _shown + step);
    // Markdown is parsed again on every reveal, so long replies update a little less often.
    final every = Duration(milliseconds: length < 3000 ? 0 : length < 10000 ? 32 : 64);
    final reveal = next == length || now - _lastText >= every;
    setState(() {
      if (reveal) {
        _lastText = now;
        _shown = next;
      } else {
        _last = now - Duration(microseconds: (dt * Duration.microsecondsPerSecond).round());
      }
      // Soft edge while text is flowing; it settles to solid once caught up.
      _edge = _shown < length ? math.min(_maxEdge, _edge + 90 * dt) : math.max(0, _edge - 70 * dt);
    });
    if (_shown >= length && _edge <= 0) _ticker.stop();
  }

  @override
  Widget build(BuildContext context) {
    if (!_live) return RichMarkdown(text: widget.text, chat: widget.chat, ownSelection: false, gutter: claudeGutter);
    final cut = safeCut(widget.text, _shown.floor());
    final partial = widget.streaming || cut < widget.text.length;
    final text = partial ? closeMarkdown(widget.text.substring(0, cut)) : widget.text;
    if (text != _built) {
      _built = text;
      _markdown = RichMarkdown(text: text, chat: widget.chat, ownSelection: false, gutter: claudeGutter);
    }
    return AnimatedSize(
      duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 140),
      curve: Curves.easeOut,
      alignment: Alignment.topLeft,
      child: TailFade(edge: _edge, child: _markdown!),
    );
  }
}

/// [at], moved forward so it never splits an emoji or another multi-part character.
int safeCut(String text, int at) {
  var i = at.clamp(0, text.length);
  while (i > 0 && i < text.length) {
    final next = text.codeUnitAt(i);
    final prev = text.codeUnitAt(i - 1);
    final joins = (next >= 0xDC00 && next <= 0xDFFF) || next == 0x200D || prev == 0x200D || (next >= 0xFE00 && next <= 0xFE0F);
    if (!joins) break;
    i++;
  }
  return i;
}

/// Closes markdown that is still being written (`**bold`, `` `code ``, `[label](htt`) so its raw
/// symbols don't flash on screen before the end arrives.
String closeMarkdown(String text) {
  final fences = RegExp(r'^ {0,3}```', multiLine: true).allMatches(text).length;
  if (fences.isOdd) return text;
  final start = text.lastIndexOf('\n') + 1;
  final head = text.substring(0, start);
  var line = text.substring(start);
  if (RegExp(r'^\s*`{1,2}$').hasMatch(line)) return head;
  line = line.replaceFirstMapped(RegExp(r'\[([^\]\[]*)\]\([^)\s]*$'), (m) => m[1]!);
  if ('`'.allMatches(line).length.isOdd) {
    return head + (line.endsWith('`') ? line.substring(0, line.length - 1) : '$line`');
  }
  final prose = line.replaceAll(RegExp('`[^`]*`'), '');
  if ('**'.allMatches(prose).length.isOdd) {
    if (line.endsWith('**')) return head + line.substring(0, line.length - 2);
    // `**bold*`: half of the closing pair has arrived.
    line = line.endsWith('*') ? '$line*' : '${line.trimRight()}**';
  } else if (line.endsWith('*') && !line.endsWith('**') && line.trim() != '*') {
    line = line.substring(0, line.length - 1);
  }
  return head + line;
}

/// Fades in the last [edge] characters of the text inside [child], newest the faintest, by covering
/// them with the colour behind them. Works on what was laid out, so it doesn't care how the text is
/// nested (lists, tables, code).
class TailFade extends SingleChildRenderObjectWidget {
  const TailFade({super.key, required this.edge, required super.child});
  final double edge;
  @override
  RenderObject createRenderObject(BuildContext context) => _RenderTailFade(edge, Theme.of(context).scaffoldBackgroundColor);
  @override
  void updateRenderObject(BuildContext context, covariant RenderObject renderObject) => (renderObject as _RenderTailFade)
    ..edge = edge
    ..surface = Theme.of(context).scaffoldBackgroundColor;
}

class _RenderTailFade extends RenderProxyBox {
  _RenderTailFade(this._edge, this._surface);
  double _edge;
  set edge(double v) {
    if (v == _edge) return;
    _edge = v;
    markNeedsPaint();
  }

  Color _surface;
  set surface(Color v) {
    if (v == _surface) return;
    _surface = v;
    markNeedsPaint();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    if (child == null || _edge < 1) return;
    final paragraphs = <RenderParagraph>[];
    void collect(RenderObject o) {
      if (o is RenderParagraph) paragraphs.add(o);
      o.visitChildren(collect);
    }

    collect(child!);
    var n = 0;
    for (final p in paragraphs.reversed) {
      final transform = p.getTransformTo(this);
      final behind = _colorBehind(p);
      for (var i = p.text.toPlainText(includeSemanticsLabels: false).length - 1; i >= 0; i--) {
        if (n >= _edge) return;
        final paint = Paint()..color = behind.withValues(alpha: 1 - (n + 1) / (_edge + 1));
        for (final box in p.getBoxesForSelection(TextSelection(baseOffset: i, extentOffset: i + 1))) {
          final rect = MatrixUtils.transformRect(transform, box.toRect()).intersect(Offset.zero & size);
          if (!rect.isEmpty) context.canvas.drawRect(rect.shift(offset), paint);
        }
        n++;
      }
    }
  }

  /// The colour [p] is drawn on: the closest box's (a code block), else the screen's.
  Color _colorBehind(RenderParagraph p) {
    for (RenderObject? o = p.parent; o != null && o != this; o = o.parent) {
      if (o is RenderDecoratedBox && o.decoration is BoxDecoration) {
        final color = (o.decoration as BoxDecoration).color;
        if (color != null) return color;
      }
    }
    return _surface;
  }
}
