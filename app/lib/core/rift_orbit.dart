import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import 'theme.dart';

/// Speeds a [RiftOrbit] up for a moment ([nudge]); it glides back to its usual pace by itself.
class OrbitController extends ChangeNotifier {
  double _boost = 0;
  void nudge([double by = 4]) => _boost = math.max(_boost, by);

  /// A ripple from the core, plus a burst of speed.
  void ping() {
    nudge(9);
    notifyListeners();
  }
}

/// The Rift logo as a small living system: two orbits with a moon each, circling a core. The same
/// idea as the welcome in the VS Code chat. Still when the system asks for reduced motion.
class RiftOrbit extends StatefulWidget {
  const RiftOrbit({super.key, required this.size, this.controller, this.intro = false, this.speed = 1, this.color = RiftColors.accent, this.core = RiftColors.secondary});
  final double size;
  final OrbitController? controller;

  /// Draws itself in when it first appears.
  final bool intro;
  final double speed;
  final Color color;
  final Color core;
  @override
  State<RiftOrbit> createState() => _RiftOrbitState();
}

class _OrbitFrame extends ChangeNotifier {
  double outer = 0, inner = 0, time = 0, intro = 1;

  /// Ripple progress, 0–1; 1 = none.
  double ripple = 1;
  void changed() => notifyListeners();
}

class _RiftOrbitState extends State<RiftOrbit> with SingleTickerProviderStateMixin {
  final _frame = _OrbitFrame();
  late final Ticker _ticker = createTicker(_tick);
  Duration _last = Duration.zero;
  double _speed = 1;

  @override
  void initState() {
    super.initState();
    _speed = widget.speed;
    if (widget.intro) _frame.intro = 0;
    widget.controller?.addListener(_onPing);
  }

  void _onPing() => _frame.ripple = 0;

  @override
  void didUpdateWidget(RiftOrbit old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller?.removeListener(_onPing);
      widget.controller?.addListener(_onPing);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _ticker.stop();
      _frame
        ..intro = 1
        ..ripple = 1
        ..changed();
    } else if (!_ticker.isActive) {
      _last = Duration.zero;
      _ticker.start();
    }
  }

  void _tick(Duration now) {
    // After a pause (app in the background) carry on from where it was.
    final dt = math.min(0.05, (now - _last).inMicroseconds / Duration.microsecondsPerSecond);
    _last = now;
    final c = widget.controller;
    if (c != null) c._boost *= math.exp(-1.6 * dt);
    _speed += (widget.speed - _speed) * (1 - math.exp(-3 * dt));
    final v = _speed + (c?._boost ?? 0);
    _frame
      ..outer = (_frame.outer + dt * v * 2 * math.pi / 14) % (2 * math.pi)
      ..inner = (_frame.inner - dt * v * 2 * math.pi / 8) % (2 * math.pi)
      ..time += dt
      ..intro = math.min(1, _frame.intro + dt / 1.2)
      ..ripple = math.min(1, _frame.ripple + dt / 0.9)
      ..changed();
  }

  @override
  void dispose() {
    widget.controller?.removeListener(_onPing);
    _ticker.dispose();
    _frame.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: RepaintBoundary(child: CustomPaint(size: Size.square(widget.size), painter: _OrbitPainter(_frame, widget.color, widget.core))),
  );
}

class _OrbitPainter extends CustomPainter {
  _OrbitPainter(this.f, this.color, this.core) : super(repaint: f);
  final _OrbitFrame f;
  final Color color;
  final Color core;

  static const _deg = math.pi / 180;

  /// [f.intro] mapped to one part's own 0–1, eased.
  double _part(double from, double to, Curve curve) => curve.transform(((f.intro - from) / (to - from)).clamp(0.0, 1.0));

  @override
  void paint(Canvas canvas, Size size) {
    // Logo units: the drawing is 39.6 wide, with the orbits at 17.8 and 11.125 around the centre.
    canvas
      ..translate(size.width / 2, size.height / 2)
      ..scale(size.width / 39.6);
    // Icon-sized: heavier lines and moons, or they vanish.
    final small = size.width < 40;
    final breathe = 1 + 0.08 * math.sin(f.time * math.pi / 2);

    if (!small) {
      final glow = 26.0 * breathe;
      canvas.drawCircle(
        Offset.zero,
        glow,
        Paint()..shader = RadialGradient(colors: [color.withValues(alpha: 0.30 * f.intro), color.withValues(alpha: 0)]).createShader(Rect.fromCircle(center: Offset.zero, radius: glow)),
      );
    }

    final ring = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = small ? 2.8 : 1.5
      ..color = color;
    final moon = Paint()..color = core;
    void orbit(double turn, double r, double start, double sweep, double moonAt, double drawn, double popped) {
      canvas
        ..save()
        ..rotate(turn);
      if (drawn > 0) canvas.drawArc(Rect.fromCircle(center: Offset.zero, radius: r), start * _deg, sweep * _deg * drawn, false, ring);
      canvas
        ..drawCircle(Offset.fromDirection(moonAt * _deg, r), (small ? 2.7 : 1.7) * popped, moon)
        ..restore();
    }

    orbit(f.outer, 17.2, -110, 310, -135, _part(0, 0.8, Curves.easeInOutCubic), _part(0.65, 1, Curves.easeOutBack));
    orbit(f.inner, 11.1, 85, 280, 45, _part(0.12, 0.9, Curves.easeInOutCubic), _part(0.7, 1, Curves.easeOutBack));

    if (f.ripple < 1) {
      canvas.drawCircle(
        Offset.zero,
        4.5 + 16 * Curves.easeOut.transform(f.ripple),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.8
          ..color = color.withValues(alpha: 0.9 * (1 - f.ripple)),
      );
    }
    final r = (small ? 5.0 : 4.45) * breathe * _part(0, 0.45, Curves.easeOutBack);
    canvas
      ..drawCircle(Offset.zero, r, Paint()..color = core)
      ..drawCircle(Offset.zero, r, ring..strokeWidth = small ? 2.2 : 1.7);
  }

  @override
  bool shouldRepaint(_OrbitPainter old) => old.f != f || old.color != color || old.core != core;
}
