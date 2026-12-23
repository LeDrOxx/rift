import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:markdown/markdown.dart' as md;

import '../../core/theme.dart';
import '../changes/code_view.dart';
import 'chat_controller.dart';
import 'links.dart';
import '../../core/app_icons.dart';

/// Source-file extensions that make a word in Claude's text a tappable file name. A fixed list,
/// so domains (`example.com`) and versions (`v1.2`) don't turn into links.
const _exts =
    'dart|ts|tsx|mts|cts|js|jsx|mjs|cjs|json|jsonc|yaml|yml|toml|md|mdx|swift|kt|kts|java|gradle|py|rb|go|rs|c|h|cc|cpp|hpp|m|mm|cs|'
    'css|scss|html|xml|plist|xib|storyboard|sh|zsh|bash|lock|txt|sql|vue|svelte|php|arb|ini|cfg|conf|properties|pbxproj|xcconfig|podspec|lua|ex|exs|proto|graphql|env';
const _path = r'(?:[\w@.\-]+/)*[\w@\-][\w@.\-]*\.(?:' + _exts + r')(?::\d+(?:-\d+)?)?';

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

/// Claude's markdown: selectable across the whole reply, copyable code blocks, tappable links
/// and file names.
class RichMarkdown extends StatelessWidget {
  const RichMarkdown({super.key, required this.text, required this.chat, this.streaming = false, this.style, this.ownSelection = true});
  final String text;
  /// Null for Markdown outside a chat (a file preview): file names aren't linked then.
  final ChatController? chat;
  final bool streaming;
  final MarkdownStyleSheet? style;

  /// False when an enclosing [SelectionArea] (the chat list) already handles selection.
  final bool ownSelection;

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
    blockquoteDecoration: const BoxDecoration(
      border: Border(left: BorderSide(color: RiftColors.accent, width: 3)),
    ),
    horizontalRuleDecoration: const BoxDecoration(
      border: Border(top: BorderSide(color: RiftColors.border)),
    ),
    checkbox: const TextStyle(color: RiftColors.accentText),
    tableBorder: TableBorder.all(color: const Color(0xFF938F99)),
  );

  @override
  Widget build(BuildContext context) {
    final body = MarkdownBody(
      data: streaming ? '$text ▍' : text,
      styleSheet: style ?? sheet(),
      inlineSyntaxes: chat == null ? const [] : fileInlineSyntaxes(),
      builders: {'pre': _CodeBlockBuilder()},
      onTapLink: (_, href, _) {
        if (href != null) openLink(context, chat, href);
      },
    );
    return ownSelection ? SelectionArea(child: body) : body;
  }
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

/// A fenced code block: language label, copy button, highlighted lines scrolling sideways.
class CodeBlock extends StatefulWidget {
  const CodeBlock({super.key, required this.code, this.language = ''});
  final String code;
  final String language;
  @override
  State<CodeBlock> createState() => _CodeBlockState();
}

class _CodeBlockState extends State<CodeBlock> {
  bool _copied = false;
  Timer? _reset;

  @override
  void dispose() {
    _reset?.cancel();
    super.dispose();
  }

  void _copy() {
    Clipboard.setData(ClipboardData(text: widget.code));
    HapticFeedback.selectionClick();
    setState(() => _copied = true);
    _reset?.cancel();
    _reset = Timer(const Duration(milliseconds: 1200), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  /// re_highlight language for a fence tag (reuses the file-extension table).
  String? get _hl => widget.language.isEmpty ? null : languageFor('x.${widget.language}') ?? languageFor(widget.language) ?? _aliases[widget.language];
  static const _aliases = {'shell': 'bash', 'console': 'bash', 'typescript': 'typescript', 'javascript': 'javascript', 'kotlin': 'kotlin', 'python': 'python', 'ruby': 'ruby', 'objc': 'objectivec'};

  @override
  Widget build(BuildContext context) {
    final lang = _hl;
    final lines = widget.code.split('\n');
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
                  widget.language,
                  style: const TextStyle(fontFamily: monoFont, fontSize: 11, color: RiftColors.textDim),
                ),
              ),
              SelectionContainer.disabled(
                child: IconButton(
                  tooltip: 'Copy code',
                  visualDensity: VisualDensity.compact,
                  iconSize: 15,
                  color: _copied ? RiftColors.added : RiftColors.textDim,
                  icon: AppIcon(_copied ? AppIcons.check : AppIcons.copy),
                  onPressed: _copy,
                ),
              ),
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
              child: ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 32), children: [RichMarkdown(text: widget.content, chat: widget.chat, ownSelection: false)]),
            ),
    ),
  ]);
}
