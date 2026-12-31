import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'theme.dart';

/// Pinch to zoom a scrolling list like a page. It's laid out as wide and tall as it looks from that
/// distance, so zooming out fits more on the screen and gives wide tables room, rather than just
/// making the text small.
class PinchZoom extends StatefulWidget {
  const PinchZoom({super.key, required this.controller, required this.child});

  /// The list's own controller. The list is `reverse: true`: offset 0 is its bottom.
  final ScrollController controller;
  final Widget child;

  /// Narrower than at [max], rows would run out of width.
  static const min = 0.35, max = 1.5;

  @override
  State<PinchZoom> createState() => _PinchZoomState();
}

class _PinchZoomState extends State<PinchZoom> {
  double _zoom = 1;
  double _from = 1;
  bool _pinching = false;
  bool _label = false;
  Timer? _hide;

  @override
  void dispose() {
    _hide?.cancel();
    super.dispose();
  }

  void _start() {
    _hide?.cancel();
    _from = _zoom;
    setState(() {
      _pinching = true;
      _label = true;
    });
  }

  void _update(double scale, Offset focal) {
    var next = (_from * scale).clamp(PinchZoom.min, PinchZoom.max).toDouble();
    if ((next - 1).abs() < 0.04) next = 1;
    _set(next, (context.size?.height ?? 0) - focal.dy);
  }

  /// Zooms around a point [fromBottom] above the list's bottom edge, which stays about where it is.
  void _set(double next, double fromBottom) {
    if (next == _zoom) return;
    if (next == 1) unawaited(HapticFeedback.selectionClick());
    final c = widget.controller;
    if (c.hasClients) {
      final to = c.position.pixels + fromBottom / _zoom - fromBottom / next;
      c.position.correctPixels(to < 0 ? 0 : to);
    }
    setState(() => _zoom = next);
  }

  void _end() {
    setState(() => _pinching = false);
    // Gone soon after, so it isn't in the way of a screenshot.
    _hide?.cancel();
    _hide = Timer(const Duration(milliseconds: 1800), () => setState(() => _label = false));
  }

  void _reset() {
    _set(1, 0);
    _end();
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final scroll = ScrollConfiguration.of(context);
    return Stack(children: [
      Positioned.fill(
        child: RawGestureDetector(
          gestures: {
            _Pinch: GestureRecognizerFactoryWithHandlers<_Pinch>(_Pinch.new, (r) => r
              ..onStart = _start
              ..onUpdate = _update
              ..onEnd = _end),
          },
          child: LayoutBuilder(
            builder: (context, box) => FittedBox(
              fit: BoxFit.fill,
              child: SizedBox(
                width: box.maxWidth / _zoom,
                height: box.maxHeight / _zoom,
                child: MediaQuery(
                  // Bubbles size themselves by the screen's width.
                  data: media.copyWith(size: media.size / _zoom),
                  // Two fingers zoom; they don't scroll too.
                  child: ScrollConfiguration(behavior: _pinching ? scroll.copyWith(physics: const NeverScrollableScrollPhysics()) : scroll, child: widget.child),
                ),
              ),
            ),
          ),
        ),
      ),
      Positioned(
        top: 10,
        left: 0,
        right: 0,
        child: IgnorePointer(
          ignoring: !_label || _zoom == 1,
          child: AnimatedOpacity(
            opacity: _label ? 1 : 0,
            duration: const Duration(milliseconds: 180),
            child: Center(
              child: Material(
                color: RiftColors.panel,
                shape: const StadiumBorder(side: BorderSide(color: RiftColors.border)),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: _reset,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                    child: Text.rich(TextSpan(children: [
                      TextSpan(text: '${(_zoom * 100).round()}%'),
                      if (_zoom != 1) const TextSpan(text: '   Reset', style: TextStyle(color: RiftColors.accentText, fontWeight: FontWeight.w600)),
                    ]), style: const TextStyle(fontSize: 13, color: RiftColors.text)),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ]);
  }
}

/// Two fingers anywhere on the list. A plain scale recognizer isn't enough: the first finger has
/// often started scrolling already, so this keeps following fingers another gesture has won.
class _Pinch extends OneSequenceGestureRecognizer {
  VoidCallback? onStart, onEnd;
  void Function(double scale, Offset focal)? onUpdate;

  final _at = <int, Offset>{};
  double? _distance;

  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    _at[event.pointer] = event.localPosition;
    if (_at.length != 2) return;
    // Neither finger is a tap or a long press any more.
    resolve(GestureDisposition.accepted);
    _distance = _spread.clamp(1, double.infinity);
    onStart?.call();
  }

  double get _spread => (_at.values.first - _at.values.elementAt(1)).distance;

  @override
  void handleEvent(PointerEvent event) {
    if (!_at.containsKey(event.pointer)) return;
    if (event is PointerMoveEvent) {
      _at[event.pointer] = event.localPosition;
      if (_distance != null) onUpdate?.call(_spread / _distance!, (_at.values.first + _at.values.elementAt(1)) / 2);
    } else if (event is PointerUpEvent || event is PointerCancelEvent) {
      final two = _at.keys.take(2).contains(event.pointer);
      _at.remove(event.pointer);
      if (two && _distance != null) {
        _distance = null;
        onEnd?.call();
      }
      stopTrackingPointer(event.pointer);
    }
  }

  @override
  void didStopTrackingLastPointer(int pointer) => resolve(GestureDisposition.rejected);

  @override
  String get debugDescription => 'pinch';
}
