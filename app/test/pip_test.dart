import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rift/core/file_icon_images.dart';
import 'package:rift/core/file_icons.dart';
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

/// Has a theme icon for Dart files only.
class IconClient extends RiftClient {
  IconClient() : super(host: 'localhost', token: 't') {
    state = ConnState.connected;
  }
  @override
  Future<dynamic> call(String method, [Map<String, dynamic>? params, Duration timeout = const Duration(seconds: 30)]) async => {
        'icons': {
          for (final n in params!['names'] as List)
            if ('$n'.endsWith('.dart'))
              n: {'kind': 'img', 'src': 'data:image/svg+xml;base64,${base64Encode(utf8.encode('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24"><path d="M2 2h20v20h-20z" fill="#0000ff"/></svg>'))}'},
        },
      };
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

  List<String> rows(PipSnapshot s) => [for (final r in s.rows) '${r.kind.name}|${r.label}|${r.text.isEmpty ? r.files.replaceAll('\n', ', ') : r.text}'];
  ChatItem bash(String cmd, [String? desc]) => ChatItem(ItemKind.tool, text: 'Bash', data: {'command': cmd, 'description': ?desc});
  ChatItem edit(FilePatch p) => ChatItem(ItemKind.tool, text: 'Edit', data: {'file_path': p.path})..patch = p;

  test('the turn in short, like the chat', () {
    final c = chat();
    c.items.addAll([
      ChatItem(ItemKind.user, text: 'old'),
      edit(patch('old.dart', 9, 9)),
      ChatItem(ItemKind.user, text: 'Show me\nscreenshot'),
      ChatItem(ItemKind.tool, text: 'mcp__rift__app_status'),
      ChatItem(ItemKind.assistant, text: 'Now the **header**'),
      bash('cd /code/shop && cat lib/a.dart')..isError = true,
      bash('sleep 150'),
      edit(patch('lib/main.dart', 3, 1)),
    ]);
    var s = pipSnapshot(c);
    expect((s.title, s.status, s.tone, s.latest, s.hidden), ('shop', 'Editing main.dart', PipTone.working, 2, 0));
    expect(rows(s), ['user|You|Show me screenshot', 'tool|Rift|app status', 'message||Now the header', 'tool|Read|a.dart', 'tool|Bash|sleep 150', 'tool|Edit|main.dart']);
    expect(s.rows[3].failed, true);
    expect((s.rows.last.added, s.rows.last.removed), (3, 1));

    c.state = 'idle';
    c.items.add(ChatItem(ItemKind.result));
    s = pipSnapshot(c);
    expect((s.status, s.fromStart), ('Done', true));
    c.items.addAll([ChatItem(ItemKind.result, data: {'isError': true}), ChatItem(ItemKind.changes)]);
    expect(pipSnapshot(c).status, 'Stopped');
    expect(pipSnapshot(chat(online: false)).status, 'Reconnecting');
  });

  test('minimal: the status and what Claude says, nothing else', () {
    final c = chat()..items.addAll([ChatItem(ItemKind.assistant, text: 'old'), ChatItem(ItemKind.user, text: 'Fix it'), edit(patch('lib/a.dart', 3, 1)), shot('a')]);
    var s = pipSnapshot(c, minimal: true);
    expect(rows(s), ['user|You|Fix it'], reason: 'nothing said yet');
    c.items.addAll([ChatItem(ItemKind.assistant, text: 'Found **it**'), bash('npm test'), ChatItem(ItemKind.assistant, text: 'Now the test'), edit(patch('lib/main.dart', 3, 1))]);
    s = pipSnapshot(c, minimal: true);
    expect(rows(s), ['message||Found it', 'message||Now the test']);
    expect((s.status, s.latest, s.hidden, s.changes, s.image, s.toJson()['minimal']), ('Editing main.dart', 1, 0, null, null, true));
    expect(s == pipSnapshot(c), false);

    c.state = 'waiting';
    c.items.add(ChatItem(ItemKind.permission, id: 'p', text: 'Bash', data: {'input': {'command': 'git push'}}));
    s = pipSnapshot(c, minimal: true);
    expect((rows(s).last, s.latest), ('step||\$ git push', 1), reason: 'what it waits for still shows');
  });

  testWidgets('the style is kept, and an armed window changes at once', (t) async {
    await pip.init();
    pip.attach(chat());
    await t.pump();
    expect(updates().last['minimal'], false);
    await pip.setMinimal(true);
    await t.pump(const Duration(milliseconds: 260));
    expect(updates().last['minimal'], true);
    final next = PipService();
    await next.init();
    expect(next.minimal, true);
    next.dispose();
    await t.pump(const Duration(seconds: 1));
  });

  test('the command being run, and what Claude asks for, in detail', () {
    final c = chat();
    PipRow last(ChatItem it) {
      c.items.add(it);
      return pipSnapshot(c).rows.last;
    }

    var r = last(bash('cd /code/shop && npm test', 'Run the tests'));
    expect((r.kind, r.label, r.text), (PipRowKind.step, 'Run the tests', '\$ npm test'));
    expect(last(bash('flutter test test/a.dart test/b.dart')).files, 'a.dart\nb.dart');
    expect(last(bash('x' * 900)).text.length, lessThan(310));

    c.state = 'waiting';
    r = last(ChatItem(ItemKind.permission, id: 'p', text: 'Bash', data: {'input': {'command': 'git push'}}));
    expect((r.kind, r.text), (PipRowKind.step, '\$ git push'));
    c.items.last.resolution = 'allow';
    r = last(ChatItem(ItemKind.question, id: 'q', data: {'questions': [{'question': 'Which one?'}]}));
    expect((r.label, r.text), ('Question', 'Which one?'));
  });

  test('commands that only read or edit files show just the names', () {
    String last(ChatItem it) => rows(pipSnapshot(chat()..items.add(it))).last;
    expect(last(bash('cat lib/core/a.dart', 'Read the code')), 'tool|Read|a.dart');
    expect(last(bash('cd .. && grep -n "x.dart|y; z" protocol/PROTOCOL.md 2>&1 | head -5')), 'tool|Read|PROTOCOL.md');
    expect(last(bash("sed -n '1,9p' 'lib/a.dart'; sed -n 1,80p lib/b.dart lib/c.dart lib/a.dart")), 'tool|Read|b.dart, c.dart, +1');
    expect(last(bash("sed -i '' 's/a/b/' lib/a.dart")), 'tool|Edit|a.dart');
    expect(last(bash('python3 fix.py')..files = [patch('lib/a.dart', 2, 1)]), 'tool|Edit|a.dart');
    // Here the command matters.
    expect(last(bash('flutter test test/a.dart')), 'step||\$ flutter test test/a.dart');
    expect(last(bash('cat a.dart && npm test')), 'step||\$ cat a.dart && npm test');
    // So does all of what Claude asks for.
    final c = chat(state: 'waiting')..items.add(ChatItem(ItemKind.permission, id: 'p', text: 'Bash', data: {'input': {'command': 'cat lib/a.dart'}}));
    expect(rows(pipSnapshot(c)).last, 'step||\$ cat lib/a.dart');
  });

  test('long replies: the end while writing, else the start', () {
    final it = ChatItem(ItemKind.assistant, text: 'The answer ${'word ' * 600}the end');
    final c = chat()..items.add(it);
    String text() {
      final s = pipSnapshot(c);
      return s.rows[s.latest].text;
    }

    final before = text();
    expect(before, allOf(startsWith('…word'), endsWith('the end')));
    // The cut stays put as text arrives, so lines don't wrap anew.
    it.text += ' more';
    expect(text(), '$before more');
    c.state = 'idle';
    expect(text(), allOf(startsWith('The answer word'), endsWith('word…')));
  });

  test('changed files: this turn only, added up, latest first', () {
    final c = chat();
    c.items.addAll([
      edit(patch('old.dart', 9, 9)),
      ChatItem(ItemKind.user, text: 'go'),
      edit(patch('lib/a.dart', 1, 2)),
      edit(patch('lib/b.dart', 3, 0)),
      bash('x')..files = [patch('c.txt', 5, 0)],
      edit(patch('lib/failed.dart', 7, 7))..isError = true,
      edit(patch('lib/a.dart', 10, 20)),
    ]);
    expect(pipSnapshot(c).changes, (label: '3 files', files: 'a.dart\nc.txt\nb.dart', added: 19, removed: 22));
  });

  test('a busy turn: the message and the newest steps stay in view', () {
    final c = chat()..items.addAll([ChatItem(ItemKind.user, text: 'go'), ChatItem(ItemKind.assistant, text: 'word ' * 100)]);
    for (var i = 0; i < 30; i++) {
      c.items.add(bash('step $i'));
    }
    final s = pipSnapshot(c);
    expect((s.latest, s.hidden, s.rows.length), (1, 16, 16));
    const room = 190.0;
    final pieces = PipPainter.arrange(s, 274, room);
    expect(pieces.fold<double>(0, (a, p) => a + p.height + PipPainter.gap) - PipPainter.gap, lessThanOrEqualTo(room));
    expect(pieces.first.row, s.rows[1]);
    expect(pieces.first.lines, greaterThanOrEqualTo(3));
    expect(pieces.last.row!.text, '\$ step 29');
    final shown = pieces.where((p) => p.row != null).length - 1;
    expect(pieces[1].note, '+${30 - shown} earlier steps');
  });

  testWidgets('the newest image is loaded once; one that fails is left out', (t) async {
    await pip.init();
    final c = ImageChat(RiftClient(host: 'localhost', token: 't')..state = ConnState.connected)..state = 'running';
    c.items.addAll([shot('old'), ChatItem(ItemKind.user, text: 'go'), shot('a'), shot('b')]);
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

  testWidgets('file icons: badges first, then the theme\'s, kept through a reconnect', (t) async {
    final client = IconClient();
    FileIcons.instance.attach(client);
    addTearDown(() => FileIcons.instance.attach(null));
    var changed = 0;
    final sent = <String>[];
    final icons = FileIconImages(canDraw: () => true, send: (id, _) async => sent.add(id), onChanged: () => changed++);
    addTearDown(icons.dispose);
    Future<void> settle() => t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));

    await t.runAsync(() async {
      expect(icons.idFor('main.dart'), null);
      await Future<void>.delayed(const Duration(milliseconds: 10));
    });
    await settle();
    icons.idFor('main.dart');
    await settle();
    final themed = icons.idFor('main.dart')!;
    expect(themed, startsWith('img '));
    expect(icons.idFor('other.dart'), isNotNull);
    // No icon in the theme: the badge.
    icons.idFor('a.ts');
    await settle();
    expect(icons.idFor('a.ts'), startsWith('badge TS'));
    expect(sent.toSet(), icons.images.keys.toSet());
    expect(changed, sent.length);

    // The SVG is really in the image: its blue fills the middle.
    final px = await t.runAsync(() => icons.images[themed]!.toByteData());
    const middle = (24 * FileIconImages.pixels + 24) * 4;
    expect([for (var i = 0; i < 4; i++) px!.getUint8(middle + i)], [0, 0, 255, 255]);

    FileIcons.instance.attach(null);
    expect(icons.idFor('main.dart'), themed);

    // The window names each file's icon.
    final c = chat()..items.addAll([bash('cat lib/main.dart lib/a.ts lib/b.zzz'), edit(patch('lib/main.dart', 1, 0))]);
    expect(pipSnapshot(c, icon: (n) => n == 'a.ts' ? 'ts' : n == 'main.dart' ? 'dart' : null).icons, {'main.dart': 'dart', 'a.ts': 'ts'});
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
    expect(((updates().last['rows'] as List).single as Map)['text'], 'x' * 20);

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

  testWidgets('the dot pulses only while Claude works', (t) async {
    Future<Set<double>> seen(PipTone tone) async {
      await t.pumpWidget(MaterialApp(home: PipView(snapshot: PipSnapshot(title: 'shop', status: 'x', tone: tone))));
      final out = <double>{};
      for (var i = 0; i < 12; i++) {
        await t.pump(const Duration(milliseconds: 100));
        out.add(t.widget<FadeTransition>(find.descendant(of: find.byType(PipView), matching: find.byType(FadeTransition))).opacity.value);
      }
      return out;
    }

    expect((await seen(PipTone.working)).reduce((a, b) => a < b ? a : b), lessThan(0.3));
    for (final tone in [PipTone.waiting, PipTone.done, PipTone.error, PipTone.offline]) {
      expect(await seen(tone), {1.0}, reason: tone.name);
    }
    expect((await seen(PipTone.working)).length, greaterThan(4), reason: 'starts again');
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('paints every kind of row at any size', (t) async {
    addTearDown(t.view.reset);
    t.view.devicePixelRatio = 1;
    final all = [
      pipRow(PipRowKind.user, 'long ' * 40, label: 'You'),
      pipRow(PipRowKind.message, 'word ' * 200),
      pipRow(PipRowKind.tool, 'long_name' * 20, label: 'Edit', added: 1234, removed: 567),
      pipRow(PipRowKind.tool, '', files: '${'long_name' * 20}.dart\nb.dart\n+3', label: 'Read'),
      pipRow(PipRowKind.step, '\$ ${'npm test ' * 40}', label: 'Run ' * 30, files: 'a.dart', mono: true),
    ];
    for (final size in const [Size(150, 125), Size(420, 350)]) {
      t.view.physicalSize = size;
      for (final (done, minimal) in [(false, false), (true, false), (false, true), (true, true)]) {
        await t.pumpWidget(MaterialApp(
          home: PipView(
            image: png,
            snapshot: PipSnapshot(title: 'shop' * 30, status: 'Editing ' * 9, tone: PipTone.working, rows: all, latest: 1, message: done ? 1 : 2, fromStart: done, changes: (label: '9 files', files: 'a.dart\n' * 60, added: 1, removed: 2), image: 'a', moreImages: 3, since: DateTime.now(), minimal: minimal),
          ),
        ));
        await t.pump(const Duration(milliseconds: 400));
        expect(t.takeException(), isNull);
      }
    }
    await t.pumpWidget(const SizedBox());
  });
}
