import 'package:material_ui/material_ui.dart';
import 'package:re_highlight/languages/bash.dart';
import 'package:re_highlight/languages/css.dart';
import 'package:re_highlight/languages/dart.dart';
import 'package:re_highlight/languages/gradle.dart';
import 'package:re_highlight/languages/java.dart';
import 'package:re_highlight/languages/javascript.dart';
import 'package:re_highlight/languages/json.dart';
import 'package:re_highlight/languages/kotlin.dart';
import 'package:re_highlight/languages/markdown.dart';
import 'package:re_highlight/languages/objectivec.dart';
import 'package:re_highlight/languages/python.dart';
import 'package:re_highlight/languages/ruby.dart';
import 'package:re_highlight/languages/swift.dart';
import 'package:re_highlight/languages/typescript.dart';
import 'package:re_highlight/languages/xml.dart';
import 'package:re_highlight/languages/yaml.dart';
import 'package:re_highlight/re_highlight.dart';
import 'package:re_highlight/styles/vs2015.dart';

import '../../core/theme.dart';

const _fontSize = 12.5;
const _charWidth = 7.55; // Menlo at 12.5
const _lineHeight = 18.0;

final Highlight _hl = Highlight()
  ..registerLanguages({
    'dart': langDart,
    'swift': langSwift,
    'kotlin': langKotlin,
    'java': langJava,
    'javascript': langJavascript,
    'typescript': langTypescript,
    'json': langJson,
    'yaml': langYaml,
    'xml': langXml,
    'markdown': langMarkdown,
    'bash': langBash,
    'python': langPython,
    'ruby': langRuby,
    'objectivec': langObjectivec,
    'gradle': langGradle,
    'css': langCss,
  });

String? languageFor(String path) {
  final ext = path.contains('.') ? path.split('.').last.toLowerCase() : '';
  return switch (ext) {
    'dart' => 'dart',
    'swift' => 'swift',
    'kt' || 'kts' => 'kotlin',
    'java' => 'java',
    'js' || 'mjs' || 'cjs' || 'jsx' => 'javascript',
    'ts' || 'tsx' || 'mts' => 'typescript',
    'json' || 'arb' => 'json',
    'yaml' || 'yml' => 'yaml',
    'xml' || 'plist' || 'html' || 'xib' || 'storyboard' => 'xml',
    'md' => 'markdown',
    'sh' || 'zsh' || 'bash' => 'bash',
    'py' => 'python',
    'rb' || 'podspec' => 'ruby',
    'm' || 'h' || 'mm' => 'objectivec',
    'gradle' => 'gradle',
    'css' || 'scss' => 'css',
    _ => path.endsWith('Podfile') ? 'ruby' : null,
  };
}

const _base = TextStyle(fontFamily: monoFont, fontSize: _fontSize, height: _lineHeight / _fontSize, color: Color(0xFFD4D4D4));

TextSpan highlightLine(String line, String? lang) {
  if (lang == null || line.isEmpty || line.length > 1000) return TextSpan(text: line, style: _base);
  try {
    final r = _hl.highlight(code: line, language: lang);
    final renderer = TextSpanRenderer(_base, vs2015Theme);
    r.render(renderer);
    return renderer.span ?? TextSpan(text: line, style: _base);
  } catch (_) {
    return TextSpan(text: line, style: _base);
  }
}

enum DiffLineType { hunk, add, del, ctx, meta }

class DiffLine {
  DiffLine(this.type, this.text, {this.oldNo, this.newNo});
  final DiffLineType type;
  final String text;
  final int? oldNo;
  final int? newNo;
  /// The changed part of an add/del line paired with its counterpart: [from, to) in characters.
  int? from, to;
}

/// Pairs each run of removed lines with the added lines after it and marks, per pair, the span
/// between their common prefix and suffix, so the view can show what actually changed.
List<DiffLine> markInlineChanges(List<DiffLine> lines) {
  var i = 0;
  while (i < lines.length) {
    if (lines[i].type != DiffLineType.del) {
      i++;
      continue;
    }
    final d0 = i;
    while (i < lines.length && lines[i].type == DiffLineType.del) {
      i++;
    }
    final a0 = i;
    while (i < lines.length && lines[i].type == DiffLineType.add) {
      i++;
    }
    final pairs = (a0 - d0) < (i - a0) ? a0 - d0 : i - a0;
    for (var k = 0; k < pairs; k++) {
      final d = lines[d0 + k], a = lines[a0 + k];
      final x = d.text, y = a.text;
      if (x == y || x.length > 1000 || y.length > 1000) continue;
      var p = 0;
      while (p < x.length && p < y.length && x[p] == y[p]) {
        p++;
      }
      var s = 0;
      while (s < x.length - p && s < y.length - p && x[x.length - 1 - s] == y[y.length - 1 - s]) {
        s++;
      }
      // Lines that share almost nothing are a rewrite: the line colour already says it.
      if (p + s < 3 && (p + s) * 4 < (x.length < y.length ? x.length : y.length)) continue;
      d..from = p..to = x.length - s;
      a..from = p..to = y.length - s;
    }
  }
  return lines;
}

List<DiffLine> parseUnifiedDiff(String diff) {
  final out = <DiffLine>[];
  var oldNo = 0, newNo = 0;
  var inHunk = false;
  for (final raw in diff.split('\n')) {
    if (raw.startsWith('@@')) {
      final m = RegExp(r'@@ -(\d+)(?:,\d+)? \+(\d+)').firstMatch(raw);
      oldNo = int.tryParse(m?.group(1) ?? '') ?? 0;
      newNo = int.tryParse(m?.group(2) ?? '') ?? 0;
      inHunk = true;
      out.add(DiffLine(DiffLineType.hunk, raw));
    } else if (!inHunk) {
      if (raw.startsWith('Binary files')) out.add(DiffLine(DiffLineType.meta, 'Binary file'));
      continue; // diff/index/---/+++ headers
    } else if (raw.startsWith('+')) {
      out.add(DiffLine(DiffLineType.add, raw.substring(1), newNo: newNo++));
    } else if (raw.startsWith('-')) {
      out.add(DiffLine(DiffLineType.del, raw.substring(1), oldNo: oldNo++));
    } else if (raw.startsWith('\\')) {
      out.add(DiffLine(DiffLineType.meta, raw));
    } else if (raw.isNotEmpty || out.isNotEmpty) {
      out.add(DiffLine(DiffLineType.ctx, raw.isEmpty ? '' : raw.substring(1), oldNo: oldNo++, newNo: newNo++));
    }
  }
  while (out.isNotEmpty && out.last.type == DiffLineType.ctx && out.last.text.isEmpty && out.last.oldNo != null) {
    out.removeLast();
  }
  return markInlineChanges(out);
}

/// Unified diff, VS Code inline-diff colours, one horizontal scroll for the whole view.
class DiffView extends StatelessWidget {
  const DiffView({super.key, required this.lines, required this.path});
  final List<DiffLine> lines;
  final String path;

  @override
  Widget build(BuildContext context) {
    final lang = languageFor(path);
    final maxLen = lines.fold<int>(0, (m, l) => l.text.length > m ? l.text.length : m);
    final gutter = 2 * 5 * _charWidth + 20;
    return LayoutBuilder(builder: (context, box) {
      final width = (gutter + (maxLen + 4) * _charWidth).clamp(box.maxWidth, 20000.0);
      return SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: SizedBox(
          width: width,
          child: ListView.builder(
            itemCount: lines.length,
            itemExtent: _lineHeight,
            itemBuilder: (_, i) => diffRow(lines[i], lang),
          ),
        ),
      );
    });
  }
}

/// One diff line: optional old/new line numbers, +/− marker, highlighted text.
Widget diffRow(DiffLine l, String? lang, {bool numbers = true}) {
  final bg = switch (l.type) {
    DiffLineType.add => RiftColors.addedBg,
    DiffLineType.del => RiftColors.removedBg,
    DiffLineType.hunk => RiftColors.hunkBg,
    _ => Colors.transparent,
  };
  final num = TextStyle(fontFamily: monoFont, fontSize: 11, color: RiftColors.textDim.withValues(alpha: 0.7));
  String n(int? v) => v == null ? '' : '$v';
  return Container(
    color: bg,
    height: _lineHeight,
    child: Row(children: [
      if (numbers) ...[
        SizedBox(width: 5 * _charWidth, child: Text(n(l.oldNo), textAlign: TextAlign.right, style: num)),
        const SizedBox(width: 6),
        SizedBox(width: 5 * _charWidth, child: Text(n(l.newNo), textAlign: TextAlign.right, style: num)),
      ] else
        const SizedBox(width: 4),
      SizedBox(
        width: 14,
        child: Text(l.type == DiffLineType.add ? '+' : l.type == DiffLineType.del ? '−' : '', textAlign: TextAlign.center, style: _base.copyWith(color: l.type == DiffLineType.add ? RiftColors.added : RiftColors.removed)),
      ),
      Expanded(
        child: l.type == DiffLineType.hunk || l.type == DiffLineType.meta
            ? Text(l.text, style: _base.copyWith(color: RiftColors.textDim), maxLines: 1, softWrap: false)
            : Stack(clipBehavior: Clip.none, children: [
                if (l.from != null && l.to! > l.from!)
                  Positioned(
                    left: _col(l.text, l.from!) * _charWidth,
                    width: (_col(l.text, l.to!) - _col(l.text, l.from!)) * _charWidth,
                    top: 0,
                    bottom: 0,
                    child: ColoredBox(color: l.type == DiffLineType.add ? RiftColors.addedWord : RiftColors.removedWord),
                  ),
                Text.rich(highlightLine(l.text, lang), maxLines: 1, softWrap: false),
              ]),
      ),
    ]),
  );
}

/// Display column of character [i], counting a tab as 4 columns.
int _col(String text, int i) {
  var c = 0;
  for (var k = 0; k < i && k < text.length; k++) {
    c += text.codeUnitAt(k) == 9 ? 4 : 1;
  }
  return c;
}

/// Width a diff needs so long lines scroll sideways instead of clipping.
double diffWidth(List<DiffLine> lines, {bool numbers = true}) {
  final maxLen = lines.fold<int>(0, (m, l) => l.text.length > m ? l.text.length : m);
  return (numbers ? 2 * 5 * _charWidth + 20 : 18) + (maxLen + 4) * _charWidth;
}

/// Whole file with line numbers and highlighting.
class CodeView extends StatelessWidget {
  const CodeView({super.key, required this.content, required this.path, this.line, this.changed = const {}});
  final String content;
  final String path;
  /// 1-based line to scroll to and highlight.
  final int? line;
  /// 1-based lines to mark as added (a change just made to the file).
  final Set<int> changed;
  @override
  Widget build(BuildContext context) {
    final lines = content.split('\n');
    final lang = languageFor(path);
    final maxLen = lines.fold<int>(0, (m, l) => l.length > m ? l.length : m);
    final digits = '${lines.length}'.length + 1;
    return LayoutBuilder(builder: (context, box) {
      final width = ((digits + maxLen + 4) * _charWidth + 16).clamp(box.maxWidth, 20000.0);
      return SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: SizedBox(
          width: width,
          child: ListView.builder(
            controller: line == null ? null : ScrollController(initialScrollOffset: ((line! - 4).clamp(0, lines.length) * _lineHeight).toDouble()),
            itemCount: lines.length,
            itemExtent: _lineHeight,
            padding: const EdgeInsets.symmetric(vertical: 8),
            itemBuilder: (_, i) => Container(
              color: line == i + 1 ? RiftColors.hunkBg : changed.contains(i + 1) ? RiftColors.addedBg : null,
              child: Row(children: [
              SizedBox(
                width: digits * _charWidth,
                child: Text('${i + 1}', textAlign: TextAlign.right, style: TextStyle(fontFamily: monoFont, fontSize: 11, color: RiftColors.textDim.withValues(alpha: 0.7))),
              ),
              const SizedBox(width: 12),
              Expanded(child: Text.rich(highlightLine(lines[i], lang), maxLines: 1, softWrap: false)),
            ])),
          ),
        ),
      );
    });
  }
}
