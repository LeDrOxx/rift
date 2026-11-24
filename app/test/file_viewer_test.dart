import 'package:flutter_test/flutter_test.dart';
import 'package:rift/features/files/file_viewer.dart';

void main() {
  test('previewKindOf picks a viewer by extension', () {
    expect(previewKindOf('a/b/README.md'), PreviewKind.markdown);
    expect(previewKindOf('logo.PNG'), PreviewKind.image);
    expect(previewKindOf('doc.pdf'), PreviewKind.pdf);
    expect(previewKindOf('index.html'), PreviewKind.html);
    expect(previewKindOf('icon.svg'), PreviewKind.svg);
    expect(previewKindOf('data.tsv'), PreviewKind.csv);
    expect(previewKindOf('clip.mov'), PreviewKind.external);
    expect(previewKindOf('main.dart'), PreviewKind.text);
    expect(previewKindOf('.env'), PreviewKind.text);
  });

  test('parseDelimited handles quotes, escapes and CRLF', () {
    expect(parseDelimited('a,b\r\n"x, y","say ""hi"""\n1,\n', ','), [
      ['a', 'b'],
      ['x, y', 'say "hi"'],
      ['1', ''],
    ]);
    expect(parseDelimited('a\tb', '\t'), [
      ['a', 'b'],
    ]);
  });
}
