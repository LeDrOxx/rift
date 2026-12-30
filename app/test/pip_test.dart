import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rift/core/pip.dart';
import 'package:rift/core/rpc_client.dart';
import 'package:rift/core/storage.dart';
import 'package:rift/features/chat/chat_controller.dart';
import 'package:rift/features/chat/edit_diff.dart';
import 'package:rift/features/chat/pip_view.dart';
import 'package:shared_preferences/shared_preferences.dart';

ChatController chat({String state = 'running', bool online = true}) {
  final client = RiftClient(host: 'localhost', token: 't')..state = online ? ConnState.connected : ConnState.offline;
  return ChatController(client, 's1', project: '/code/shop')..state = state;
}

FilePatch patch(String path, int added, int removed) => FilePatch.fromJson({'path': path, 'added': added, 'removed': removed, 'hunks': []});

class ImageChat extends ChatController {
  ImageChat(RiftClient client) : super(client, 's1', project: '/code/shop');
  final asked = <String>[];
  @override
  Future<Uint8List> attachmentBytes(String ref) async {
    asked.add(ref);
    if (ref == 'bad') throw Exception('gone');
    return png;
  }
}

final png = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==');

ChatItem shot(String ref) => ChatItem(ItemKind.tool, text: 'Read')..images = [{'ref': ref, 'kind': 'image'}];

void main() {
  final calls = <MethodCall>[];
  late PipService pip;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    calls.clear();
    TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('rift/pip'), (c) async {
      calls.add(c);
      return c.method == 'supported' ? true : null;
    });
    pip = PipService();
  });
  tearDown(() => pip.dispose());

  List<Object?> arms() => [for (final c in calls) if (c.method == 'arm') c.arguments];
  List<Map> updates() => [for (final c in calls) if (c.method == 'update') c.arguments as Map];
  Future<void> native(WidgetTester t, bool active) => t.binding.defaultBinaryMessenger.handlePlatformMessage('rift/pip', const StandardMethodCodec().encodeMethodCall(MethodCall('changed', active)), (_) {});

  test('status follows the chat', () {
    final c = chat();
    c.items.addAll([
      ChatItem(ItemKind.user, text: 'hi'),
      ChatItem(ItemKind.assistant, text: 'Now the **header**'),
      ChatItem(ItemKind.tool, id: '1', text: 'Edit', data: {'file_path': '/code/shop/main.dart'}),
    ]);
    final s = pipSnapshot(c, locked: false);
    expect((s.title, s.status, s.text, s.tone), ('shop', 'Editing main.dart', 'Now the header', PipTone.working));
    c.state = 'waiting';
    expect(pipSnapshot(c, locked: false).status, 'Needs you');
    c.state = 'idle';
    expect(pipSnapshot(c, locked: false).status, 'Done');
    c.items.addAll([ChatItem(ItemKind.result, data: {'isError': true}), ChatItem(ItemKind.changes)]);
    expect(pipSnapshot(c, locked: false).status, 'Stopped');
    c.items.add(ChatItem(ItemKind.user, text: 'next'));
    expect(pipSnapshot(c, locked: false).text, '', reason: 'not the previous turn\'s reply');
    expect(pipSnapshot(chat(online: false), locked: false).status, 'Reconnecting');
  });

  test('the current step: commands, searches and what Claude asks for', () {
    final c = chat();
    ChatItem bash(String cmd, [String? desc]) => ChatItem(ItemKind.tool, text: 'Bash', data: {'command': cmd, 'description': ?desc});
    PipStep? step(ChatItem it) {
      c.items.add(it);
      return pipSnapshot(c, locked: false).step;
    }

    expect(step(bash('cd /code/shop && npm test', 'Run the tests')), (title: 'Run the tests', detail: '\$ npm test', files: ''));
    expect(step(bash('cd "/a b"; ls'))!.detail, '\$ ls');
    expect(step(bash('cat lib/a.dart lib/b.dart'))!.files, 'a.dart, b.dart');
    expect(step(bash('x' * 900))!.detail.length, lessThan(310));
    expect(step(ChatItem(ItemKind.tool, text: 'Grep', data: {'pattern': 'PipView'}))!.detail, contains('PipView'));
    expect(step(ChatItem(ItemKind.tool, text: 'Edit', data: {'file_path': 'a.dart'})), null, reason: 'the status says it');
    expect(step(ChatItem(ItemKind.assistant, text: 'Next')), null);

    c.state = 'waiting';
    expect(step(ChatItem(ItemKind.permission, id: 'p', text: 'Bash', data: {'input': {'command': 'git push'}}))!.detail, '\$ git push');
    expect(pipSnapshot(c, locked: true).step, null);
    c.items.last.resolution = 'allow';
    expect(pipSnapshot(c, locked: false).step, null);
  });

  testWidgets('a crowded window keeps one line of the command', (t) async {
    addTearDown(t.view.reset);
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(300, 224);
    const step = (title: 'Run the tests', detail: '\$ npm test', files: 'a.dart');
    PipSnapshot snap(String text, int files) => PipSnapshot(
          title: 'shop', status: 'Running a command', tone: PipTone.working, text: text, step: step,
          files: [for (var i = 0; i < files; i++) (name: 'f$i', added: 1, removed: 0)], moreFiles: files,
        );
    Future<void> show(PipSnapshot s) async {
      await t.pumpWidget(MaterialApp(home: PipView(snapshot: s)));
      await t.pump(const Duration(milliseconds: 400));
      expect(t.takeException(), isNull);
    }

    await show(snap('Short', 0));
    expect(find.text('Run the tests'), findsOneWidget);
    expect(find.text('a.dart'), findsOneWidget);
    await show(snap('word ' * 100, 2));
    expect(find.text('\$ npm test'), findsOneWidget);
    expect(find.text('Run the tests'), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  test('app lock hides everything but a generic status', () {
    final c = chat();
    c.items.addAll([ChatItem(ItemKind.assistant, text: 'secret'), ChatItem(ItemKind.tool, id: '1', text: 'Edit', data: {'file_path': 'secret.dart'})..patch = patch('secret.dart', 1, 0)]);
    final s = pipSnapshot(c, locked: true);
    expect((s.title, s.status, s.text, s.files.length), ('Claude', 'Working', '', 0));
  });

  test('long replies: the end while working, the start when done', () {
    final it = ChatItem(ItemKind.assistant, text: 'The answer ${'word ' * 600}the end');
    final c = chat()..items.add(it);
    var s = pipSnapshot(c, locked: false);
    expect(s.text, allOf(startsWith('…word'), endsWith('the end')));
    // The cut stays put as text arrives, so lines don't wrap anew.
    final before = s.text;
    it.text += ' more';
    expect(pipSnapshot(c, locked: false).text, '$before more');
    c.state = 'idle';
    s = pipSnapshot(c, locked: false);
    expect(s.fromStart, true);
    expect(s.text, allOf(startsWith('The answer word'), endsWith('word…')));
    expect(s.text.length, lessThanOrEqualTo(501));
  });

  test('changed files: this turn only, added up, latest first', () {
    ChatItem edit(FilePatch p) => ChatItem(ItemKind.tool, text: 'Edit')..patch = p;
    final c = chat();
    c.items.addAll([
      edit(patch('old.dart', 9, 9)),
      ChatItem(ItemKind.user, text: 'go'),
      edit(patch('lib/a.dart', 1, 2)),
      edit(patch('lib/b.dart', 3, 0)),
      ChatItem(ItemKind.tool, text: 'Bash')..files = [patch('c.txt', 5, 0)],
      edit(patch('lib/failed.dart', 7, 7))..isError = true,
      edit(patch('lib/a.dart', 10, 20)),
    ]);
    final s = pipSnapshot(c, locked: false);
    expect(s.files, [(name: 'a.dart', added: 11, removed: 22), (name: 'c.txt', added: 5, removed: 0)]);
    expect(s.moreFiles, 1);
  });

  testWidgets('the newest image is loaded once; one that fails is left out', (t) async {
    await pip.init();
    final c = ImageChat(RiftClient(host: 'localhost', token: 't')..state = ConnState.connected)..state = 'running';
    c.items.addAll([shot('old'), ChatItem(ItemKind.user, text: 'go'), shot('a'), shot('b')]);
    expect(pipSnapshot(c, locked: true).image, null);
    pip.attach(c);
    await t.pump(const Duration(seconds: 1));
    expect((pip.snapshot.value!.image, pip.snapshot.value!.moreImages, pip.image.value!.ref), ('b', 1, 'b'));
    c.items.add(shot('bad'));
    c.notifyListeners();
    await t.pump(const Duration(milliseconds: 260));
    await t.pump(const Duration(milliseconds: 260));
    expect(pip.snapshot.value!.image, 'b');
    expect(c.asked, ['b', 'bad']);
    await t.pump(const Duration(seconds: 1));
  });

  testWidgets('armed only while working, updates are throttled', (t) async {
    await pip.init();
    final c = chat(state: 'idle');
    pip.attach(c);
    await t.pump();
    expect(arms(), isEmpty);

    c.state = 'running';
    final reply = ChatItem(ItemKind.assistant)..streaming = true;
    c.items.add(reply);
    c.notifyListeners();
    await t.pump();
    expect(arms(), [true]);
    expect(updates(), hasLength(1));
    for (var i = 0; i < 20; i++) {
      reply.text += 'x';
      c.notifyListeners();
    }
    await t.pump(const Duration(milliseconds: 260));
    expect(updates(), hasLength(2));
    expect(updates().last['text'], 'x' * 20);

    await native(t, true);
    c.state = 'idle';
    c.notifyListeners();
    await t.pump(const Duration(milliseconds: 260));
    expect(arms(), [true, false]);
    expect(updates().last['status'], 'Done', reason: 'an open window shows the end');
    await t.pump(const Duration(seconds: 1));
  });

  testWidgets('an open window keeps its chat until it closes', (t) async {
    await pip.init();
    final c = chat();
    pip.attach(c);
    await native(t, true);
    pip.detach(c);
    expect(pip.armed, true);
    await native(t, false);
    await t.pump(const Duration(seconds: 1));
    expect(pip.armed, false);
  });

  testWidgets('off in settings', (t) async {
    await Prefs.setFloatingChat(false);
    await pip.init();
    pip.attach(chat());
    await t.pump(const Duration(seconds: 1));
    expect(arms(), isEmpty);
  });

  testWidgets('fits small windows', (t) async {
    addTearDown(t.view.reset);
    t.view.devicePixelRatio = 1;
    PipSnapshot snap({required bool done, int more = 2}) => PipSnapshot(
          title: 'shop' * 30, status: 'Editing a_very_long_name.dart' * 3, tone: PipTone.working, text: 'word ' * 200, since: DateTime.now(), fromStart: done,
          files: [(name: 'long_name' * 9, added: 1234, removed: 567), (name: 'b.dart', added: 1, removed: 0)], moreFiles: more, image: 'a', moreImages: 3,
        );
    for (final size in const [Size(150, 112), Size(240, 179), Size(420, 314)]) {
      t.view.physicalSize = size;
      for (final done in [false, true]) {
        await t.pumpWidget(MaterialApp(home: PipView(snapshot: snap(done: done), image: done ? png : null)));
        await t.pump(const Duration(milliseconds: 400));
        expect(t.takeException(), isNull);
        expect(find.text('b.dart'), findsOneWidget);
        expect(find.text('+3'), findsOneWidget);
        expect(find.text('+2 more files'), findsOneWidget);
        expect(find.text('Open Rift to read more'), done ? findsOneWidget : findsNothing);
      }
    }
    await t.pumpWidget(const MaterialApp(home: PipView(snapshot: PipSnapshot(title: 'a', status: 'Done', tone: PipTone.done, text: 'Short', fromStart: true))));
    expect(find.text('Open Rift to read more'), findsNothing);
    await t.pumpWidget(const SizedBox());
  });
}
