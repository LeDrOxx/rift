import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rift/core/rift_orbit.dart';
import 'package:rift/core/rpc_client.dart';
import 'package:rift/core/theme.dart';
import 'package:rift/features/chat/chat_controller.dart';
import 'package:rift/features/chat/composer.dart';
import 'package:rift/features/chat/empty_chat.dart';
import 'package:rift/features/chat/working_line.dart';
import 'package:shared_preferences/shared_preferences.dart';

Widget _app(Widget child, {bool still = false}) => MaterialApp(
  theme: riftTheme(),
  builder: (c, w) => MediaQuery(data: MediaQuery.of(c).copyWith(disableAnimations: still), child: w!),
  home: Scaffold(body: child),
);

void main() {
  late ChatController chat;
  setUp(() => chat = ChatController(RiftClient(host: 'mac', token: 't'), 's', project: '/x/shop'));

  test('the working line says what Claude is doing', () {
    chat.state = 'running';
    expect(activityLabel(chat), 'Thinking');
    chat.items.add(ChatItem(ItemKind.tool, id: '1', text: 'Read', data: {'file_path': '/x/shop/lib/cart.dart'}));
    expect(activityLabel(chat), 'Reading cart.dart');
    expect(activityMotion(chat), BlobMotion.read);
    chat.items.last.done = true;
    expect(activityLabel(chat), 'Thinking');
    chat.items.add(ChatItem(ItemKind.assistant, text: 'Hi')..streaming = true);
    expect(activityLabel(chat), 'Writing');
    expect(activityMotion(chat), BlobMotion.write);
    chat.state = 'waiting';
    expect(activityLabel(chat), 'Waiting for you');
    expect(activityMotion(chat), BlobMotion.wait);
  });

  testWidgets('working line and logo run, and rest with reduced motion', (t) async {
    chat.state = 'running';
    await t.pumpWidget(_app(WorkingLine(chat: chat)));
    await t.pump(const Duration(milliseconds: 500));
    expect(find.text('Thinking…'), findsOneWidget);
    expect(find.byType(RiftOrbit), findsNothing); // it isn't Rift that's working
    await t.pumpWidget(_app(const RiftOrbit(size: 100, intro: true), still: true));
    await t.pumpAndSettle(); // would time out if it kept animating
  });

  for (final size in const [Size(390, 700), Size(320, 260)]) {
    testWidgets('a new chat fits $size and its cards fill the composer', (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = size;
      addTearDown(t.view.reset);
      final input = TextEditingController();
      await t.pumpWidget(_app(EmptyChat(chat: chat, input: input)));
      await t.pump(const Duration(seconds: 2));
      expect(find.text('What should we build in shop?'), findsOneWidget);
      await t.ensureVisible(find.text('Review my changes'));
      await t.pump();
      await t.tap(find.text('Review my changes'));
      expect(input.text, 'Review my uncommitted changes');
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('a copied image is offered above the keyboard until dismissed', (t) async {
    SharedPreferences.setMockInitialValues({});
    int? id = 7;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('rift/clipboard'), (c) async => c.method == 'imageId' ? id : null);
    await t.pumpWidget(_app(Align(alignment: Alignment.bottomCenter, child: Composer(chat: chat, controller: TextEditingController(), busy: false, sending: false, onSend: (_, _) async => true, onStop: () {}))));
    await t.pumpAndSettle();
    expect(find.text('Paste copied image'), findsNothing);
    await t.tap(find.byType(TextField));
    await t.pumpAndSettle();
    expect(find.text('Paste copied image'), findsOneWidget);
    await t.tap(find.bySemanticsLabel('Dismiss'));
    await t.pumpAndSettle();
    expect(find.text('Paste copied image'), findsNothing);
    expect((await SharedPreferences.getInstance()).getBool('clipDismissed'), isTrue);
    id = 8; // iOS can change the id without a new copy
    await t.pump(const Duration(seconds: 1)); // not a double tap
    await t.tap(find.byType(TextField));
    await t.pumpAndSettle();
    expect(find.text('Paste copied image'), findsNothing);
    id = null; // the image is gone…
    await t.pump(const Duration(seconds: 1)); // not a double tap
    await t.tap(find.byType(TextField));
    await t.pumpAndSettle();
    id = 9; // …and a new one was copied
    await t.pump(const Duration(seconds: 1)); // not a double tap
    await t.tap(find.byType(TextField));
    await t.pumpAndSettle();
    expect(find.text('Paste copied image'), findsOneWidget);
  });
}
