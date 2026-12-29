import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rift/core/deep_link.dart';
import 'package:rift/core/host.dart';
import 'package:rift/core/models.dart';
import 'package:rift/core/providers.dart';
import 'package:rift/core/rpc_client.dart';
import 'package:rift/core/widget_bridge.dart';
import 'package:rift/features/actions/action_sheet.dart';
import 'package:rift/features/actions/actions_model.dart';
import 'package:rift/features/actions/actions_row.dart';
import 'package:rift/features/actions/actions_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Client extends RiftClient {
  _Client() : super(host: 'mac.example.ts.net', token: 't') {
    state = ConnState.connected;
  }
  final calls = <(String, Map<String, dynamic>)>[];
  final feed = StreamController<RiftEvent>.broadcast();
  List<Map<String, dynamic>> actions = [];
  Map<String, dynamic>? state0;
  @override
  Stream<RiftEvent> get events => feed.stream;

  @override
  Future<dynamic> call(String method, [Map<String, dynamic> params = const {}, Duration timeout = const Duration(seconds: 60)]) async {
    calls.add((method, params));
    return switch (method) {
      'actions.list' => {'actions': actions, 'state': ?state0, 'controls': ['lock', 'sleep'], 'shell': 'zsh', 'shortcuts': true},
      'actions.file' => {'path': '/Users/me/clean.sh', 'content': 'docker prune', 'truncated': false},
      'actions.log' => {'lines': ['hello from the Mac']},
      'actions.run' => {...actions.firstWhere((a) => a['id'] == params['id']), 'run': {'state': 'running', 'startedAt': 5}},
      'actions.save' => {'id': 'new', ...params},
      'actions.widgetToken' => {'token': 'widget-token'},
      _ => {'ok': true},
    };
  }

  Iterable<Map<String, dynamic>> sent(String method) => calls.where((c) => c.$1 == method).map((c) => c.$2);
}

class _Conn extends ConnStateNotifier {
  @override
  ConnState build() => ConnState.offline;
  void set(ConnState s) => state = s;
}

class _Paired extends PairingNotifier {
  @override
  Future<Pairing?> build() async => (host: 'mac.example.ts.net', token: 't', ip: null);
}

Map<String, dynamic> _action(String id, {String name = 'Job', bool confirm = false, bool draft = false, bool widget = false, String? control}) => {
      'id': id, 'name': name, 'icon': 'bolt', 'kind': control == null ? 'script' : 'control', 'control': ?control,
      if (control == null) 'script': 'echo hi', 'confirm': confirm, 'pinned': true, 'widget': widget, 'draft': draft,
    };

void main() {
  late _Client client;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    Host.fromHello({'host': {'os': 'darwin'}, 'capabilities': ['actions']});
    client = _Client();
  });

  ProviderContainer container() => ProviderContainer(overrides: [
        clientProvider.overrideWithValue(client),
        connStateProvider.overrideWith(_Connected.new),
        pairingProvider.overrideWith(_Paired.new),
      ]);

  Future<ProviderContainer> show(WidgetTester t) async {
    final c = container();
    addTearDown(c.dispose);
    await t.pumpWidget(UncontrolledProviderScope(container: c, child: const MaterialApp(home: ActionsScreen())));
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));
    return c;
  }

  testWidgets('a plain action runs with one tap; one that asks runs after Run', (t) async {
    client.actions = [_action('a', name: 'Backup'), _action('s', name: 'Sleep', confirm: true, control: 'sleep')];
    await show(t);
    await t.tap(find.byTooltip('Run Backup'));
    await t.pump();
    expect(client.sent('actions.run'), [{'id': 'a'}]);

    await t.tap(find.byTooltip('Run Sleep'));
    await t.pump(const Duration(milliseconds: 300));
    expect(find.textContaining("can't reach your Mac again"), findsOneWidget);
    expect(client.sent('actions.run'), hasLength(1));
    await t.tap(find.text('Run'));
    await t.pump(const Duration(milliseconds: 300));
    expect(client.sent('actions.run').last, {'id': 's', 'confirmed': true});
  });

  testWidgets("Claude's draft can only be reviewed, and approving it saves draft: false", (t) async {
    client.actions = [_action('d', name: 'Clean Docker', draft: true)];
    await show(t);
    expect(find.byTooltip('Run Clean Docker'), findsNothing);
    await t.tap(find.text('Review'));
    await t.pumpAndSettle();
    expect(find.textContaining('Claude wrote this'), findsOneWidget);
    expect(find.text('echo hi'), findsOneWidget);
    await t.tap(find.text('Approve'));
    await t.pumpAndSettle();
    expect(client.sent('actions.save').single, containsPair('draft', false));
    expect(client.sent('actions.run'), isEmpty);
  });

  testWidgets('a link opens the action without running it, even twice', (t) async {
    client.actions = [_action('a', name: 'Backup')];
    final c = await show(t);
    c.read(linkedActionProvider.notifier).open('a');
    await t.pump();
    c.read(linkedActionProvider.notifier).open('a');
    await t.pumpAndSettle();
    expect(find.text('hello from the Mac'), findsOneWidget);
    expect(client.sent('actions.run'), isEmpty);
  });

  testWidgets('opened before the connection, the sheet says why it waits, then loads', (t) async {
    client.actions = [_action('a', name: 'Backup')];
    client.state = ConnState.offline;
    client.lastError = "Can't reach your Mac.";
    final conn = _Conn();
    final c = ProviderContainer(overrides: [
      clientProvider.overrideWithValue(client),
      connStateProvider.overrideWith(() => conn),
      pairingProvider.overrideWith(_Paired.new),
    ]);
    addTearDown(c.dispose);
    await t.pumpWidget(UncontrolledProviderScope(container: c, child: const MaterialApp(home: Scaffold(body: ActionSheetView(id: 'a')))));
    await t.pump();
    expect(find.text("Can't reach your Mac."), findsOneWidget);
    client.state = ConnState.connected;
    client.lastError = null;
    conn.set(ConnState.connected);
    await t.pumpAndSettle();
    expect(find.text('Backup'), findsOneWidget);
    expect(find.text('hello from the Mac'), findsOneWidget);
    expect(client.sent('actions.run'), isEmpty);
  });

  testWidgets('live state and output update the open sheet', (t) async {
    client.actions = [_action('a', name: 'Backup')];
    final c = await show(t);
    c.read(linkedActionProvider.notifier).open('a');
    await t.pumpAndSettle();
    client.feed.add(RiftEvent.fromJson({'seq': 0, 'ts': 1, 'type': 'action.state', 'data': {'id': 'a', 'run': {'state': 'running', 'startedAt': 9}}}));
    await t.pump();
    client.feed.add(RiftEvent.fromJson({'seq': 0, 'ts': 1, 'type': 'action.log', 'data': {'id': 'a', 'lines': ['step 1']}}));
    await t.pump();
    await t.pump();
    expect(find.text('hello from the Mac'), findsNothing);
    expect(find.text('step 1'), findsOneWidget);
    expect(find.text('Stop'), findsOneWidget);
  });

  testWidgets('mute is a switch that follows the computer', (t) async {
    client.actions = [_action('m', name: 'Mute', control: 'mute')..['run'] = {'state': 'done', 'startedAt': 1, 'endedAt': 2}];
    client.state0 = {'muted': true};
    await show(t);
    expect(find.text('Muted'), findsOneWidget);
    expect(find.textContaining('Done'), findsNothing);
    await t.tap(find.byType(Switch));
    await t.pump();
    expect(client.sent('actions.run').single, {'id': 'm', 'on': false});
    // Changed at the computer itself.
    client.feed.add(RiftEvent.fromJson({'seq': 0, 'ts': 1, 'type': 'action.state', 'data': {'id': 'm', 'run': {'state': 'done', 'startedAt': 9, 'endedAt': 9}}}));
    client.feed.add(RiftEvent.fromJson({'seq': 0, 'ts': 1, 'type': 'controls.state', 'data': {'muted': false}}));
    await t.pump();
    await t.pump();
    expect(find.text('Sound on'), findsOneWidget);
    expect(t.widget<Switch>(find.byType(Switch)).value, isFalse);
  });

  testWidgets('volume up shows the volume, and every quick tap counts', (t) async {
    client.actions = [_action('u', name: 'Volume up', control: 'volumeUp')..['run'] = {'state': 'running', 'startedAt': 9}];
    client.state0 = {'muted': false, 'volume': 40};
    final c = container();
    addTearDown(c.dispose);
    await t.pumpWidget(UncontrolledProviderScope(
      container: c,
      child: const MaterialApp(home: Scaffold(body: Column(children: [ActionsRow(), Expanded(child: ActionsScreen())]))),
    ));
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));
    expect(find.text('40%'), findsOneWidget);
    expect(find.text('Now at 40%'), findsOneWidget);
    expect(find.bySemanticsLabel('Volume up, Now at 40%'), findsOneWidget);
    // Still running: a tap adds a step instead of opening the output.
    await t.tap(find.text('Volume up').first);
    await t.tap(find.text('Volume up').first);
    await t.tap(find.byTooltip('Run Volume up'));
    await t.pump(const Duration(milliseconds: 300));
    expect(client.sent('actions.run'), hasLength(3));
    expect(find.byType(ActionSheetView), findsNothing);
    client.feed.add(RiftEvent.fromJson({'seq': 0, 'ts': 1, 'type': 'controls.state', 'data': {'muted': false, 'volume': 70}}));
    await t.pump();
    await t.pump();
    expect(find.text('70%'), findsOneWidget);
  });

  testWidgets('lock works one way: a locked computer has nothing to run', (t) async {
    client.actions = [_action('l', name: 'Lock', control: 'lock')];
    client.state0 = {'locked': true};
    final c = container();
    addTearDown(c.dispose);
    await t.pumpWidget(UncontrolledProviderScope(
      container: c,
      child: const MaterialApp(home: Scaffold(body: Column(children: [ActionsRow(), Expanded(child: ActionsScreen())]))),
    ));
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));
    expect(find.byTooltip('Run Lock'), findsNothing);
    await t.tap(find.text('Locked').first);
    await t.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('Unlock it at your Mac'), findsWidgets);
    expect(client.sent('actions.run'), isEmpty);
    // Unlocked at the computer: it can be locked again.
    client.feed.add(RiftEvent.fromJson({'seq': 0, 'ts': 1, 'type': 'controls.state', 'data': {'locked': false}}));
    await t.pump();
    await t.pump();
    expect(find.text('Unlocked'), findsOneWidget);
    await t.tap(find.byTooltip('Run Lock'));
    await t.pump();
    expect(client.sent('actions.run').single, {'id': 'l'});
  });

  testWidgets("the user's own script file is shown, kept, and never copied", (t) async {
    client.actions = [_action('f', name: 'Clean')..remove('script')..['file'] = '/Users/me/clean.sh'];
    final c = await show(t);
    expect(find.text('clean.sh'), findsOneWidget);
    c.read(linkedActionProvider.notifier).open('f');
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('Edit'));
    await t.pumpAndSettle();
    expect(find.text('docker prune'), findsOneWidget);
    // Icons say what they stand for.
    await t.tap(find.byTooltip('Change icon'));
    await t.pumpAndSettle();
    await t.tap(find.text('Clean up'));
    await t.pumpAndSettle();
    await t.tap(find.text('Save'));
    await t.pumpAndSettle();
    expect(client.sent('actions.save').single, allOf(containsPair('file', '/Users/me/clean.sh'), containsPair('icon', 'trash'), containsPair('timeoutSec', null)));
  });

  test('every icon has a name', () => expect(actionIconNames.keys, actionIcons.keys));

  test('links name an action', () {
    expect(linkedAction(Uri.parse('rift://action/abc-1')), 'abc-1');
    expect(linkedAction(Uri.parse('rift://action')), isNull);
    expect(linkedAction(Uri.parse('rift://chat?session=a')), isNull);
  });

  test('widget tiles open Rift when the app is locked or the action asks', () {
    final list = [for (final j in [_action('a', widget: true), _action('b', widget: true, confirm: true), _action('c'), _action('d', widget: true, draft: true)]) RiftAction.fromJson(j)];
    expect([for (final x in WidgetBridge.tiles(list, locked: false)) (x['id'], x['open'])], [('a', false), ('b', true)]);
    expect([for (final x in WidgetBridge.tiles(list, locked: true)) x['open']], [true, true]);
  });

  test('the widget gets its own token, never the phone\'s, and nothing without tiles', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final native = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('rift/widget'), (c) async {
      native.add(c);
      return null;
    });
    final c = container();
    addTearDown(c.dispose);
    await c.read(pairingProvider.future);
    client.actions = [_action('a')];
    final bridge = c.read(widgetBridgeProvider);
    await c.read(actionsProvider.notifier).refresh();
    await bridge.sync();
    expect(client.sent('actions.widgetToken'), isEmpty);
    expect(native.map((m) => m.method), everyElement('clear'));

    client.actions = [_action('a', widget: true)];
    await c.read(actionsProvider.notifier).refresh();
    await bridge.sync();
    final saved = native.last;
    expect(saved.method, 'save');
    expect(saved.arguments, allOf(contains('"token":"widget-token"'), contains('https://mac.example.ts.net/actions/run')));
    // The lock setting reaches the widget.
    SharedPreferences.setMockInitialValues({'faceIdLock': true});
    await bridge.sync();
    expect(native.last.arguments, contains('"open":true'));
  });
}

class _Connected extends ConnStateNotifier {
  @override
  ConnState build() => ConnState.connected;
}
