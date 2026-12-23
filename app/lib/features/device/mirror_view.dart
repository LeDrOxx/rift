import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../../core/theme.dart';
import 'device_keyboard.dart';
import 'video_client.dart';
import '../../core/app_icons.dart';

/// Live video + touch layer. Touches are mapped from the letterboxed view to 0..1 video coords.
class MirrorSurface extends StatefulWidget {
  const MirrorSurface({super.key, required this.video});
  final VideoClient video;
  @override
  State<MirrorSurface> createState() => _MirrorSurfaceState();
}

class _MirrorSurfaceState extends State<MirrorSurface> {
  final _pointerIds = <int, int>{};
  final _focusNode = FocusNode();

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  void _touch(PointerEvent e, String action, Size box) {
    if (action == 'down') _focusNode.requestFocus();
    final v = widget.video;
    final w = v.width, h = v.height;
    if (w == 0 || h == 0) return;
    final scale = (box.width / w < box.height / h) ? box.width / w : box.height / h;
    final vw = w * scale, vh = h * scale;
    final ox = (box.width - vw) / 2, oy = (box.height - vh) / 2;
    final x = (e.localPosition.dx - ox) / vw, y = (e.localPosition.dy - oy) / vh;
    if (action == 'down' && (x < 0 || x > 1 || y < 0 || y > 1)) return;
    if (action != 'down' && !_pointerIds.containsKey(e.pointer)) return;
    final id = _pointerIds.putIfAbsent(e.pointer, () => _pointerIds.length);
    if (action == 'up' || action == 'cancel') _pointerIds.remove(e.pointer);
    v.input({'type': 'touch', 'action': action, 'x': x.clamp(0.0, 1.0), 'y': y.clamp(0.0, 1.0), 'pointer': id});
  }

  @override
  Widget build(BuildContext context) {
    final v = widget.video;
    return Focus(
      focusNode: _focusNode,
      autofocus: true,
      onKeyEvent: (node, event) => handleHardwareKey(event, widget.video),
      child: LayoutBuilder(builder: (context, box) {
        final size = Size(box.maxWidth, box.maxHeight);
        return Stack(children: [
          Positioned.fill(
            child: Listener(
              onPointerDown: (e) => _touch(e, 'down', size),
              onPointerMove: (e) => _touch(e, 'move', size),
              onPointerUp: (e) => _touch(e, 'up', size),
              onPointerCancel: (e) => _touch(e, 'cancel', size),
              child: RTCVideoView(v.renderer, objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitContain),
            ),
          ),
          if (v.state != 'connected')
            Positioned(
              top: 8,
              left: 0,
              right: 0,
              child: Center(
                child: Chip(
                  label: ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: size.width - 80),
                    child: Text(v.state == 'failed' ? (v.error ?? 'Video failed') : 'Connecting video…', maxLines: 3),
                  ),
                  onDeleted: v.state == 'failed' ? () => v.connect(force: true).catchError((_) {}) : null,
                  deleteIcon: const AppIcon(AppIcons.refresh, size: 16),
                ),
              ),
            ),
        ]);
      }),
    );
  }
}

/// Edge-to-edge mirror with system bars hidden and auto-hiding floating controls.
class FullscreenMirror extends StatefulWidget {
  const FullscreenMirror({super.key, required this.video, required this.platform, this.onRefresh});
  final VideoClient video;
  final String platform;
  /// Restarts the capture on the Mac and reconnects (frozen or black picture).
  final Future<void> Function()? onRefresh;
  @override
  State<FullscreenMirror> createState() => _FullscreenMirrorState();
}

class _FullscreenMirrorState extends State<FullscreenMirror> {
  bool _controls = true;
  bool _keyboardOpen = false;
  Timer? _hide;

  @override
  void initState() {
    super.initState();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    _scheduleHide();
  }

  @override
  void dispose() {
    _hide?.cancel();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  void _scheduleHide() {
    _hide?.cancel();
    _hide = Timer(const Duration(seconds: 4), () => mounted ? setState(() => _controls = false) : null);
  }

  void _showControls() {
    setState(() => _controls = true);
    _scheduleHide();
  }

  void _button(String b) {
    HapticFeedback.selectionClick();
    widget.video.input({'type': 'button', 'button': b});
    _scheduleHide();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(children: [
        Positioned.fill(
          child: Column(children: [
            Expanded(child: ListenableBuilder(listenable: widget.video, builder: (_, _) => MirrorSurface(video: widget.video))),
            if (_keyboardOpen) DeviceKeyboardBar(video: widget.video, onClose: () => setState(() => _keyboardOpen = false)),
          ]),
        ),
        // Floating controls (top-right handle always reachable to bring them back).
        Positioned(
          top: MediaQuery.paddingOf(context).top + 8,
          right: 8,
          child: AnimatedOpacity(
            opacity: _controls ? 1 : 0.35,
            duration: const Duration(milliseconds: 200),
            child: _Pill(children: [
              if (_controls) ...[
                if (widget.platform == 'android' || widget.platform == 'web') _Btn(AppIcons.arrowLeft, 'Back', () => _button('back')),
                // Web preview: Home goes back to the dev server.
                _Btn(widget.platform == 'web' ? AppIcons.home : AppIcons.circle, 'Home', () => _button('home')),
                if (widget.platform != 'web') _Btn(AppIcons.layers, 'App switcher', () => _button('appSwitch')),
                _Btn(AppIcons.smartphoneRotate, 'Rotate', () => _button('rotate')),
                if (widget.onRefresh != null)
                  _Btn(AppIcons.refresh, 'Refresh video', () {
                    widget.onRefresh!();
                    _scheduleHide();
                  }),
                _Btn(_keyboardOpen ? AppIcons.keyboard : AppIcons.keyboard, 'Keyboard', () {
                  setState(() => _keyboardOpen = !_keyboardOpen);
                  _scheduleHide();
                }),
              ],
              _Btn(_controls ? AppIcons.minimize : AppIcons.moreHorizontal, _controls ? 'Exit full screen' : 'Controls', () {
                if (_controls) {
                  Navigator.of(context).pop();
                } else {
                  _showControls();
                }
              }),
            ]),
          ),
        ),
      ]),
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill({required this.children});
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => Material(
        color: RiftColors.sidebar.withValues(alpha: 0.85),
        borderRadius: BorderRadius.circular(24),
        child: Padding(padding: const EdgeInsets.symmetric(horizontal: 4), child: Row(mainAxisSize: MainAxisSize.min, children: children)),
      );
}

class _Btn extends StatelessWidget {
  const _Btn(this.icon, this.tooltip, this.onTap);
  final AppIconData icon;
  final String tooltip;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => IconButton(tooltip: tooltip, icon: AppIcon(icon, size: 22), onPressed: onTap, color: Colors.white);
}
