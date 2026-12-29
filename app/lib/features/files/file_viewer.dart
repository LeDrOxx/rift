import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../core/app_icons.dart';
import '../../core/errors.dart';
import '../../core/host.dart';
import '../../core/rpc_client.dart';
import '../../core/skeleton.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import '../changes/code_view.dart';
import '../chat/chat_controller.dart';
import '../chat/image_copy.dart';
import '../chat/rich_markdown.dart';

/// How a file is shown: rendered where the phone can (images, PDFs, Markdown, HTML, SVG, CSV),
/// highlighted source for text, and the phone's own viewer for the rest (audio, video, Office…).
enum PreviewKind { text, markdown, html, svg, csv, image, pdf, external }

const _images = {'png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp', 'ico', 'heic', 'heif'};
const _external = {
  'mp3', 'm4a', 'wav', 'aac', 'ogg', 'flac', 'mp4', 'm4v', 'mov', 'webm', 'avi', 'mkv', //
  'doc', 'docx', 'xls', 'xlsx', 'ppt', 'pptx', 'pages', 'numbers', 'key', 'rtf', 'epub', 'tif', 'tiff',
  'zip', 'gz', 'tgz', 'rar', '7z', 'dmg', 'pkg', 'exe', 'apk', 'ipa', 'jar', 'so', 'dylib', 'dll', 'o', 'class',
  'ttf', 'otf', 'woff', 'woff2', 'sqlite', 'db',
};

String _ext(String path) {
  final name = path.split(RegExp(r'[/\\]')).last;
  final i = name.lastIndexOf('.');
  return i <= 0 ? '' : name.substring(i + 1).toLowerCase();
}

PreviewKind previewKindOf(String path) {
  final e = _ext(path);
  if (isMarkdownPath(path)) return PreviewKind.markdown;
  if (e == 'html' || e == 'htm' || e == 'xhtml') return PreviewKind.html;
  if (e == 'svg') return PreviewKind.svg;
  if (e == 'csv' || e == 'tsv') return PreviewKind.csv;
  if (e == 'pdf') return PreviewKind.pdf;
  if (_images.contains(e)) return PreviewKind.image;
  if (_external.contains(e)) return PreviewKind.external;
  return PreviewKind.text;
}

class RawFile {
  RawFile(this.name, this.mediaType, this.bytes);
  final String name;
  final String mediaType;
  final Uint8List bytes;
}

/// Where a file's contents come from: a project file (`fs.read`/`fs.raw`) or any file on the
/// computer (`host.read`/`host.raw`, absolute path). Both reads are cached.
class FileSource {
  FileSource.project(this.client, String this.project, this.path);
  FileSource.host(this.client, this.path) : project = null;

  /// A file named in [chat]: in its project, or anywhere else on the computer.
  factory FileSource.chat(ChatController chat, String path) {
    final outside = outsidePath(path, project: chat.project, home: Host.home);
    return outside == null ? FileSource.project(chat.client, chat.project, path) : FileSource.host(chat.client, outside);
  }
  final RiftClient client;
  final String? project;
  final String path;

  String get name => path.split(RegExp(r'[/\\]')).last;

  Future<Map>? _text;
  Future<RawFile>? _raw;

  /// `{content, truncated, binary}`
  Future<Map> text() => _text ??= (project == null ? client.call('host.read', {'path': path}) : client.call('fs.read', {'project': project, 'path': path})).then((r) => r as Map);

  Future<RawFile> raw() => _raw ??= (project == null
          ? client.call('host.raw', {'path': path}, const Duration(minutes: 2))
          : client.call('fs.raw', {'project': project, 'path': path}, const Duration(minutes: 2)))
      .then((r) {
        final m = r as Map;
        return RawFile('${m['name'] ?? name}', '${m['mediaType'] ?? ''}', base64Decode(m['data'] as String));
      })
    ..catchError((Object _) {
      _raw = null; // retry on the next open
      return RawFile('', '', Uint8List(0));
    });
}

/// A whole file, shown the best way the phone can. [line]/[changed] are for text (scroll to and
/// mark lines); asking for a line opens rendered formats on their source.
class FileViewer extends StatelessWidget {
  const FileViewer({super.key, required this.source, this.line, this.changed = const {}, this.chat});
  final FileSource source;
  final int? line;
  final Set<int> changed;
  final ChatController? chat;

  @override
  Widget build(BuildContext context) {
    final kind = previewKindOf(source.path);
    return switch (kind) {
      PreviewKind.image => _Bytes(source: source, loading: const SkeletonImage(), builder: (raw) => _ImageView(raw: raw, source: source)),
      PreviewKind.pdf => _Bytes(source: source, loading: const SkeletonDocument(), builder: (raw) => _PdfView(raw: raw, source: source)),
      PreviewKind.external => _ExternalFile(source: source),
      _ => _Text(source: source, loading: _skeleton(kind), builder: (content) => _textView(kind, content)),
    };
  }

  Widget _skeleton(PreviewKind kind) => line != null
      ? const SkeletonCode()
      : switch (kind) {
          PreviewKind.markdown || PreviewKind.html => const SkeletonDocument(),
          PreviewKind.svg => const SkeletonImage(),
          _ => const SkeletonCode(),
        };

  Widget _textView(PreviewKind kind, String content) {
    Widget code() => CodeView(content: content, path: source.path, line: line, changed: changed);
    if (line != null) return code();
    return switch (kind) {
      PreviewKind.markdown => MarkdownFileView(content: content, chat: chat, source: code),
      PreviewKind.html => RenderedOrSource(rendered: () => _HtmlView(html: content), source: code),
      PreviewKind.svg => RenderedOrSource(rendered: () => _SvgView(svg: content), source: code),
      PreviewKind.csv => RenderedOrSource(rendered: () => _CsvView(content: content, tabs: _ext(source.path) == 'tsv'), source: code),
      _ => code(),
    };
  }
}

/// Preview / Source toggle over a rendered file (like [MarkdownFileView]).
class RenderedOrSource extends StatefulWidget {
  const RenderedOrSource({super.key, required this.rendered, required this.source});
  final Widget Function() rendered;
  final Widget Function() source;
  @override
  State<RenderedOrSource> createState() => _RenderedOrSourceState();
}

class _RenderedOrSourceState extends State<RenderedOrSource> {
  bool _source = false;
  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
    Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      child: SegmentedButton<bool>(
        showSelectedIcon: false,
        style: const ButtonStyle(visualDensity: VisualDensity.compact),
        segments: const [
          ButtonSegment(value: false, label: Text('Preview'), icon: AppIcon(AppIcons.eye, size: 16)),
          ButtonSegment(value: true, label: Text('Source'), icon: AppIcon(AppIcons.code, size: 16)),
        ],
        selected: {_source},
        onSelectionChanged: (v) => setState(() => _source = v.first),
      ),
    ),
    const Divider(height: 1),
    Expanded(child: _source ? widget.source() : widget.rendered()),
  ]);
}

class _Message extends StatelessWidget {
  const _Message(this.text, {this.error = false});
  final String text;
  final bool error;
  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Text(text, textAlign: TextAlign.center, style: TextStyle(color: error ? RiftColors.error : RiftColors.textDim)),
    ),
  );
}

/// FORBIDDEN on a project read means the path leads outside the project (`../x`); on the
/// computer's files it's the agent's own message (no permission…).
String _errorText(FileSource src, Object e) => e is RpcException && e.code == 'FORBIDDEN'
    ? (src.project != null ? "This file is outside the project, so it can't be previewed here." : e.message)
    : friendlyError(e);

/// Text formats; a file that turns out to be binary falls back to the phone's viewer.
class _Text extends StatelessWidget {
  const _Text({required this.source, required this.loading, required this.builder});
  final FileSource source;
  final Widget loading;
  final Widget Function(String content) builder;
  @override
  Widget build(BuildContext context) => FutureBuilder<Map>(
    future: source.text(),
    builder: (context, snap) {
      if (snap.hasError) return _Message(_errorText(source, snap.error!), error: true);
      if (!snap.hasData) return loading;
      final r = snap.data!;
      if (r['binary'] == true) return _ExternalFile(source: source);
      return builder('${r['content']}${r['truncated'] == true ? '\n… (truncated at 1 MB)' : ''}');
    },
  );
}

class _Bytes extends StatelessWidget {
  const _Bytes({required this.source, required this.loading, required this.builder});
  final FileSource source;
  final Widget loading;
  final Widget Function(RawFile raw) builder;
  @override
  Widget build(BuildContext context) => FutureBuilder<RawFile>(
    future: source.raw(),
    builder: (context, snap) {
      if (snap.hasError) return _Message(_errorText(source, snap.error!), error: true);
      if (!snap.hasData) return loading;
      return builder(snap.data!);
    },
  );
}

class _ImageView extends StatelessWidget {
  const _ImageView({required this.raw, required this.source});
  final RawFile raw;
  final FileSource source;
  @override
  Widget build(BuildContext context) => ColoredBox(
    color: Colors.black,
    child: Image.memory(
      raw.bytes,
      gaplessPlayback: true,
      semanticLabel: raw.name,
      // A format Flutter can't decode (some HEIC/ICO): hand it to the phone's viewer.
      errorBuilder: (_, _, _) => _ExternalFile(source: source),
      frameBuilder: (_, image, frame, _) => Stack(
        fit: StackFit.expand,
        children: [
          InteractiveViewer(maxScale: 8, child: Center(child: image)),
          if (frame != null)
            Positioned(
              right: 12,
              bottom: 12,
              child: SafeArea(child: CopyImageButton(label: true, bytes: () => raw.bytes)),
            ),
        ],
      ),
    ),
  );
}

class _PdfView extends StatelessWidget {
  const _PdfView({required this.raw, required this.source});
  final RawFile raw;
  final FileSource source;
  @override
  Widget build(BuildContext context) => PdfViewer.data(
    raw.bytes,
    sourceName: '${source.project ?? 'host'}:${source.path}',
    params: PdfViewerParams(
      backgroundColor: RiftColors.bg,
      errorBannerBuilder: (context, error, stack, ref) => _ExternalFile(source: source, note: "This PDF couldn't be shown here."),
    ),
  );
}

class _SvgView extends StatelessWidget {
  const _SvgView({required this.svg});
  final String svg;
  @override
  Widget build(BuildContext context) => ColoredBox(
    color: Colors.white,
    child: InteractiveViewer(
      maxScale: 8,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: SvgPicture.string(svg, errorBuilder: (_, _, _) => const _Message("This SVG couldn't be drawn. Switch to Source to read it.")),
        ),
      ),
    ),
  );
}

/// HTML rendered in a web view: no JavaScript, and links open in the browser instead of inside.
class _HtmlView extends StatefulWidget {
  const _HtmlView({required this.html});
  final String html;
  @override
  State<_HtmlView> createState() => _HtmlViewState();
}

class _HtmlViewState extends State<_HtmlView> {
  late final WebViewController _web = WebViewController()
    ..setJavaScriptMode(JavaScriptMode.disabled)
    ..setBackgroundColor(Colors.white)
    ..setNavigationDelegate(
      NavigationDelegate(
        onNavigationRequest: (req) {
          final uri = Uri.tryParse(req.url);
          if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https' || uri.scheme == 'mailto')) {
            launchUrl(uri, mode: LaunchMode.externalApplication);
          }
          return NavigationDecision.prevent;
        },
      ),
    )
    ..loadHtmlString(widget.html);

  @override
  Widget build(BuildContext context) => WebViewWidget(controller: _web);
}

/// CSV/TSV as a scrollable table (first row as the header), up to [_maxRows] rows.
class _CsvView extends StatelessWidget {
  const _CsvView({required this.content, required this.tabs});
  final String content;
  final bool tabs;
  static const _maxRows = 2000;

  @override
  Widget build(BuildContext context) {
    final rows = parseDelimited(content, tabs ? '\t' : ',');
    if (rows.isEmpty) return const _Message('Empty file');
    final shown = rows.take(_maxRows + 1).toList();
    final cols = shown.fold<int>(0, (m, r) => r.length > m ? r.length : m);
    TableRow row(List<String> cells, {bool header = false}) => TableRow(
      decoration: BoxDecoration(color: header ? RiftColors.sidebar : null, border: const Border(bottom: BorderSide(color: RiftColors.border, width: 0.5))),
      children: [
        for (var i = 0; i < cols; i++)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: Text(
              i < cells.length ? cells[i] : '',
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12.5, fontWeight: header ? FontWeight.w600 : FontWeight.normal),
            ),
          ),
      ],
    );
    return SelectionArea(
      child: SingleChildScrollView(
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Table(
              defaultColumnWidth: const IntrinsicColumnWidth(),
              children: [for (final (i, r) in shown.indexed) row(r, header: i == 0)],
            ),
            if (rows.length > _maxRows + 1)
              Padding(padding: const EdgeInsets.all(12), child: Text('Showing the first $_maxRows of ${rows.length - 1} rows', style: const TextStyle(color: RiftColors.textDim, fontSize: 12))),
          ]),
        ),
      ),
    );
  }
}

/// RFC 4180-ish: quoted fields with "" escapes and newlines inside quotes.
@visibleForTesting
List<List<String>> parseDelimited(String s, String sep) {
  final rows = <List<String>>[];
  var row = <String>[];
  final field = StringBuffer();
  var quoted = false;
  for (var i = 0; i < s.length; i++) {
    final c = s[i];
    if (quoted) {
      if (c == '"') {
        if (i + 1 < s.length && s[i + 1] == '"') {
          field.write('"');
          i++;
        } else {
          quoted = false;
        }
      } else {
        field.write(c);
      }
    } else if (c == '"' && field.isEmpty) {
      quoted = true;
    } else if (c == sep) {
      row.add(field.toString());
      field.clear();
    } else if (c == '\n' || c == '\r') {
      if (c == '\r' && i + 1 < s.length && s[i + 1] == '\n') i++;
      row.add(field.toString());
      field.clear();
      rows.add(row);
      row = <String>[];
    } else {
      field.write(c);
    }
  }
  if (field.isNotEmpty || row.isNotEmpty) {
    row.add(field.toString());
    rows.add(row);
  }
  return rows;
}

/// Files the phone can't draw itself (audio, video, Office, archives…): open them in the phone's
/// own viewer (Quick Look on iOS, the matching app on Android).
class _ExternalFile extends StatefulWidget {
  const _ExternalFile({required this.source, this.note});
  final FileSource source;
  final String? note;
  @override
  State<_ExternalFile> createState() => _ExternalFileState();
}

class _ExternalFileState extends State<_ExternalFile> {
  bool _busy = false;

  Future<void> _open() async {
    setState(() => _busy = true);
    try {
      final raw = await widget.source.raw();
      final dir = Directory('${(await getTemporaryDirectory()).path}/previews/${widget.source.path.hashCode.toUnsigned(32)}');
      await dir.create(recursive: true);
      final safe = raw.name.replaceAll(RegExp(r'[/\\:\x00-\x1f]'), '_');
      final file = File('${dir.path}/${safe.isEmpty ? 'file' : safe}');
      await file.writeAsBytes(raw.bytes, flush: true);
      final res = await OpenFilex.open(file.path, type: raw.mediaType.isEmpty ? null : raw.mediaType);
      if (res.type != ResultType.done && mounted) {
        showError(context, res.type == ResultType.noAppToOpen ? 'No app on this phone can open ${raw.name}' : 'Could not open ${raw.name}');
      }
    } catch (e) {
      if (mounted) showError(context, friendlyError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        const AppIcon(AppIcons.file, size: 44, color: RiftColors.textDim),
        const SizedBox(height: 12),
        Text(widget.source.name, textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 6),
        Text(widget.note ?? "Rift can't show this kind of file itself.", textAlign: TextAlign.center, style: const TextStyle(color: RiftColors.textDim, fontSize: 13)),
        const SizedBox(height: 16),
        FilledButton.icon(
          onPressed: _busy ? null : _open,
          icon: _busy ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const AppIcon(AppIcons.externalLink, size: 16),
          label: const Text('Open on this phone'),
        ),
      ]),
    ),
  );
}
