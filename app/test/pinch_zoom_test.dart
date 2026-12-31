import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rift/core/pinch_zoom.dart';
import 'package:rift/core/theme.dart';
import 'package:rift/features/chat/message_selection.dart';
import 'package:rift/features/chat/rich_markdown.dart';

void main() {
  late ScrollController scroll;
  late int taps;

  Future<void> show(WidgetTester t, {String? markdown}) async {
    scroll = ScrollController();
    taps = 0;
    addTearDown(scroll.dispose);
    await t.pumpWidget(MaterialApp(
      theme: riftTheme(),
      builder: (_, child) => LegacyMaterialBridge(child: child!),
      home: Scaffold(
        body: PinchZoom(
          controller: scroll,
          child: MessageSelectionArea(
            message: () => null,
            child: ListView.builder(
              controller: scroll,
              reverse: true,
              itemCount: markdown == null ? 200 : 1,
              itemBuilder: (_, i) => markdown != null
                  ? RichMarkdown(text: markdown, chat: null, ownSelection: false)
                  : GestureDetector(onTap: () => taps++, child: SizedBox(height: 50, child: Text('row $i'))),
            ),
          ),
        ),
      ),
    ));
  }

  /// Moves two fingers from [from] to [to] apart, around [at].
  Future<void> pinch(WidgetTester t, double from, double to, {Offset at = const Offset(400, 300)}) async {
    final a = await t.startGesture(at - Offset(0, from / 2));
    final b = await t.startGesture(at + Offset(0, from / 2));
    for (var i = 1; i <= 5; i++) {
      final d = (from + (to - from) * i / 5) / 2;
      await a.moveTo(at - Offset(0, d));
      await b.moveTo(at + Offset(0, d));
      await t.pump();
    }
    await a.up();
    await b.up();
    await t.pump();
  }

  double height(WidgetTester t, String text) => t.getRect(find.ancestor(of: find.text(text), matching: find.byType(GestureDetector)).first).height;

  testWidgets('pinching in fits more, pinching out makes it bigger, within limits; Reset goes back', (t) async {
    await show(t);
    final rows = find.textContaining('row').evaluate().length;
    await pinch(t, 400, 200);
    expect(find.text('50%   Reset'), findsOneWidget);
    expect(height(t, 'row 0'), 25);
    expect(find.textContaining('row').evaluate().length, greaterThan(rows * 1.5));
    expect(taps, 0);

    await pinch(t, 400, 40);
    expect(find.text('35%   Reset'), findsOneWidget);
    await pinch(t, 50, 500);
    expect(find.text('150%   Reset'), findsOneWidget);
    await t.tap(find.text('150%   Reset'));
    await t.pump();
    scroll.jumpTo(0);
    await t.pump();
    expect(height(t, 'row 0'), 50);
    // The label doesn't stay for the screenshot.
    await t.pump(const Duration(seconds: 2));
    await t.pumpAndSettle();
    expect(t.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity, 0);
    expect(t.takeException(), isNull);
  });

  testWidgets('what is between the fingers stays there, also when a finger was already scrolling', (t) async {
    await show(t);
    scroll.jumpTo(3000);
    await t.pump();
    const at = Offset(400, 300);
    String under() => [for (final e in find.textContaining('row').evaluate()) (e.widget as Text).data!].firstWhere((r) {
      final box = t.getRect(find.ancestor(of: find.text(r), matching: find.byType(GestureDetector)).first);
      return box.top <= at.dy && box.bottom > at.dy;
    });
    final a = await t.startGesture(at - const Offset(0, 150));
    await a.moveBy(const Offset(0, 40));
    await a.moveBy(const Offset(0, -40));
    await t.pump();
    final before = under();
    final b = await t.startGesture(at + const Offset(0, 150));
    await t.pump();
    for (var d = 140.0; d >= 75; d -= 13) {
      await a.moveTo(at - Offset(0, d));
      await b.moveTo(at + Offset(0, d));
      await t.pump();
    }
    expect(under(), before);
    await a.up();
    await b.up();
    await t.pump();

    // One finger scrolls as usual afterwards, and follows the finger.
    final was = t.getTopLeft(find.text(before)).dy;
    await t.timedDrag(find.byType(ListView), const Offset(0, 100), const Duration(seconds: 1));
    await t.pumpAndSettle();
    expect(t.getTopLeft(find.text(before)).dy - was, closeTo(100, 25));
    await t.tapAt(at);
    expect(taps, 1);
    await t.pump(const Duration(seconds: 2));
  });

  testWidgets('a long, wide table fits once zoomed out', (t) async {
    t.view
      ..physicalSize = const Size(390, 700)
      ..devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final table = ['| Endpoint | Method | What it does | Status |', '|---|---|---|---|', for (var i = 0; i < 14; i++) '| /orders/$i | GET | Lists the orders of one store | Works |'].join('\n');
    await show(t, markdown: table);
    expect(t.getSize(find.byType(Table)).height, greaterThan(700));
    await pinch(t, 400, 180, at: const Offset(195, 350));
    final r = t.getRect(find.byType(Table));
    expect(r.top, greaterThanOrEqualTo(0));
    expect(r.height, lessThan(700));
    expect(r.right, lessThanOrEqualTo(390));
    await t.pump(const Duration(seconds: 2));
  });
}
