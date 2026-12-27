import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rift/core/theme.dart';
import 'package:rift/features/chat/message_selection.dart';
import 'package:rift/features/chat/message_text.dart';
import 'package:rift/features/chat/rich_markdown.dart';

const reply = '''
**Reply for Yasser:**

> Great, this covers **everything**.
> Three questions:
>
> 1. Which `fulfillmentStatus` values?
> 2. See [the doc](https://example.com/a), e.g.
>    - badges
>    - gift cards

What I'll retest''';

const sent = '''
Great, this covers everything.
Three questions:

1. Which fulfillmentStatus values?
2. See the doc (https://example.com/a), e.g.
   - badges
   - gift cards''';

void main() {
  String? clip;
  setUp(() {
    clip = null;
    TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') clip = (call.arguments as Map)['text'] as String;
      return null;
    });
  });

  Widget app(Widget body) => MaterialApp(
        theme: riftTheme(),
        builder: (_, child) => LegacyMaterialBridge(child: child!),
        home: Scaffold(body: SingleChildScrollView(child: body)),
      );

  test('plain text keeps structure and drops formatting', () {
    expect(plainMessage('# Hi\n\na_b & **c**\n\n- [x] done\n- <https://x.dev>\n\n```sh\nnpm test\n```\n\n> q'), 'Hi\n\na_b & c\n\n- [x] done\n- https://x.dev\n\nnpm test\n\n> q');
    expect(plainMessage('3. c\n4. d'), '3. c\n4. d');
    expect(plainMessage('| a | b |\n|---|---|\n| 1 | 2 |'), 'a | b\n1 | 2');
  });

  test('formatted versions', () {
    const src = '# Hi **you**\n\nA **b** _c_ `d`\nnext <3 & [x](https://x.dev)\n\n```sh\nls\n```';
    expect(chatMessage(src), '*Hi you*\n\nA *b* _c_ `d`\nnext <3 & x (https://x.dev)\n\n```\nls\n```');
    expect(htmlMessage(src), allOf(contains('<strong>b</strong>'), contains('<code>d</code><br />'), contains('next &lt;3 &amp; <a href="https://x.dev">x</a>')));
  });

  testWidgets('quote buttons sit in the gutter, left of the line, and share sends every format', (t) async {
    MethodCall? shared;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('rift/share'), (call) async {
      shared = call;
      return null;
    });
    await t.pumpWidget(app(const RichMarkdown(text: 'Text\n\n> **hello**', chat: null, gutter: claudeGutter)));
    final text = t.getTopLeft(find.text('Text', findRichText: true).first).dx;
    expect(text, claudeGutter);
    expect(t.getTopLeft(find.byTooltip('Copy message')).dx, 0);
    await t.pumpWidget(app(const RichMarkdown(text: '> **hello**', chat: null, gutter: claudeGutter)));
    expect(t.getTopLeft(find.byTooltip('Copy message')).dy, greaterThan(19), reason: 'clear of the Claude mark');
    expect(t.getTopRight(find.byTooltip('Copy message')).dx, lessThanOrEqualTo(t.getTopLeft(find.text('hello', findRichText: true).first).dx));
    await t.tap(find.byTooltip('Share with formatting'));
    await t.pump();
    expect(shared!.arguments, containsPair('plain', 'hello'));
    expect(shared!.arguments, containsPair('chat', '*hello*'));
    expect(shared!.arguments, containsPair('html', '<p><strong>hello</strong></p>\n'.trim()));
  });

  testWidgets('a quote has one button that copies the message as plain text', (t) async {
    await t.pumpWidget(app(const RichMarkdown(text: reply, chat: null)));
    await t.tap(find.byTooltip('Copy message'));
    await t.pump();
    expect(clip, sent);
    await t.pump(const Duration(seconds: 2));
  });

  testWidgets('quotes in lists get a button; nested quotes share one; replies without quotes have none', (t) async {
    await t.pumpWidget(app(const RichMarkdown(text: '1. Send:\n\n   > hello\n   >\n   > > inner', chat: null)));
    await t.tap(find.byTooltip('Copy message'));
    await t.pump();
    expect(clip, 'hello\n\n> inner');
    await t.pump(const Duration(seconds: 2));
    await t.pumpWidget(app(const RichMarkdown(text: 'No quote', chat: null)));
    expect(find.byTooltip('Copy message'), findsNothing);
  });

  testWidgets('selected text keeps its line breaks, and the menu copies the whole message', (t) async {
    await t.pumpWidget(app(MessageSelectionArea(
      message: () => 'whole message',
      child: const Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SelectionLines(trailingBreak: true, child: RichMarkdown(text: 'First\n\nSecond\n\n1. one\n2. two', chat: null, ownSelection: false)),
        SelectionLines(trailingBreak: true, child: Text('Next')),
      ]),
    )));
    await t.pump(); // nested selections register one frame later
    final region = t.state<SelectableRegionState>(find.byType(SelectableRegion));
    await t.longPressAt(t.getTopLeft(find.text('First', findRichText: true).first) + const Offset(10, 10));
    await t.pumpAndSettle();
    expect(find.text('Copy message'), findsOneWidget);
    expect(find.text('Select all'), findsNothing);
    region.selectAll(SelectionChangedCause.toolbar);
    await t.pumpAndSettle();
    await t.tap(find.text('Copy'));
    await t.pumpAndSettle();
    expect(clip, 'First\n\nSecond\n1. one\n2. two\n\nNext');

    await t.longPressAt(t.getTopLeft(find.text('First', findRichText: true).first) + const Offset(10, 10));
    await t.pumpAndSettle();
    await t.tap(find.text('Copy message'));
    await t.pumpAndSettle();
    expect(clip, 'whole message');
  });
}
