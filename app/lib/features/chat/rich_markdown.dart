import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:markdown/markdown.dart' as md;

import '../../core/host.dart';
import '../../core/widgets.dart';
import '../../core/skeleton.dart';
import '../../core/theme.dart';
import '../changes/code_view.dart';
import '../files/file_viewer.dart';
import 'chat_controller.dart';
import 'image_copy.dart';
import 'links.dart';
import 'message_selection.dart';
import 'message_share.dart';
import 'message_text.dart';
import 'preview_sheet.dart';
import '../../core/app_icons.dart';

/// Source-file extensions that make a word in Claude's text a tappable file name. A fixed list,
/// so domains (`example.com`) and versions (`v1.2`) don't turn into links.
const _exts =
    'dart|ts|tsx|mts|cts|js|jsx|mjs|cjs|json|jsonc|yaml|yml|toml|md|mdx|swift|kt|kts|java|gradle|py|rb|go|rs|c|h|cc|cpp|hpp|m|mm|cs|'
    'css|scss|html|xml|plist|xib|storyboard|sh|zsh|bash|lock|txt|sql|vue|svelte|php|arb|ini|cfg|conf|properties|pbxproj|xcconfig|podspec|lua|ex|exs|proto|graphql|env|'
    'png|jpg|jpeg|gif|webp|bmp|heic|svg|pdf|csv|tsv|mp4|mov|webm|mp3|wav|m4a|docx|xlsx|pptx';
/// Relative, absolute (`/tmp/shot.png`) or under the home folder (`~/notes.md`).
const _path = r'(?:~?/)?(?:[\w@.\-]+/)*[\w@\-][\w@.\-]*\.(?:' + _exts + r')(?::\d+(?:-\d+)?)?';

md.Element _fileLink(String ref, md.Node child) => md.Element('a', [child])..attributes['href'] = '$fileScheme${Uri.encodeComponent(ref)}';

/// `` `lib/main.dart` `` → a link that keeps the inline-code look.
class _CodeFileSyntax extends md.InlineSyntax {
  _CodeFileSyntax() : super('`($_path)`', startCharacter: 0x60);
  @override
  bool onMatch(md.InlineParser parser, Match m) {
    parser.addNode(_fileLink(m[1]!, md.Element.text('code', m[1]!)));
    return true;
  }
}

/// A bare `main.dart` or `app/lib/main.dart:12` in prose. Must start a word, so it never fires
/// inside URLs (after `/`, `.` or `:`).
class _BareFileSyntax extends md.InlineSyntax {
  _BareFileSyntax() : super('(?<![\\w/.:@\\-])($_path)(?![\\w/\\-])');
  @override
  bool onMatch(md.InlineParser parser, Match m) {
    parser.addNode(_fileLink(m[1]!, md.Text(m[1]!)));
    return true;
  }
}

/// Inline syntaxes that turn file names into `riftfile:` links.
List<md.InlineSyntax> fileInlineSyntaxes() => [_CodeFileSyntax(), _BareFileSyntax()];

/// Room on the left of Claude's replies: the Claude mark, and the buttons of a quote.
const claudeGutter = 25.0;

/// A quote, kept as source: Claude writes messages to send as quotes, and [_Quote] renders them
/// with copy and share buttons.
class _QuoteSyntax extends md.BlockquoteSyntax {
  const _QuoteSyntax();
  @override
  md.Node parse(md.BlockParser parser) =>
      md.Element('blockquote', [])..attributes['source'] = parseChildLines(parser).map((l) => l.content).join('\n');
}

/// Claude's markdown: selectable across the whole reply, copyable code blocks and quotes,
/// tappable links and file names.
class RichMarkdown extends StatelessWidget {
  const RichMarkdown({super.key, required this.text, required this.chat, this.style, this.ownSelection = true, this.quoteActions = true, this.gutter = 0});
  final String text;
  /// Null for Markdown outside a chat (a file preview): file names aren't linked then.
  final ChatController? chat;
  final MarkdownStyleSheet? style;

  /// False when an enclosing [SelectionArea] (the chat list) already handles selection.
  final bool ownSelection;

  /// False inside a quote: its buttons already cover the quotes nested in it.
  final bool quoteActions;

  /// Empty space kept on the left of everything except quotes, whose buttons go there.
  final double gutter;

  static const _quotePadding = EdgeInsets.only(left: 12, top: 4, bottom: 4);
  static const _quoteLine = BoxDecoration(
    border: Border(left: BorderSide(color: RiftColors.accent, width: 3)),
  );

  /// Rift's overrides; MarkdownBody merges them onto the theme's defaults (see [LegacyMaterialBridge]).
  static MarkdownStyleSheet sheet() => MarkdownStyleSheet(
    p: const TextStyle(fontSize: 15, height: 1.5, color: RiftColors.text),
    a: const TextStyle(color: RiftColors.accentText, decoration: TextDecoration.underline, decorationColor: Color(0x80A9ACE6)),
    code: const TextStyle(fontFamily: monoFont, fontSize: 13, color: RiftColors.secondary, backgroundColor: RiftColors.panel),
    codeblockPadding: EdgeInsets.zero,
    codeblockDecoration: BoxDecoration(
      color: RiftColors.panel,
      borderRadius: BorderRadius.circular(8),
      border: Border.all(color: RiftColors.border),
    ),
    blockquotePadding: _quotePadding,
    blockquoteDecoration: _quoteLine,
    horizontalRuleDecoration: const BoxDecoration(
      border: Border(top: BorderSide(color: RiftColors.border)),
    ),
    checkbox: const TextStyle(color: RiftColors.accentText),
    tableBorder: TableBorder.all(color: const Color(0xFF938F99)),
  );

  @override
  Widget build(BuildContext context) {
    final base = style ?? sheet();
    final body = _Body(
      gutter: gutter,
      data: text,
      // [_Quote] draws its own line, after its buttons.
      styleSheet: quoteActions ? base.copyWith(blockquotePadding: EdgeInsets.zero, blockquoteDecoration: _Body.quote) : base,
      inlineSyntaxes: chat == null ? const [] : fileInlineSyntaxes(),
      blockSyntaxes: quoteActions ? const [_QuoteSyntax()] : const [],
      builders: {'pre': _CodeBlockBuilder(), if (quoteActions) 'blockquote': _QuoteBuilder(chat, style)},
      onTapLink: (_, href, _) {
        if (href != null) openLink(context, chat, href);
      },
      imageBuilder: chat == null ? null : (uri, _, alt) => _image(chat!, uri, alt),
    );
    return ownSelection ? SelectionArea(child: SelectionLines(child: body)) : body;
  }
}

/// `![alt](…)`: web and `data:` images as usual, anything else is a file on the computer.
Widget _image(ChatController chat, Uri uri, String? alt) {
  Widget label(BuildContext _, Object _, StackTrace? _) => Text(alt ?? '', style: const TextStyle(color: RiftColors.textDim));
  if (uri.isScheme('http') || uri.isScheme('https')) {
    final image = NetworkImage('$uri');
    return CopyableImage(bytes: () => pngOf(image), child: Image(image: image, semanticLabel: alt, errorBuilder: label));
  }
  if (uri.isScheme('data')) {
    final bytes = uri.data!.contentAsBytes();
    return CopyableImage(bytes: () => bytes, child: Image.memory(bytes, semanticLabel: alt, errorBuilder: label));
  }
  var path = uri.isScheme('file') ? uri.path : '$uri';
  try {
    path = Uri.decodeComponent(path);
  } catch (_) {} // a literal % in the name
  // file:///C:/x.png
  if (RegExp(r'^/[A-Za-z]:/').hasMatch(path)) path = path.substring(1);
  return _FileImage(key: ValueKey(path), chat: chat, path: path, alt: alt);
}

/// An image file from the computer, shown in the reply; tap to zoom. One that can't be shown
/// becomes a file link, whose preview says why.
class _FileImage extends StatefulWidget {
  const _FileImage({super.key, required this.chat, required this.path, this.alt});
  final ChatController chat;
  final String path;
  final String? alt;
  @override
  State<_FileImage> createState() => _FileImageState();
}

class _FileImageState extends State<_FileImage> with AutomaticKeepAliveClientMixin {
  late final _raw = FileSource.chat(widget.chat, widget.path).raw();

  /// Not fetched again each time it scrolls into view.
  @override
  bool get wantKeepAlive => true;

  Widget _link() => Text(
    widget.alt?.isNotEmpty == true ? widget.alt! : baseName(widget.path),
    style: const TextStyle(color: RiftColors.accentText, decoration: TextDecoration.underline),
  );

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return GestureDetector(
      onTap: () => showFilePreview(context, widget.chat, widget.path),
      child: FutureBuilder<RawFile>(
        future: _raw,
        builder: (context, snap) {
          if (snap.hasError) return _link();
          if (!snap.hasData) return const Skeleton(child: Bone(width: 220, height: 140, radius: 8));
          return ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 360),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: CopyableImage(
                bytes: () => snap.data!.bytes,
                child: Image(
                  image: ResizeImage(MemoryImage(snap.data!.bytes), width: 1200, policy: ResizeImagePolicy.fit),
                  gaplessPlayback: true,
                  semanticLabel: widget.alt,
                  errorBuilder: (_, _, _) => _link(),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _QuoteBuilder extends MarkdownElementBuilder {
  _QuoteBuilder(this.chat, this.style);
  final ChatController? chat;
  final MarkdownStyleSheet? style;

  @override
  Widget? visitElementAfterWithContext(BuildContext context, md.Element element, TextStyle? preferredStyle, TextStyle? parentStyle) {
    final source = element.attributes['source'] ?? '';
    return _Quote(source: source, chat: chat, style: style);
  }
}

/// Indents every top-level block by [gutter], except quotes.
class _Body extends MarkdownBody {
  const _Body({required this.gutter, required super.data, super.styleSheet, super.inlineSyntaxes, super.blockSyntaxes, super.builders, super.onTapLink, super.imageBuilder});
  final double gutter;

  /// Marks the box the Markdown package puts around a quote.
  static const quote = BoxDecoration();

  static bool _isQuote(Widget w) => w is DecoratedBox && identical(w.decoration, quote);

  @override
  Widget build(BuildContext context, List<Widget>? children) => super.build(context, [
    for (final (i, child) in (children ?? const <Widget>[]).indexed)
      if (gutter == 0)
        child
      else if (!_isQuote(child))
        Padding(padding: EdgeInsets.only(left: gutter), child: child)
      else
        // A reply that starts with a quote: its buttons go below the Claude mark.
        i == 0 ? Padding(padding: const EdgeInsets.only(top: 24), child: child) : child,
  ]);
}

/// A quote with its copy and share buttons on the left of the line.
class _Quote extends StatelessWidget {
  const _Quote({required this.source, required this.chat, required this.style});
  final String source;
  final ChatController? chat;
  final MarkdownStyleSheet? style;

  static const _buttonHeight = 32.0;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(minHeight: _buttonHeight * 2),
    child: Stack(
      children: [
        Container(
          margin: const EdgeInsets.only(left: claudeGutter),
          padding: RichMarkdown._quotePadding,
          decoration: RichMarkdown._quoteLine,
          child: RichMarkdown(text: source, chat: chat, style: style, ownSelection: false, quoteActions: false),
        ),
        // Reaches over the line, up to the text, for a bigger touch target.
        Positioned(
          left: 0,
          top: 0,
          width: claudeGutter + 14,
          child: SelectionContainer.disabled(
            child: Column(
              children: [
                CopyButton(tooltip: 'Copy message', text: () => plainMessage(source), style: _style),
                Builder(
                  builder: (context) => IconButton(
                    tooltip: 'Share with formatting',
                    style: _style,
                    iconSize: 15,
                    color: RiftColors.textDim,
                    icon: const AppIcon(AppIcons.share),
                    onPressed: () {
                      final box = context.findRenderObject()! as RenderBox;
                      shareMessage(source, box.localToGlobal(Offset.zero) & box.size).catchError((Object e) {
                        if (context.mounted) showError(context, e);
                      });
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    ),
  );

  static final _style = IconButton.styleFrom(
    fixedSize: const Size(claudeGutter + 14, _buttonHeight),
    minimumSize: Size.zero,
    padding: EdgeInsets.zero,
    alignment: Alignment.centerLeft,
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
  );
}

class _CodeBlockBuilder extends MarkdownElementBuilder {
  @override
  Widget? visitElementAfterWithContext(BuildContext context, md.Element element, TextStyle? preferredStyle, TextStyle? parentStyle) {
    final code = element.textContent.replaceFirst(RegExp(r'\n$'), '');
    final first = element.children?.isNotEmpty == true ? element.children!.first : null;
    final cls = first is md.Element ? first.attributes['class'] ?? '' : '';
    final lang = cls.startsWith('language-') ? cls.substring(9) : '';
    return CodeBlock(code: code, language: lang);
  }
}

/// A small copy icon that turns into a check for a moment.
class CopyButton extends StatefulWidget {
  const CopyButton({super.key, required this.text, required this.tooltip, this.style});
  final String Function() text;
  final String tooltip;
  final ButtonStyle? style;
  @override
  State<CopyButton> createState() => _CopyButtonState();
}

class _CopyButtonState extends State<CopyButton> {
  bool _copied = false;
  Timer? _reset;

  @override
  void dispose() {
    _reset?.cancel();
    super.dispose();
  }

  void _copy() {
    Clipboard.setData(ClipboardData(text: widget.text()));
    HapticFeedback.selectionClick();
    setState(() => _copied = true);
    _reset?.cancel();
    _reset = Timer(const Duration(milliseconds: 1200), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) => SelectionContainer.disabled(
    child: IconButton(
      tooltip: widget.tooltip,
      style: widget.style,
      visualDensity: VisualDensity.compact,
      iconSize: 15,
      color: _copied ? RiftColors.added : RiftColors.textDim,
      icon: AppIcon(_copied ? AppIcons.check : AppIcons.copy),
      onPressed: _copy,
    ),
  );
}

/// A fenced code block: language label, copy button, highlighted lines scrolling sideways.
class CodeBlock extends StatelessWidget {
  const CodeBlock({super.key, required this.code, this.language = ''});
  final String code;
  final String language;

  /// re_highlight language for a fence tag (reuses the file-extension table).
  String? get _hl => language.isEmpty ? null : languageFor('x.$language') ?? languageFor(language) ?? _aliases[language];
  static const _aliases = {'shell': 'bash', 'console': 'bash', 'typescript': 'typescript', 'javascript': 'javascript', 'kotlin': 'kotlin', 'python': 'python', 'ruby': 'ruby', 'objc': 'objectivec'};

  @override
  Widget build(BuildContext context) {
    final lang = _hl;
    final lines = code.split('\n');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.only(left: 12),
          decoration: const BoxDecoration(
            border: Border(bottom: BorderSide(color: RiftColors.border)),
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  language,
                  style: const TextStyle(fontFamily: monoFont, fontSize: 11, color: RiftColors.textDim),
                ),
              ),
              CopyButton(tooltip: 'Copy code', text: () => code),
            ],
          ),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.all(12),
          child: Text.rich(
            TextSpan(
              children: [
                for (var i = 0; i < lines.length; i++) ...[highlightLine(lines[i], lang), if (i < lines.length - 1) const TextSpan(text: '\n')],
              ],
            ),
            softWrap: false,
          ),
        ),
      ],
    );
  }
}

/// Whether a file is Markdown, so it can be shown rendered instead of as source.
bool isMarkdownPath(String path) {
  final p = path.toLowerCase();
  return p.endsWith('.md') || p.endsWith('.markdown') || p.endsWith('.mdx');
}

/// A Markdown file: rendered by default, with a toggle to read the source ([source] builds it).
class MarkdownFileView extends StatefulWidget {
  const MarkdownFileView({super.key, required this.content, required this.source, this.chat});
  final String content;
  final Widget Function() source;
  final ChatController? chat;
  @override
  State<MarkdownFileView> createState() => _MarkdownFileViewState();
}

class _MarkdownFileViewState extends State<MarkdownFileView> {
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
    Expanded(
      child: _source
          ? widget.source()
          : SelectionArea(
              child: ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 32), children: [SelectionLines(child: RichMarkdown(text: widget.content, chat: widget.chat, ownSelection: false))]),
            ),
    ),
  ]);
}
