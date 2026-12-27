import 'package:flutter_test/flutter_test.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:rift/features/chat/rich_markdown.dart';

String html(String s) => md.markdownToHtml(s, inlineSyntaxes: fileInlineSyntaxes(), extensionSet: md.ExtensionSet.gitHubFlavored);

void main() {
  test('file names in code spans and prose become file links', () {
    expect(html('I modified `main.dart`.'), contains('<a href="riftfile:main.dart"><code>main.dart</code></a>'));
    expect(html('See app/lib/main.dart:42 for it'), contains('<a href="riftfile:app%2Flib%2Fmain.dart%3A42">app/lib/main.dart:42</a>'));
  });

  test('images and paths outside the project become file links', () {
    expect(html('Saved `/tmp/shot.png`.'), contains('<a href="riftfile:%2Ftmp%2Fshot.png"><code>/tmp/shot.png</code></a>'));
    expect(html('Saved to /private/tmp/a-b/shot.png.'), contains('<a href="riftfile:%2Fprivate%2Ftmp%2Fa-b%2Fshot.png">'));
    expect(html('See ~/Desktop/plan.pdf'), contains('<a href="riftfile:~%2FDesktop%2Fplan.pdf">'));
    expect(html('https://example.com/a/shot.png'), isNot(contains('riftfile:')));
  });

  test('URLs, domains and plain code stay as they are', () {
    final h = html('Open https://github.com/a/b/blob/main/lib/main.dart or example.com, run `npm test`, v1.2');
    expect(h, isNot(contains('riftfile:')));
    expect(h, contains('<a href="https://github.com/a/b/blob/main/lib/main.dart">'));
    expect(h, contains('<code>npm test</code>'));
  });

  test('explicit links keep their target', () {
    expect(html('[Fix login](https://app.clickup.com/t/abc123)'), contains('<a href="https://app.clickup.com/t/abc123">Fix login</a>'));
  });
}
