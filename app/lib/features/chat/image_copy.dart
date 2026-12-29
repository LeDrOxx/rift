import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/app_icons.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import 'device_files.dart';

const _clipboard = MethodChannel('rift/clipboard');

/// Shown when an image can't be copied, whatever the reason.
const copyImageError = "Couldn't copy this image";

/// Puts an image on the phone's clipboard. PNG, JPEG and GIF are copied as they are; other formats
/// become PNG, since many apps can't paste them.
Future<void> copyImage(Uint8List bytes) async {
  var type = sniffImage(bytes);
  if (type == null || type == 'image/webp') {
    final codec = await ui.instantiateImageCodec(bytes);
    try {
      bytes = await _png((await codec.getNextFrame()).image);
    } finally {
      codec.dispose();
    }
    type = 'image/png';
  }
  await _clipboard.invokeMethod<void>('writeImage', {'bytes': bytes, 'type': type});
}

Future<Uint8List> _png(ui.Image image) async {
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  } finally {
    image.dispose();
  }
}

/// The picture an [ImageProvider] shows, as PNG: for web images, whose bytes Flutter doesn't keep.
Future<Uint8List> pngOf(ImageProvider provider) {
  final done = Completer<Uint8List>();
  final stream = provider.resolve(ImageConfiguration.empty);
  late final ImageStreamListener listener;
  listener = ImageStreamListener(
    (info, _) {
      stream.removeListener(listener);
      if (!done.isCompleted) done.complete(_png(info.image.clone()));
      info.dispose();
    },
    onError: (e, stack) {
      stream.removeListener(listener);
      if (!done.isCompleted) done.completeError(e, stack);
    },
  );
  stream.addListener(listener);
  return done.future;
}

/// Offers "Copy image" on a long press.
class CopyableImage extends StatelessWidget {
  const CopyableImage({super.key, required this.bytes, required this.child});
  final FutureOr<Uint8List> Function() bytes;
  final Widget child;

  Future<void> _menu(BuildContext context, Offset at) async {
    HapticFeedback.selectionClick();
    final overlay = Navigator.of(context).overlay!.context.findRenderObject()! as RenderBox;
    final copy = await showMenu<bool>(
      context: context,
      position: RelativeRect.fromRect(overlay.globalToLocal(at) & Size.zero, Offset.zero & overlay.size),
      items: const [
        PopupMenuItem(
          value: true,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [AppIcon(AppIcons.copy, size: 18, color: RiftColors.textDim), SizedBox(width: 12), Text('Copy image')],
          ),
        ),
      ],
    );
    if (copy != true) return;
    try {
      await copyImage(await bytes());
      if (!context.mounted) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(const SnackBar(content: Text('Image copied'), duration: Duration(seconds: 1)));
    } catch (_) {
      if (context.mounted) showError(context, copyImageError);
    }
  }

  @override
  Widget build(BuildContext context) => GestureDetector(onLongPressStart: (d) => _menu(context, d.globalPosition), child: child);
}

/// "Copy image" for full-size views: an icon, or a labelled button when [label] is set. Turns into
/// a check once copied.
class CopyImageButton extends StatefulWidget {
  const CopyImageButton({super.key, required this.bytes, this.label = false});
  final FutureOr<Uint8List> Function() bytes;
  final bool label;
  @override
  State<CopyImageButton> createState() => _CopyImageButtonState();
}

class _CopyImageButtonState extends State<CopyImageButton> {
  bool _busy = false;
  bool _copied = false;
  Timer? _reset;

  @override
  void dispose() {
    _reset?.cancel();
    super.dispose();
  }

  Future<void> _copy() async {
    setState(() => _busy = true);
    try {
      await copyImage(await widget.bytes());
      if (!mounted) return;
      HapticFeedback.selectionClick();
      _copied = true;
      _reset?.cancel();
      _reset = Timer(const Duration(milliseconds: 1200), () {
        if (mounted) setState(() => _copied = false);
      });
    } catch (_) {
      if (mounted) showError(context, copyImageError);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final icon = AppIcon(_copied ? AppIcons.check : AppIcons.copy, size: widget.label ? 16 : 20, color: _copied ? RiftColors.added : RiftColors.text);
    final onPressed = _busy ? null : _copy;
    if (!widget.label) return IconButton(tooltip: 'Copy image', icon: icon, onPressed: onPressed);
    return FilledButton.icon(
      style: FilledButton.styleFrom(
        backgroundColor: RiftColors.panel,
        foregroundColor: RiftColors.text,
        disabledBackgroundColor: RiftColors.panel,
        side: const BorderSide(color: RiftColors.border),
      ),
      onPressed: onPressed,
      icon: icon,
      label: Text(_copied ? 'Copied' : 'Copy image'),
    );
  }
}
