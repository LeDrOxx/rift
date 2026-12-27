import 'package:markdown/markdown.dart' as md;

/// Markdown as plain text to paste into another app (Slack, WhatsApp, email): no `**` or backticks,
/// but list markers, line breaks and link addresses stay.
String plainMessage(String source) => const _Writer(marks: false).write(source);

/// The same, with the marks chat apps like WhatsApp turn into formatting: `*bold*`, `_italic_`, `~struck~`.
String chatMessage(String source) => const _Writer(marks: true).write(source);

/// Markdown as HTML, for apps that take formatted text (Mail, Notes, Gmail).
String htmlMessage(String source) => md.renderToHtml(
      md.Document(extensionSet: md.ExtensionSet.gitHubFlavored, inlineSyntaxes: [_LineBreak()]).parse(source),
    );

/// A plain line break in the source stays one: HTML would show it as a space.
class _LineBreak extends md.InlineSyntax {
  _LineBreak() : super(r'\n', startCharacter: 0x0a);
  @override
  bool onMatch(md.InlineParser parser, Match match) {
    parser.addNode(md.Element.empty('br'));
    return true;
  }
}

const _blockTags = {'p', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'ul', 'ol', 'pre', 'blockquote', 'hr', 'table'};

class _Writer {
  const _Writer({required this.marks});
  final bool marks;

  String write(String source) =>
      _blocks(md.Document(extensionSet: md.ExtensionSet.gitHubFlavored, encodeHtml: false).parse(source)).trim();

  String _mark(String text, String mark) => marks && text.trim().isNotEmpty ? '$mark$text$mark' : text;

  String _blocks(List<md.Node> nodes, {String gap = '\n\n'}) {
    final out = <String>[];
    final inline = StringBuffer();
    void flush() {
      if (inline.toString().trim().isNotEmpty) out.add(inline.toString().trim());
      inline.clear();
    }

    for (final n in nodes) {
      if (n is md.Element && _blockTags.contains(n.tag)) {
        flush();
        out.add(_block(n));
      } else {
        inline.write(_inline(n));
      }
    }
    flush();
    return out.join(gap);
  }

  String _block(md.Element e) {
    final children = e.children ?? const <md.Node>[];
    switch (e.tag) {
      case 'ul' || 'ol':
        var n = int.tryParse(e.attributes['start'] ?? '') ?? 1;
        return [
          for (final li in children.whereType<md.Element>()) _item(li, e.tag == 'ol' ? '${n++}. ' : '- '),
        ].join('\n');
      case 'pre':
        final code = e.textContent.replaceFirst(RegExp(r'\n$'), '');
        return marks ? '```\n$code\n```' : code;
      case 'h1' || 'h2' || 'h3' || 'h4' || 'h5' || 'h6':
        // A heading that is already bold keeps one pair of marks.
        return _mark(const _Writer(marks: false)._inlines(children), '*');
      case 'blockquote':
        return _blocks(children).split('\n').map((l) => l.isEmpty ? '>' : '> $l').join('\n');
      case 'hr':
        return '---';
      case 'table':
        return [
          for (final part in children.whereType<md.Element>())
            for (final row in (part.children ?? const <md.Node>[]).whereType<md.Element>()) (row.children ?? const <md.Node>[]).map(_inline).join(' | '),
        ].join('\n');
      default:
        return _inlines(children);
    }
  }

  String _item(md.Element li, String marker) =>
      marker + _blocks(li.children ?? const [], gap: '\n').replaceAll('\n', '\n${' ' * marker.length}');

  String _inlines(List<md.Node> nodes) => nodes.map(_inline).join().trim();

  String _inline(md.Node n) {
    if (n is! md.Element) return n.textContent;
    final label = (n.children ?? const <md.Node>[]).map(_inline).join();
    switch (n.tag) {
      case 'br':
        return '\n';
      case 'strong':
        return _mark(label, '*');
      case 'em':
        return _mark(label, '_');
      case 'del':
        return _mark(label, '~');
      case 'code':
        return _mark(label, '`');
      case 'img':
        return n.attributes['alt'] ?? '';
      case 'input':
        return n.attributes.containsKey('checked') ? '[x] ' : '[ ] ';
      case 'a':
        final href = n.attributes['href'] ?? '';
        final web = RegExp(r'^https?://').hasMatch(href);
        return !web || href == label || href == 'http://$label' || href == 'https://$label' ? label : '$label ($href)';
      default:
        return label;
    }
  }
}
