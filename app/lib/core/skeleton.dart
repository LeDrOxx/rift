import 'package:material_ui/material_ui.dart';

import 'theme.dart';

/// Placeholders shaped like the content that is loading. Use them wherever a screen, list or file is
/// being fetched; a spinner stays right for an action in progress (inside a button, over the camera…).
///
/// [Skeleton] sweeps a soft highlight over the [Bone]s in [child]. It fades in after a moment, so
/// something that loads at once doesn't flash.
class Skeleton extends StatefulWidget {
  const Skeleton({super.key, required this.child});
  final Widget child;
  @override
  State<Skeleton> createState() => _SkeletonState();
}

class _SkeletonState extends State<Skeleton> with SingleTickerProviderStateMixin {
  late final _sweep = AnimationController(vsync: this, duration: const Duration(milliseconds: 1600));
  bool _still = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _still = MediaQuery.disableAnimationsOf(context);
    if (_still) {
      _sweep.stop();
    } else if (!_sweep.isAnimating) {
      _sweep.repeat();
    }
  }

  @override
  void dispose() {
    _sweep.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Semantics(
    label: 'Loading',
    child: ExcludeSemantics(
      child: IgnorePointer(
        child: TweenAnimationBuilder<double>(
          tween: Tween(begin: _still ? 1 : 0, end: 1),
          duration: const Duration(milliseconds: 350),
          curve: const Interval(0.35, 1, curve: Curves.easeOut),
          builder: (context, v, child) => Opacity(opacity: v, child: child),
          child: _still
              ? widget.child
              : RepaintBoundary(
                  child: AnimatedBuilder(
                    animation: _sweep,
                    child: widget.child,
                    builder: (context, child) => ShaderMask(
                      // Only over what the bones paint.
                      blendMode: BlendMode.srcATop,
                      shaderCallback: (r) {
                        final x = -2 + 4 * _sweep.value;
                        return LinearGradient(
                          begin: Alignment(x - 0.8, -0.2),
                          end: Alignment(x + 0.8, 0.2),
                          colors: const [Color(0x00FFFFFF), Color(0x1FFFFFFF), Color(0x00FFFFFF)],
                        ).createShader(r);
                      },
                      child: child,
                    ),
                  ),
                ),
        ),
      ),
    ),
  );
}

/// One grey shape. Without a size it fills the space it's given.
class Bone extends StatelessWidget {
  const Bone({super.key, this.width, this.height, this.radius = 5});
  final double? width;
  final double? height;
  final double radius;
  @override
  Widget build(BuildContext context) => SizedBox(
    width: width,
    height: height,
    child: DecoratedBox(decoration: BoxDecoration(color: RiftColors.border, borderRadius: BorderRadius.circular(radius))),
  );
}

/// A line of text taking [fraction] of the available width.
class _Line extends StatelessWidget {
  const _Line(this.fraction, {this.height = 11});
  final double fraction;
  final double height;
  @override
  Widget build(BuildContext context) => FractionallySizedBox(
    alignment: Alignment.centerLeft,
    widthFactor: fraction,
    child: Bone(height: height),
  );
}

/// Lays [children] out at their own height: clipped when the space is shorter, usable inside a list.
class _Fit extends StatelessWidget {
  const _Fit({required this.children, this.padding = EdgeInsets.zero, this.bottom = false});
  final List<Widget> children;
  final EdgeInsets padding;
  final bool bottom;
  @override
  Widget build(BuildContext context) => Skeleton(
    child: SingleChildScrollView(
      primary: false,
      reverse: bottom,
      physics: const NeverScrollableScrollPhysics(),
      padding: padding,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: children),
    ),
  );
}

/// Rows of a list: an optional [leading] square of that size, a title and an optional second line.
class SkeletonList extends StatelessWidget {
  const SkeletonList({super.key, this.rows = 8, this.rowHeight = 48, this.leading, this.leadingRadius = 6, this.gap = 16, this.subtitle = false, this.inset = 16});
  final int rows;
  final double rowHeight;
  final double? leading;
  final double leadingRadius;
  final double gap;
  final bool subtitle;
  final double inset;

  static const _titles = [0.46, 0.62, 0.38, 0.54, 0.7, 0.42];
  static const _subtitles = [0.72, 0.5, 0.64, 0.82, 0.56];

  @override
  Widget build(BuildContext context) => _Fit(
    children: [
      for (var i = 0; i < rows; i++)
        Container(
          height: rowHeight,
          padding: EdgeInsets.symmetric(horizontal: inset),
          child: Row(children: [
            if (leading != null) ...[Bone(width: leading, height: leading, radius: leadingRadius), SizedBox(width: gap)],
            Expanded(
              child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                _Line(_titles[i % _titles.length], height: 12),
                if (subtitle) ...[const SizedBox(height: 8), _Line(_subtitles[i % _subtitles.length], height: 9)],
              ]),
            ),
          ]),
        ),
    ],
  );
}

/// Lines of source code, a diff or terminal output.
class SkeletonCode extends StatelessWidget {
  const SkeletonCode({super.key});
  // (indent, width) of each line; zero width is a blank line.
  static const _lines = [(0, 0.5), (0, 0.38), (0, 0.0), (0, 0.6), (1, 0.45), (1, 0.62), (2, 0.4), (2, 0.52), (1, 0.12), (0, 0.06), (0, 0.0), (0, 0.44), (1, 0.7), (1, 0.34), (2, 0.48), (1, 0.1)];
  @override
  Widget build(BuildContext context) => _Fit(
    padding: const EdgeInsets.all(14),
    children: [
      for (var i = 0; i < 32; i++)
        Padding(
          padding: EdgeInsets.only(left: 18.0 * _lines[i % _lines.length].$1, bottom: 10),
          child: _lines[i % _lines.length].$2 == 0 ? const SizedBox(height: 10) : _Line(_lines[i % _lines.length].$2, height: 10),
        ),
    ],
  );
}

/// A page of prose: headings and paragraphs.
class SkeletonDocument extends StatelessWidget {
  const SkeletonDocument({super.key});
  @override
  Widget build(BuildContext context) => _Fit(
    padding: const EdgeInsets.all(16),
    children: [
      for (var i = 0; i < 4; i++) ...[
        _Line(i == 0 ? 0.6 : 0.4, height: i == 0 ? 20 : 15),
        const SizedBox(height: 16),
        for (final w in const [1.0, 0.94, 0.98, 0.55]) Padding(padding: const EdgeInsets.only(bottom: 10), child: _Line(w)),
        const SizedBox(height: 18),
      ],
    ],
  );
}

/// A picture, centered in the space it will fill.
class SkeletonImage extends StatelessWidget {
  const SkeletonImage({super.key});
  @override
  Widget build(BuildContext context) => const Skeleton(
    child: Padding(
      padding: EdgeInsets.all(16),
      child: Center(child: AspectRatio(aspectRatio: 4 / 3, child: Bone(radius: 10))),
    ),
  );
}

/// A conversation: [turns] prompts, each with its reply, resting at the bottom like the chat does.
class SkeletonChat extends StatelessWidget {
  const SkeletonChat({super.key, this.turns = 4, this.padding = const EdgeInsets.fromLTRB(14, 14, 14, 8)});
  final int turns;
  final EdgeInsets padding;
  static const _replies = [
    [0.92, 0.97, 0.6],
    [0.88, 0.45],
    [0.95, 0.9, 0.98, 0.35],
  ];
  @override
  Widget build(BuildContext context) => _Fit(
    bottom: true,
    padding: padding,
    children: [
      for (var i = 0; i < turns; i++) ...[
        FractionallySizedBox(
          alignment: Alignment.centerRight,
          widthFactor: i.isEven ? 0.62 : 0.44,
          child: Bone(height: i.isEven ? 58 : 40, radius: 14),
        ),
        const SizedBox(height: 18),
        for (final w in _replies[i % _replies.length]) Padding(padding: const EdgeInsets.only(bottom: 10), child: _Line(w)),
        const SizedBox(height: 14),
      ],
    ],
  );
}
