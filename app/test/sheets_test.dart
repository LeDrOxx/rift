import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rift/core/sheets.dart';
import 'package:rift/core/theme.dart';

void main() {
  /// Opens a sheet from a button and returns a reader for its answer.
  Future<Object? Function()> open<T>(WidgetTester t, Future<T> Function(BuildContext) ask) async {
    Object? answer = 'unanswered';
    await t.pumpWidget(MaterialApp(
      theme: riftTheme(),
      home: Scaffold(body: Builder(builder: (c) => TextButton(onPressed: () async => answer = await ask(c), child: const Text('open')))),
    ));
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(find.byType(Dialog), findsNothing);
    return () => answer;
  }

  Future<bool> ask(BuildContext c) => confirm(c, 'Delete main?', 'Deletes the local branch.', ok: 'Delete', destructive: true);

  testWidgets('confirm: the button says yes; Cancel and tapping outside say no', (t) async {
    for (final (how, want) in [('Delete', true), ('Cancel', false), (null, false)]) {
      final answer = await open(t, ask);
      how == null ? await t.tapAt(const Offset(10, 10)) : await t.tap(find.text(how));
      await t.pumpAndSettle();
      expect(answer(), want, reason: '$how');
    }
  });

  testWidgets('confirm fits a small phone with very large text', (t) async {
    t.view
      ..physicalSize = const Size(320, 568)
      ..devicePixelRatio = 1;
    t.platformDispatcher.textScaleFactorTestValue = 3;
    addTearDown(t.view.reset);
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    final answer = await open(t, (c) => confirm(c, 'Push was rejected', 'The remote has commits this branch does not. ' * 4, ok: 'Force push'));
    expect(t.takeException(), isNull);
    await t.ensureVisible(find.text('Force push'));
    await t.pumpAndSettle();
    await t.tap(find.text('Force push'));
    await t.pumpAndSettle();
    expect(answer(), true);
  });

  testWidgets('askText: needs text, trims it, stays above the keyboard', (t) async {
    final answer = await open(t, (c) => askText(c, title: 'New branch', ok: 'Create branch', check: 'Check it out'));
    t.view.viewInsets = const FakeViewPadding(bottom: 900);
    addTearDown(t.view.reset);
    await t.pumpAndSettle();
    expect(t.getBottomLeft(find.text('Cancel')).dy, lessThan(600 - 900 / t.view.devicePixelRatio));

    await t.tap(find.text('Create branch'));
    await t.testTextInput.receiveAction(TextInputAction.done);
    await t.pumpAndSettle();
    expect(answer(), 'unanswered');

    await t.enterText(find.byType(TextField), ' feat/x ');
    await t.tap(find.text('Check it out'));
    await t.pump();
    await t.tap(find.text('Create branch'));
    await t.pumpAndSettle();
    expect(answer(), (text: 'feat/x', checked: false));
  });

  testWidgets('pickOption and chooseAction return what was picked', (t) async {
    var answer = await open(t, (c) => pickOption<String>(c, title: 'Reset?', current: null, destructive: 'hard', options: const [
          (value: 'soft', icon: null, title: 'Soft', subtitle: 'Keep'),
          (value: 'hard', icon: null, title: 'Hard', subtitle: 'Drop'),
        ]));
    expect(t.widget<Text>(find.text('Hard')).style!.color, RiftColors.error);
    await t.tap(find.text('Hard'));
    await t.pumpAndSettle();
    expect(answer(), 'hard');

    answer = await open(t, (c) => chooseAction<int>(c, title: 'Stop?', actions: const [
          (label: 'Both', value: 1, style: SheetActionStyle.primary),
          (label: 'One', value: 2, style: SheetActionStyle.secondary),
        ]));
    await t.tap(find.text('One'));
    await t.pumpAndSettle();
    expect(answer(), 2);
  });
}
