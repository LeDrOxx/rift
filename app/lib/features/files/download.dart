import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/app_icons.dart';
import '../../core/errors.dart';
import '../../core/host.dart';
import '../../core/pip.dart';
import '../../core/rpc_client.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import 'file_viewer.dart';

enum DownloadState { loading, reconnecting, done, failed }

/// Brings a file of any size from the computer to the phone, piece by piece, straight to disk. A lost
/// connection (or the phone going to sleep) only pauses it.
class FileDownload extends ChangeNotifier {
  FileDownload(this.source, {Future<Directory> Function()? folder}) : _folder = folder ?? _defaultFolder;
  final FileSource source;
  final Future<Directory> Function() _folder;

  static const _piece = 512 * 1024;

  /// Asked for ahead, so a slow round trip doesn't leave the connection idle.
  static const _ahead = 6;

  DownloadState state = DownloadState.loading;
  int received = 0;

  /// Unknown until the first piece arrives.
  int? size;
  String mediaType = '';
  String? error;
  File? file;
  int? _modified;
  bool _stopped = false;
  Completer<void>? _wake;

  static Future<Directory> _defaultFolder() async => Directory('${(await getTemporaryDirectory()).path}/downloads');

  Future<void> start() async {
    source.client.addListener(_connection);
    RandomAccessFile? out;
    try {
      // The previous one had to stay for the app that opened it; it isn't needed any more.
      final dir = await _folder();
      if (await dir.exists()) await dir.delete(recursive: true);
      await dir.create(recursive: true);
      final safe = source.name.replaceAll(RegExp(r'[/\\:\x00-\x1f]'), '_');
      final f = File('${dir.path}/${safe.isEmpty ? 'file' : safe}');
      out = await f.open(mode: FileMode.write);
      while (!_stopped && (size == null || received < size!)) {
        try {
          await _pull(out);
        } on RpcException catch (e) {
          if (!const {'DISCONNECTED', 'OFFLINE', 'TIMEOUT'}.contains(e.code)) rethrow;
          _set(DownloadState.reconnecting);
          await _connected();
        }
      }
      await out.close();
      out = null;
      if (_stopped) return await _discard(f);
      file = f;
      _set(DownloadState.done);
    } catch (e) {
      await out?.close().catchError((_) {});
      error = e is FileSystemException ? 'Couldn\'t store the file. Is there enough space on this phone?' : friendlyError(e);
      _set(DownloadState.failed);
    } finally {
      source.client.removeListener(_connection);
    }
  }

  /// Asks for pieces from [received] on and writes them in order, until the end or an error.
  Future<void> _pull(RandomAccessFile out) async {
    final asked = <Future<Map>>[];
    var next = received;
    void ask() {
      // Errors of pieces asked ahead show up when their turn comes, or not at all.
      asked.add(source.chunk(next, _piece)..ignore());
      next += _piece;
    }

    ask();
    while (asked.isNotEmpty) {
      final r = await asked.removeAt(0);
      if (_stopped) return;
      final total = (r['size'] as num).toInt(), modified = (r['modified'] as num).toInt();
      if (size != null && (total != size || modified != _modified)) throw RpcException('CHANGED', 'The file changed on your ${Host.word} while downloading. Try again.');
      size = total;
      _modified = modified;
      mediaType = '${r['mediaType'] ?? ''}';
      final bytes = base64Decode(r['data'] as String);
      if (bytes.length != (total - received).clamp(0, _piece)) throw RpcException('CHANGED', 'The file changed on your ${Host.word} while downloading. Try again.');
      await out.writeFrom(bytes);
      received += bytes.length;
      _set(DownloadState.loading);
      while (asked.length < _ahead && next < total) {
        ask();
      }
    }
  }

  Future<void> _connected() async {
    // Also after a timeout on a connection that looks fine: don't ask again right away.
    await Future<void>.delayed(const Duration(milliseconds: 500));
    while (!_stopped && !source.client.connected) {
      await (_wake = Completer<void>()).future;
    }
  }

  void _connection() {
    if (_wake case final w? when !w.isCompleted) w.complete();
  }

  Future<void> _discard(File f) async {
    try {
      await f.delete();
    } catch (_) {
      // The next download clears the folder.
    }
  }

  void _set(DownloadState s) {
    state = s;
    if (!_stopped) notifyListeners();
  }

  /// Stops asking for more. A finished file stays, as another app may be reading it.
  @override
  void dispose() {
    _stopped = true;
    _connection();
    super.dispose();
  }
}

String fileSize(int n) => n >= 1024 * 1024 * 1024
    ? '${(n / 1024 / 1024 / 1024).toStringAsFixed(1)} GB'
    : n >= 1024 * 1024
    ? '${(n / 1024 / 1024).toStringAsFixed(1)} MB'
    : n >= 1024
    ? '${(n / 1024).toStringAsFixed(0)} KB'
    : '$n B';

/// Downloads a file to the phone, then offers to save or open it there.
Future<void> downloadFile(BuildContext context, FileSource source) async {
  final saved = await showRiftSheet<bool>(context, builder: (_) => DownloadSheet(FileDownload(source)));
  if (saved == true && context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Saved ${source.name}')));
}

class DownloadButton extends StatelessWidget {
  const DownloadButton({super.key, required this.source});
  final FileSource source;
  @override
  Widget build(BuildContext context) => IconButton(
        tooltip: 'Download to this phone',
        icon: const AppIcon(AppIcons.cloudDownload, size: 20),
        onPressed: () => downloadFile(context, source),
      );
}

/// Owns [download]: closing the sheet cancels it. Pops with true once saved.
class DownloadSheet extends StatefulWidget {
  const DownloadSheet(this.download, {super.key});
  final FileDownload download;
  @override
  State<DownloadSheet> createState() => _DownloadSheetState();
}

class _DownloadSheetState extends State<DownloadSheet> {
  static const _channel = MethodChannel('rift/files');
  late final _d = widget.download;
  String? _error;
  bool _busy = false;

  bool get _apk => Platform.isAndroid && _d.source.name.toLowerCase().endsWith('.apk');

  @override
  void initState() {
    super.initState();
    unawaited(_d.start());
  }

  @override
  void dispose() {
    _d.dispose();
    super.dispose();
  }

  Future<void> _run(Future<String?> Function() action) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    String? error;
    try {
      error = await action();
    } on PlatformException catch (e) {
      error = e.message;
    } catch (e) {
      error = friendlyError(e);
    }
    if (mounted) {
      setState(() {
        _busy = false;
        _error = error;
      });
    }
  }

  Future<String?> _save() async {
    final saved = await PipService.instance.hold(() => _channel.invokeMethod<bool>('save', _d.file!.path));
    if (saved == true && mounted) Navigator.pop(context, true);
    return null;
  }

  Future<String?> _open() async {
    final r = await OpenFilex.open(_d.file!.path, type: _d.mediaType.isEmpty ? null : _d.mediaType);
    return switch (r.type) {
      ResultType.done => null,
      ResultType.noAppToOpen => 'No app on this phone can open it. You can still save it.',
      _ => "Couldn't open it. You can still save it.",
    };
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: _d,
        builder: (context, _) {
          final size = _d.size, done = _d.state == DownloadState.done;
          final error = _d.error ?? _error;
          final status = switch (_d.state) {
            DownloadState.loading => size == null ? 'Starting…' : '${fileSize(_d.received)} of ${fileSize(size)}',
            DownloadState.reconnecting => 'Waiting for the connection. It carries on from ${fileSize(_d.received)}.',
            DownloadState.done => '${fileSize(size!)}, ready on this phone',
            DownloadState.failed => null,
          };
          return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            SheetHeader(title: _d.source.name, description: status),
            if (error != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 14),
                child: Text(error, style: const TextStyle(fontSize: 14, height: 1.4, color: RiftColors.error)),
              ),
            if (!done && _d.error == null)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 2, 12, 14),
                child: LinearProgressIndicator(
                  value: size == null || size == 0 ? null : _d.received / size,
                  minHeight: 6,
                  borderRadius: BorderRadius.circular(3),
                  semanticsLabel: 'Download',
                ),
              ),
            SheetButtons([
              if (done && _apk) (label: 'Install', onPressed: _busy ? null : () => _run(_open), style: SheetActionStyle.primary),
              if (done) (label: Platform.isIOS ? 'Save to Files' : 'Save to phone', onPressed: _busy ? null : () => _run(_save), style: _apk ? SheetActionStyle.secondary : SheetActionStyle.primary),
              if (done && !_apk) (label: 'Open', onPressed: _busy ? null : () => _run(_open), style: SheetActionStyle.secondary),
            ], cancelLabel: done || _d.error != null ? 'Close' : 'Cancel'),
          ]);
        },
      );
}
