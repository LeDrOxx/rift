import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/skeleton.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import '../changes/changes_tab.dart';
import '../changes/code_view.dart';
import 'chat_controller.dart';
import 'composer.dart';
import 'image_copy.dart';
import '../../core/app_icons.dart';

/// Previews of what was sent with a prompt: image thumbnails that open full screen, phone files
/// (PDFs open in the system viewer, text in the code viewer) and project files (the file viewer).

class AttachmentRef {
  AttachmentRef.fromJson(Map j)
    : ref = j['ref'] as String,
      kind = j['kind'] as String? ?? 'image',
      name = j['name'] as String? ?? 'attachment',
      mediaType = j['mediaType'] as String? ?? '',
      size = (j['size'] as num?)?.toInt() ?? 0;
  final String ref;
  final String kind; // image | pdf | text
  final String name;
  final String mediaType;
  final int size;
  bool get isImage => kind == 'image';
}

List<AttachmentRef> attachmentRefs(Object? raw) => [
  for (final a in (raw as List?) ?? const []) if (a is Map && a['ref'] is String) AttachmentRef.fromJson(a),
];

/// Attachments row at the top of a sent user message.
class SentAttachments extends StatelessWidget {
  const SentAttachments({super.key, required this.chat, required this.refs, required this.files, required this.legacyUploads, required this.legacyImages});
  final ChatController chat;
  final List<AttachmentRef> refs;
  final List<Attachment> files;

  /// Older messages without refs only know names and an image count.
  final List<String> legacyUploads;
  final int legacyImages;

  @override
  Widget build(BuildContext context) {
    final images = refs.where((r) => r.isImage).toList();
    final others = refs.where((r) => !r.isImage).toList();
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final (i, r) in images.indexed)
          _Thumb(
            chat: chat,
            image: r,
            onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(fullscreenDialog: true, builder: (_) => ImageViewerScreen(chat: chat, images: images, initial: i))),
          ),
        if (refs.isEmpty && legacyImages > 0) AttachmentPill(icon: AppIcons.image, label: legacyImages == 1 ? '1 image' : '$legacyImages images'),
        for (final r in others)
          InkWell(
            borderRadius: BorderRadius.circular(7),
            onTap: () => openPhoneFile(context, chat, r),
            child: AttachmentPill(icon: r.kind == 'pdf' ? AppIcons.filePdf : AppIcons.file, label: r.name),
          ),
        if (refs.isEmpty)
          for (final u in legacyUploads) AttachmentPill(icon: u.toLowerCase().endsWith('.pdf') ? AppIcons.filePdf : AppIcons.file, label: u),
        for (final f in files)
          InkWell(
            borderRadius: BorderRadius.circular(7),
            onTap: f.dir ? null : () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => FileScreen(project: chat.project, path: f.path))),
            child: FileChip(file: f),
          ),
      ],
    );
  }
}

/// Small thumbnails of the images a tool returned, under its row; tap for full screen.
class ToolImages extends StatelessWidget {
  const ToolImages({super.key, required this.chat, required this.images});
  final ChatController chat;
  final List<AttachmentRef> images;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 4, bottom: 4),
    child: Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final (i, r) in images.indexed)
          _Thumb(
            chat: chat,
            image: r,
            size: 60,
            onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(fullscreenDialog: true, builder: (_) => ImageViewerScreen(chat: chat, images: images, initial: i))),
          ),
      ],
    ),
  );
}

class _Thumb extends StatelessWidget {
  const _Thumb({required this.chat, required this.image, required this.onTap, this.size = 72});
  final double size;
  final ChatController chat;
  final AttachmentRef image;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => GestureDetector(
    onTap: onTap,
    child: ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: Container(
        width: size,
        height: size,
        color: RiftColors.border.withValues(alpha: 0.5),
        child: FutureBuilder<Uint8List>(
          future: chat.attachmentBytes(image.ref),
          builder: (context, snap) {
            if (snap.hasError) return const AppIcon(AppIcons.imageBroken, size: 22, color: RiftColors.textDim);
            if (!snap.hasData) return const Skeleton(child: Bone(radius: 0));
            return CopyableImage(
              bytes: () => snap.data!,
              child: Image.memory(snap.data!, width: size, height: size, fit: BoxFit.cover, cacheWidth: 216, gaplessPlayback: true, semanticLabel: image.name),
            );
          },
        ),
      ),
    ),
  );
}

/// Swipeable, pinch-to-zoom view of a message's images.
class ImageViewerScreen extends StatefulWidget {
  const ImageViewerScreen({super.key, required this.chat, required this.images, this.initial = 0});
  final ChatController chat;
  final List<AttachmentRef> images;
  final int initial;
  @override
  State<ImageViewerScreen> createState() => _ImageViewerScreenState();
}

class _ImageViewerScreenState extends State<ImageViewerScreen> {
  late final _pages = PageController(initialPage: widget.initial);
  late int _index = widget.initial;

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Colors.black,
    appBar: AppBar(
      backgroundColor: Colors.black,
      foregroundColor: Colors.white,
      title: Text(widget.images.length > 1 ? '${_index + 1} of ${widget.images.length}' : widget.images[_index].name, style: const TextStyle(fontSize: 15)),
      actions: [
        // Keyed, so another page doesn't show this one's check.
        CopyImageButton(key: ValueKey(_index), bytes: () => widget.chat.attachmentBytes(widget.images[_index].ref)),
      ],
    ),
    body: PageView.builder(
      controller: _pages,
      itemCount: widget.images.length,
      onPageChanged: (i) => setState(() => _index = i),
      itemBuilder: (context, i) => FutureBuilder<Uint8List>(
        future: widget.chat.attachmentBytes(widget.images[i].ref),
        builder: (context, snap) {
          if (snap.hasError) return Center(child: Text('${snap.error}', style: const TextStyle(color: Colors.white70)));
          if (!snap.hasData) return const SkeletonImage();
          return CopyableImage(
            bytes: () => snap.data!,
            child: InteractiveViewer(maxScale: 6, child: Center(child: Image.memory(snap.data!, gaplessPlayback: true))),
          );
        },
      ),
    ),
  );
}

/// PDFs open in the system viewer (Quick Look on iOS, the default PDF app on Android); text files in
/// the code viewer.
Future<void> openPhoneFile(BuildContext context, ChatController chat, AttachmentRef r) async {
  if (r.kind == 'text') {
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => _TextAttachmentScreen(chat: chat, file: r)));
    return;
  }
  try {
    final bytes = await chat.attachmentBytes(r.ref);
    final dir = Directory('${(await getTemporaryDirectory()).path}/attachments/${r.ref}');
    await dir.create(recursive: true);
    final safe = r.name.replaceAll(RegExp(r'[/\\:\x00-\x1f]'), '_');
    final file = File('${dir.path}/${safe.isEmpty ? 'attachment' : safe}');
    await file.writeAsBytes(bytes, flush: true);
    final res = await OpenFilex.open(file.path, type: r.mediaType.isEmpty ? null : r.mediaType);
    if (res.type != ResultType.done && context.mounted) {
      showError(context, res.type == ResultType.noAppToOpen ? 'No app on this phone can open ${r.name}' : 'Could not open ${r.name}');
    }
  } catch (e) {
    if (context.mounted) showError(context, e);
  }
}

class _TextAttachmentScreen extends StatelessWidget {
  const _TextAttachmentScreen({required this.chat, required this.file});
  final ChatController chat;
  final AttachmentRef file;
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(file.name, style: const TextStyle(fontSize: 15))),
    body: FutureBuilder<Uint8List>(
      future: chat.attachmentBytes(file.ref),
      builder: (context, snap) {
        if (snap.hasError) return Center(child: Text('${snap.error}', style: const TextStyle(color: RiftColors.error)));
        if (!snap.hasData) return const SkeletonCode();
        return CodeView(content: utf8.decode(snap.data!, allowMalformed: true), path: file.name);
      },
    ),
  );
}
