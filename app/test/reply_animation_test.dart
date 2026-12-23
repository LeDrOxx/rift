import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rift/core/theme.dart';
import 'package:rift/features/chat/chat_controller.dart';
import 'package:rift/features/chat/reply_animation.dart';

Widget _app(Widget child, {bool still = false}) => MaterialApp(
  theme: riftTheme(),
  builder: (context, c) => MediaQuery(
    data: MediaQuery.of(context).copyWith(disableAnimations: still),
    child: LegacyMaterialBridge(child: c!),
  ),
  home: Scaffold(body: SingleChildScrollView(child: child)),
);

String _text(WidgetTester t) => t.renderObjectList<RenderParagraph>(find.descendant(of: find.byType(SmoothReply), matching: find.byType(RichText))).map((p) => p.text.toPlainText()).join('\n');

const _reply = 'The quick brown fox jumps over the lazy dog, then has a long rest under a tree.';

void main() {
  testWidgets('a live reply is revealed gradually, then completely', (t) async {
    await t.pumpWidget(_app(const SmoothReply(text: _reply, streaming: true, fresh: true, chat: null)));
    await t.pump(const Duration(milliseconds: 16));
    await t.pump(const Duration(milliseconds: 80));
    final early = _text(t);
    expect(early.length, inExclusiveRange(0, _reply.length));
    expect(_reply, startsWith(early.trimRight()));
    await t.pumpWidget(_app(const SmoothReply(text: '$_reply Done.', streaming: false, fresh: true, chat: null)));
    await t.pumpAndSettle();
    expect(_text(t), '$_reply Done.');
    expect(t.takeException(), isNull);
  });

  testWidgets('history and reduced motion show everything at once', (t) async {
    await t.pumpWidget(_app(const SmoothReply(text: _reply, streaming: false, fresh: false, chat: null)));
    expect(_text(t), _reply);
    await t.pumpWidget(_app(const SmoothReply(key: ValueKey(2), text: _reply, streaming: true, fresh: true, chat: null), still: true));
    expect(_text(t), _reply);
  });

  testWidgets('lists, tables and code stream without errors', (t) async {
    const md = '# Hi 👩‍💻\n\n- one **bold**\n- [x] two\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n```dart\nfinal x = 1;\n```\n\nEnd `code` [l](https://a.b).';
    for (var i = 1; i <= md.length; i += 3) {
      await t.pumpWidget(_app(SmoothReply(text: md.substring(0, safeCut(md, i)), streaming: true, fresh: true, chat: null)));
      await t.pump(const Duration(milliseconds: 30));
      expect(t.takeException(), isNull);
    }
    await t.pumpWidget(_app(const SmoothReply(text: md, streaming: false, fresh: true, chat: null)));
    await t.pumpAndSettle();
    expect(_text(t), contains('End code l.'));
    expect(t.widget<Icon>(find.byIcon(Icons.check_box)).color, RiftColors.accentText);
  });

  for (final (name, md, color) in [
    ('prose', 'Hello there my friend', RiftColors.bg),
    ('prose after a code block', 'Hi\n\n```dart\nx\n```\n\nHello there my friend', RiftColors.bg),
    ('code', '```dart\nfinal answer = 42; // of course', RiftColors.panel),
  ]) {
    testWidgets('the newest text fades in: $name', (t) async {
      await t.pumpWidget(_app(SmoothReply(text: md, streaming: true, fresh: true, chat: null)));
      for (var i = 0; i < 14; i++) {
        await t.pump(const Duration(milliseconds: 16));
      }
      final faded = <double>[];
      expect(
        find.byType(TailFade),
        paints..everything((method, args) {
          if (method == #drawRect) {
            final c = (args[1] as Paint).color;
            if (c.a > 0 && c.a < 1 && c.toARGB32() & 0xFFFFFF == color.toARGB32() & 0xFFFFFF) faded.add(c.a);
          }
          return true;
        }),
      );
      expect(faded.length, greaterThan(5));
      expect(faded.first, greaterThan(faded.last));
    });
  }

  test('an item animates only once', () {
    final it = ChatItem(ItemKind.user)..fresh = true;
    expect(it.takeFresh(), isTrue);
    expect(it.takeFresh(), isFalse);
  });

  test('unfinished markdown is closed', () {
    expect(closeMarkdown('a **bo'), 'a **bo**');
    expect(closeMarkdown('a **'), 'a ');
    expect(closeMarkdown('a **bold*'), 'a **bold**');
    expect(closeMarkdown('a **bold**'), 'a **bold**');
    expect(closeMarkdown('run `npm'), 'run `npm`');
    expect(closeMarkdown('run `'), 'run ');
    expect(closeMarkdown('see [docs](https://a'), 'see docs');
    expect(closeMarkdown('* item'), '* item');
    expect(closeMarkdown('```js\na ** b `'), '```js\na ** b `');
    expect(closeMarkdown('text\n``'), 'text\n');
  });

  test('a cut never splits an emoji', () {
    const s = 'a👩‍💻b';
    expect(safeCut(s, 2), s.length - 1);
    expect(safeCut(s, 1), 1);
  });
}
