import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rift/core/theme.dart';
import 'package:rift/features/chat/rich_markdown.dart';

void main() {
  testWidgets('Markdown defaults follow the Rift theme', (t) async {
    await t.pumpWidget(MaterialApp(
      theme: riftTheme(),
      builder: (_, child) => LegacyMaterialBridge(child: child!),
      home: const Scaffold(body: RichMarkdown(text: '# Title', chat: null)),
    ));
    final finder = find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText() == 'Title');
    TextStyle? style;
    t.widget<RichText>(finder).text.visitChildren((s) {
      style = s.style?.color == null ? style : s.style;
      return true;
    });
    final expected = Theme.of(t.element(finder)).textTheme.headlineSmall!;
    expect(style?.color, expected.color);
    expect(style?.fontSize, expected.fontSize);
  });
}
