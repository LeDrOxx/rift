import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/pip.dart';
import '../../core/theme.dart';

/// Rift inside Android's floating window. Same layout as `ChatPipFrame` in `ChatPip.swift` (iOS).
class PipView extends StatefulWidget {
  const PipView({super.key, required this.snapshot});
  final PipSnapshot? snapshot;
  @override
  State<PipView> createState() => _PipViewState();
}

class _PipViewState extends State<PipView> {
  late final Timer _second = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));

  @override
  void initState() {
    super.initState();
    _second;
  }

  @override
  void dispose() {
    _second.cancel();
    super.dispose();
  }

  static String _elapsed(DateTime since) {
    final d = DateTime.now().difference(since);
    return d.inMinutes > 0 ? '${d.inMinutes}m ${d.inSeconds % 60}s' : '${d.inSeconds < 0 ? 0 : d.inSeconds}s';
  }

  static Color _tint(PipTone t) => switch (t) {
        PipTone.waiting => RiftColors.warning,
        PipTone.done => RiftColors.added,
        PipTone.error => RiftColors.error,
        PipTone.offline => RiftColors.textDim,
        PipTone.working => RiftColors.accentText,
      };

  @override
  Widget build(BuildContext context) {
    final s = widget.snapshot;
    if (s == null) return const ColoredBox(color: RiftColors.bg);
    final since = s.since;
    final tint = _tint(s.tone);
    return Material(
      color: RiftColors.bg,
      // Laid out at one size and scaled, so it looks the same however large the window is.
      child: MediaQuery.withNoTextScaling(
        child: FittedBox(
          child: SizedBox(
            width: 300,
            height: 224,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 9, 14, 11),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Expanded(child: Text(s.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, height: 1.3, color: RiftColors.textDim))),
                  if (since != null) ...[
                    const SizedBox(width: 10),
                    Text(_elapsed(since), style: const TextStyle(fontSize: 13, height: 1.3, color: RiftColors.textDim, fontFeatures: [FontFeature.tabularFigures()])),
                  ],
                ]),
                const SizedBox(height: 2),
                Row(children: [
                  Container(width: 9, height: 9, decoration: BoxDecoration(color: tint, shape: BoxShape.circle)),
                  const SizedBox(width: 9),
                  Expanded(child: Text(s.status, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 18, height: 1.3, fontWeight: FontWeight.w600, color: tint))),
                ]),
                const SizedBox(height: 7),
                Expanded(
                  // A new message fades in, so it's noticed.
                  child: TweenAnimationBuilder<double>(
                    key: ValueKey(s.message),
                    tween: Tween(begin: 0.1, end: 1),
                    duration: const Duration(milliseconds: 300),
                    builder: (_, v, child) => Opacity(opacity: v, child: child),
                    child: _Message(text: s.text, fromStart: s.fromStart),
                  ),
                ),
                if (s.files.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Container(height: 1, color: RiftColors.border),
                  const SizedBox(height: 6),
                  for (final f in s.files) _FileRow(f),
                  if (s.moreFiles > 0)
                    SizedBox(height: 19, child: Text('+${s.moreFiles} more file${s.moreFiles == 1 ? '' : 's'}', style: const TextStyle(fontSize: 13, height: 1.3, color: RiftColors.textDim))),
                ],
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

/// The message in whole lines, so none is cut in half: its newest lines, or its start once done.
class _Message extends StatelessWidget {
  const _Message({required this.text, required this.fromStart});
  final String text;
  final bool fromStart;

  static const _line = 19.5;

  @override
  Widget build(BuildContext context) {
    if (text.isEmpty) return const SizedBox.expand();
    final style = DefaultTextStyle.of(context).style.merge(const TextStyle(fontSize: 15, height: _line / 15, color: RiftColors.text));
    return LayoutBuilder(builder: (context, box) {
      final lines = (box.maxHeight / _line).floor().clamp(1, 20);
      final painter = TextPainter(text: TextSpan(text: text, style: style), textDirection: Directionality.of(context), maxLines: lines)..layout(maxWidth: box.maxWidth);
      final cut = painter.didExceedMaxLines;
      painter.dispose();
      if (cut && fromStart && lines > 1) {
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(text, maxLines: lines - 1, overflow: TextOverflow.ellipsis, style: style),
          const SizedBox(
            height: _line,
            child: Text('Open Rift to read more', style: TextStyle(fontSize: 13, height: _line / 13, fontWeight: FontWeight.w500, color: RiftColors.accentText)),
          ),
        ]);
      }
      return Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          height: cut ? lines * _line : null,
          child: SingleChildScrollView(
            reverse: !fromStart,
            physics: const NeverScrollableScrollPhysics(),
            child: Text(text, style: style),
          ),
        ),
      );
    });
  }
}

class _FileRow extends StatelessWidget {
  const _FileRow(this.file);
  final PipFile file;

  @override
  Widget build(BuildContext context) {
    Widget count(String s, Color c) => Padding(padding: const EdgeInsets.only(left: 7), child: Text(s, style: TextStyle(fontSize: 13, height: 1.3, fontFamily: 'monospace', color: c)));
    return SizedBox(
      height: 19,
      child: Row(children: [
        Expanded(child: Text(file.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14, height: 1.3, fontWeight: FontWeight.w500, color: RiftColors.text))),
        if (file.added > 0) count('+${file.added}', RiftColors.added),
        if (file.removed > 0) count('−${file.removed}', RiftColors.removed),
      ]),
    );
  }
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
          if (small) ValueListenableBuilder(valueListenable: pip.snapshot, builder: (_, s, _) => PipView(snapshot: s)),
        ]);
      },
    );
  }
}
