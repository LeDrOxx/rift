import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';

import '../../core/pip.dart';
import 'chat_controller.dart';

/// Picking, photographing and pasting files from the phone itself (as opposed to project files on
/// the Mac). Everything becomes an [Upload]: images Claude accepts (PNG, JPEG, GIF, WebP), PDFs, or
/// UTF-8 text. Same rules on iOS and Android.

const maxImages = 8;
const maxOtherUploads = 5;

/// Per file, and for one message overall. Base64 adds a third, and the agent's socket takes 16 MB.
const _maxFileBytes = 10 * 1024 * 1024;
const maxMessageBytes = 11 * 1024 * 1024;

/// Images this big (raw, before compression) are refused outright.
const _maxRawImageBytes = 80 * 1024 * 1024;

/// Claude's API takes images up to 5 MB of base64. Images over this, or in formats it can't read,
/// are recompressed natively like the photo picker does (long side ≤ 2048, JPEG 85%).
const _maxImageBytes = 3700 * 1024;

class UploadError implements Exception {
  UploadError(this.message);
  final String message;
  @override
  String toString() => message;
}

final _imagePicker = ImagePicker();
const _clipboard = MethodChannel('rift/clipboard');

/// Photos from the library. The system picker needs no photo-library permission.
Future<List<Upload>> pickPhotos({int limit = maxImages}) async {
  final picked = await PipService.instance.hold(() => _imagePicker.pickMultiImage(maxWidth: 2048, maxHeight: 2048, imageQuality: 85, limit: limit, requestFullMetadata: false));
  return [for (final f in picked.take(limit)) await _fromBytes(f.name, await f.readAsBytes())];
}

Future<Upload?> takePhoto() async {
  final f = await PipService.instance.hold(() => _imagePicker.pickImage(source: ImageSource.camera, maxWidth: 2048, maxHeight: 2048, imageQuality: 85, requestFullMetadata: false));
  if (f == null) return null;
  return _fromBytes(_photoName('jpg'), await f.readAsBytes());
}

/// Any file from the Files app (iOS) or the system document picker (Android).
Future<List<Upload>> pickDeviceFiles() async {
  final picked = await PipService.instance.hold(() => FilePicker.pickFiles());
  final out = <Upload>[];
  for (final f in picked) {
    final size = await f.length();
    final limit = _looksLikeImage(f.name) ? _maxRawImageBytes : _maxFileBytes;
    if (size != null && size > limit) throw UploadError('${f.name} is too large (max ${limit ~/ (1024 * 1024)} MB)');
    out.add(await _fromBytes(f.name, await f.readAsBytes()));
  }
  return out;
}

/// Identifies the image on the clipboard (it changes with every copy), or null when there is none.
/// Only checks types, so it never shows a paste prompt.
Future<int?> clipboardImageId() async {
  try {
    return await _clipboard.invokeMethod<int>('imageId');
  } catch (_) {
    return null;
  }
}

/// The clipboard image, if any, already compressed natively the way the photo picker does it.
Future<Upload?> pasteImage() async {
  final bytes = await _clipboard.invokeMethod<Uint8List>('readImage');
  if (bytes == null || bytes.isEmpty) return null;
  return _fromBytes(_photoName('jpg'), bytes);
}

/// Called with an image pasted from the iOS keyboard's own suggestion, while accepted (below).
void onKeyboardImage(void Function(Future<Upload> Function() read) attach) {
  _clipboard.setMethodCallHandler((call) async {
    if (call.method != 'imagePasted') return;
    final bytes = call.arguments as Uint8List?;
    attach(() async {
      if (bytes == null || bytes.isEmpty) throw UploadError("Couldn't read the copied image");
      return _fromBytes(_photoName('jpg'), bytes);
    });
  });
}

/// Whether the iOS keyboard may paste images right now. Android keyboards use [fromKeyboard].
Future<void> acceptKeyboardImages(bool accept) async {
  try {
    await _clipboard.invokeMethod<void>('acceptKeyboardImages', accept);
  } catch (_) {
    // Not implemented on Android.
  }
}

/// Content a keyboard inserts (Android keyboards paste clipboard images and GIFs this way).
Future<Upload?> fromKeyboard(KeyboardInsertedContent c) async {
  final bytes = c.data;
  if (bytes == null || bytes.isEmpty) return null;
  final name = Uri.tryParse(c.uri)?.pathSegments.lastOrNull;
  return _fromBytes(name != null && name.contains('.') ? name : _photoName(_extOf(c.mimeType) ?? 'png'), bytes);
}

/// Mime types offered to keyboards for insertion.
const keyboardMimeTypes = ['image/png', 'image/jpeg', 'image/gif', 'image/webp', 'image/heic', 'image/heif', 'image/bmp'];

String _photoName(String ext) {
  final t = DateTime.now();
  String two(int n) => n.toString().padLeft(2, '0');
  return 'image-${t.year}${two(t.month)}${two(t.day)}-${two(t.hour)}${two(t.minute)}${two(t.second)}.$ext';
}

String? _extOf(String mime) => switch (mime) {
  'image/png' => 'png',
  'image/jpeg' => 'jpg',
  'image/gif' => 'gif',
  'image/webp' => 'webp',
  _ => null,
};

/// Image type from the file's first bytes; names lie and pasted data has none.
String? sniffImage(Uint8List b) {
  bool at(int i, List<int> sig) => b.length >= i + sig.length && [for (var k = 0; k < sig.length; k++) b[i + k] == sig[k]].every((x) => x);
  if (at(0, [0x89, 0x50, 0x4E, 0x47])) return 'image/png';
  if (at(0, [0xFF, 0xD8, 0xFF])) return 'image/jpeg';
  if (at(0, [0x47, 0x49, 0x46, 0x38])) return 'image/gif';
  if (at(0, [0x52, 0x49, 0x46, 0x46]) && at(8, [0x57, 0x45, 0x42, 0x50])) return 'image/webp';
  return null;
}

const _otherImageExts = {'heic', 'heif', 'bmp', 'tif', 'tiff', 'ico'};

bool _looksLikeImage(String name) {
  final ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
  return _otherImageExts.contains(ext) || const {'png', 'jpg', 'jpeg', 'gif', 'webp'}.contains(ext);
}

Future<Upload> _fromBytes(String name, Uint8List bytes) async {
  final ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
  final image = sniffImage(bytes);
  if (image != null || _otherImageExts.contains(ext)) {
    if (bytes.length > _maxRawImageBytes) throw UploadError('$name is too large (max 80 MB)');
    if (image != null && bytes.length <= _maxImageBytes) return Upload(name, image, bytes);
    return _compress(name, bytes);
  }
  if (bytes.length > _maxFileBytes) throw UploadError('$name is too large (max 10 MB)');
  if (ext == 'pdf' || (bytes.length > 4 && ascii.decode(bytes.sublist(0, 4), allowInvalid: true) == '%PDF')) {
    return Upload(name, 'application/pdf', bytes);
  }
  // Anything else must be text Claude can read.
  try {
    final text = utf8.decode(bytes);
    if (text.contains('\u0000')) throw const FormatException();
  } on FormatException {
    throw UploadError("Can't attach $name: only images, PDFs and text files are supported");
  }
  return Upload(name, 'text/plain', bytes);
}

/// Downscales and re-encodes as JPEG natively (also converts HEIC, BMP, TIFF…).
Future<Upload> _compress(String name, Uint8List bytes) async {
  Uint8List? out;
  try {
    out = await _clipboard.invokeMethod<Uint8List>('compressImage', bytes);
  } on PlatformException {
    out = null;
  }
  if (out == null || out.isEmpty) throw UploadError("Couldn't read $name as an image");
  if (out.length > _maxImageBytes) throw UploadError('$name is too large to send as an image');
  final base = name.contains('.') ? name.substring(0, name.lastIndexOf('.')) : name;
  return Upload('$base.jpg', 'image/jpeg', out);
}
