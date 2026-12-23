import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../core/host.dart';
import '../../core/theme.dart';
import 'chat_controller.dart';
import 'chat_tab.dart' show toolLabel;

/// What Claude is doing right now, in a few words, from the latest item in the chat.
String activityLabel(ChatController c) {
  if (c.state == 'waiting') return 'Waiting for you';
  if (c.state == 'starting') return 'Starting';
  final agents = c.runningSubagents;
  if (agents > 0) return agents == 1 ? 'A subagent is working' : '$agents subagents are working';
  final last = c.items.lastOrNull;
  if (last == null) return 'Thinking';
  if (last.kind == ItemKind.assistant && last.streaming) return 'Writing';
  if (last.kind == ItemKind.tool && !last.done) return toolActivity(last.text, last.data);
  return 'Thinking';
}

/// How lively the blob is.
enum BlobMotion { think, read, write, run, wait }

BlobMotion activityMotion(ChatController c) {
  if (c.state == 'waiting') return BlobMotion.wait;
  final last = c.items.lastOrNull;
  if (c.state == 'starting' || last == null) return BlobMotion.think;
  if (c.runningSubagents > 0) return BlobMotion.run;
  if (last.kind == ItemKind.assistant && last.streaming) return BlobMotion.write;
  if (last.kind != ItemKind.tool || last.done) return BlobMotion.think;
  return switch (last.text) {
    'Read' || 'Grep' || 'Glob' || 'WebSearch' || 'WebFetch' => BlobMotion.read,
    'Edit' || 'MultiEdit' || 'NotebookEdit' || 'Write' => BlobMotion.write,
    _ => BlobMotion.run,
  };
}

String toolActivity(String tool, Map<String, dynamic> input) {
  final path = (input['file_path'] ?? input['notebook_path'] ?? '').toString();
  final file = path.isEmpty ? 'a file' : baseName(path);
  return switch (tool) {
    'Bash' => 'Running a command',
    'Read' => 'Reading $file',
    'Edit' || 'MultiEdit' || 'NotebookEdit' => 'Editing $file',
    'Write' => 'Writing $file',
    'Grep' || 'Glob' => 'Searching the code',
    'WebSearch' => 'Searching the web',
    'WebFetch' => 'Reading a web page',
    'TodoWrite' => 'Planning the steps',
    _ => tool.startsWith('mcp__') ? 'Using ${toolLabel(tool)}' : 'Working',
  };
}

/// The line above the composer while Claude works: a liquid blob, what's happening, and for how long.
/// No Rift logo here: it isn't Rift that's working.
class WorkingLine extends StatefulWidget {
  const WorkingLine({super.key, required this.chat});
  final ChatController chat;
  @override
  State<WorkingLine> createState() => _WorkingLineState();
}

class _WorkingLineState extends State<WorkingLine> with TickerProviderStateMixin {
  late final _shimmer = AnimationController(vsync: this, duration: const Duration(milliseconds: 2200));
  /// Orange to purple and back.
  late final _tint = AnimationController(vsync: this, duration: const Duration(milliseconds: 2200));
  late final Timer _second;

  @override
  void initState() {
    super.initState();
    _second = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _shimmer.stop();
      _tint.stop();
    } else {
      _shimmer.repeat();
      _tint.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _second.cancel();
    _shimmer.dispose();
    _tint.dispose();
    super.dispose();
  }

  static String _elapsed(Duration d) => d.inMinutes > 0 ? '${d.inMinutes}m ${d.inSeconds % 60}s' : '${d.inSeconds}s';

  @override
  Widget build(BuildContext context) {
    final c = widget.chat;
    final waiting = c.state == 'waiting';
    final color = waiting ? RiftColors.warning : RiftColors.secondary;
    final label = activityLabel(c);
    final motion = activityMotion(c);
    final since = c.busySince;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Row(children: [
        // Still while it's your turn, moving while Claude works.
        AnimatedSwitcher(
          duration: const Duration(milliseconds: 320),
          child: RepaintBoundary(
            key: ValueKey(motion),
            child: CustomPaint(
              size: const Size.square(26),
              painter: BlobPainter(_shimmer, tint: _tint, motion: motion, still: waiting || MediaQuery.disableAnimationsOf(context)),
            ),
          ),
        ),
        const SizedBox(width: 10),
        Flexible(
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 260),
            switchInCurve: Curves.easeOutCubic,
            switchOutCurve: Curves.easeInCubic,
            layoutBuilder: (current, previous) => Stack(alignment: Alignment.centerLeft, children: [...previous, ?current]),
            transitionBuilder: (child, a) => FadeTransition(
              opacity: a,
              child: SlideTransition(position: Tween(begin: const Offset(0, 0.4), end: Offset.zero).animate(a), child: child),
            ),
            child: AnimatedBuilder(
              key: ValueKey(label),
              animation: _shimmer,
              builder: (_, child) => ShaderMask(
                blendMode: BlendMode.srcIn,
                shaderCallback: (r) {
                  // A soft highlight sweeping across the words.
                  final x = -1.5 + 4 * _shimmer.value;
                  final dim = color.withValues(alpha: 0.55);
                  return LinearGradient(begin: Alignment(x - 0.7, 0), end: Alignment(x + 0.7, 0), colors: _shimmer.isAnimating && !waiting ? [dim, color, dim] : [color, color, color]).createShader(r);
                },
                child: child,
              ),
              child: Text('$label…', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500, color: Colors.white)),
            ),
          ),
        ),
        if (since != null && !waiting) ...[
          const SizedBox(width: 8),
          Text(
            _elapsed(DateTime.now().difference(since)),
            style: const TextStyle(fontSize: 12, color: RiftColors.textDim, fontFeatures: [FontFeature.tabularFigures()]),
          ),
        ],
      ]),
    );
  }
}

/// A drop of glowing liquid that keeps changing shape; the busier the work, the livelier it gets.
/// Every wave repeats a whole number of times per cycle, so the loop has no seam.
class BlobPainter extends CustomPainter {
  BlobPainter(this.t, {required this.tint, required this.motion, required this.still}) : super(repaint: Listenable.merge([t, tint]));
  final Animation<double> t;

  /// 0 is orange, 1 is purple.
  final Animation<double> tint;
  final BlobMotion motion;
  final bool still;

  static const _turn = 2 * math.pi;

  @override
  void paint(Canvas canvas, Size size) {
    final (wobble, speed) = switch (motion) {
      BlobMotion.think => (0.8, 1),
      BlobMotion.read => (1.0, 1),
      BlobMotion.write => (1.15, 2),
      BlobMotion.run => (1.4, 2),
      BlobMotion.wait => (0.0, 1),
    };
    final time = _turn * (still ? 0.15 : t.value);
    final base = size.shortestSide * 0.36 * (1 + (still ? 0 : 0.05 * math.sin(time)));
    final mix = Curves.easeInOutCubic.transform(tint.value);
    final (light, color, deep) = motion == BlobMotion.wait
        ? (Color.lerp(RiftColors.warning, Colors.white, 0.4)!, RiftColors.warning, Color.lerp(RiftColors.warning, Colors.black, 0.15)!)
        : (
            Color.lerp(const Color(0xFFFFC08C), const Color(0xFFB4AEFF), mix)!,
            Color.lerp(RiftColors.workingWarm, RiftColors.workingCool, mix)!,
            Color.lerp(const Color(0xFFE25A3C), const Color(0xFF574FC2), mix)!,
          );
    final path = Path();
    const steps = 60;
    for (var i = 0; i < steps; i++) {
      final a = _turn * i / steps;
      final r = base *
          (1 +
              wobble *
                  (0.13 * math.sin(2 * a + speed * time) +
                      0.09 * math.sin(3 * a - speed * time + 1.3) +
                      0.04 * math.sin(4 * a + 2 * speed * time + 0.6)));
      final p = Offset(r * math.cos(a), r * math.sin(a));
      i == 0 ? path.moveTo(p.dx, p.dy) : path.lineTo(p.dx, p.dy);
    }
    path.close();

    canvas.save();
    canvas.translate(size.width / 2, size.height / 2);
    final glow = still ? 0.4 : 0.42 + 0.14 * math.sin(time);
    canvas.drawPath(
      path,
      Paint()
        ..color = color.withValues(alpha: glow)
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, size.shortestSide * 0.2),
    );
    // Lit from a point that drifts inside the drop.
    final spot = Alignment(-0.35 + 0.25 * math.cos(time), -0.4 + 0.2 * math.sin(time));
    canvas.drawPath(
      path,
      Paint()
        ..shader = RadialGradient(
          center: spot,
          radius: 0.85,
          colors: [light, color, deep],
          stops: const [0, 0.5, 1],
        ).createShader(Rect.fromCircle(center: Offset.zero, radius: base * 1.25)),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(BlobPainter old) => old.motion != motion || old.still != still;
}
