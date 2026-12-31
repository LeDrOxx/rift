import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rift/core/app_icons.dart';
import 'package:rift/core/deep_link.dart';
import 'package:rift/core/host.dart';
import 'package:rift/core/models.dart';
import 'package:rift/core/providers.dart';
import 'package:rift/core/rpc_client.dart';
import 'package:rift/core/theme.dart';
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

  /// Whether the agent can open a terminal window.
  bool window = true;
  @override
  Stream<RiftEvent> get events => feed.stream;

  @override
  Future<dynamic> call(String method, [Map<String, dynamic> params = const {}, Duration timeout = const Duration(seconds: 60)]) async {
    calls.add((method, params));
    return switch (method) {
      'actions.list' => {'actions': actions, 'state': ?state0, 'controls': ['lock', 'sleep', 'volume', 'volumeUp', 'openApp', 'openUrl'], 'shell': 'zsh', 'shortcuts': true, 'window': window},
      'actions.file' => {'path': '/Users/me/clean.sh', 'content': 'docker prune', 'truncated': false},
      'actions.apps' => [{'id': 'Music', 'name': 'Music'}, {'id': 'Safari', 'name': 'Safari'}],
      'actions.log' => {'lines': ['hello from the Mac'], 'run': ?actions.where((a) => a['id'] == params['id']).firstOrNull?['run']},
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
    // The sheet slides up; Backup's spinner keeps going behind it, so nothing ever settles.
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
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
    await t.tap(find.text('Name and icon'));
    await t.pumpAndSettle();
    await t.ensureVisible(find.text('Clean up'));
    await t.pumpAndSettle();
    await t.tap(find.text('Clean up'));
    await t.tap(find.text('Done'));
    await t.pumpAndSettle();
    await t.tap(find.text('Save'));
    await t.pumpAndSettle();
    expect(client.sent('actions.save').single, allOf(containsPair('file', '/Users/me/clean.sh'), containsPair('icon', 'trash'), containsPair('timeoutSec', null)));
  });

  group('adding an action asks one question at a time', () {
    Future<void> tap(WidgetTester t, Finder f) async {
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    Future<void> start(WidgetTester t) async {
      await show(t);
      await tap(t, find.byTooltip('New action'));
      expect(find.text('What should your Mac do?'), findsOneWidget);
    }

    testWidgets('a control takes a few taps, and going back keeps or replaces the answers', (t) async {
      await start(t);
      await tap(t, find.text('Control my Mac'));
      await tap(t, find.text('Volume up'));
      expect(find.text('How should it look?'), findsOneWidget);
      expect(find.widgetWithText(TextField, 'Volume up'), findsOneWidget);
      await tap(t, find.byTooltip('Back'));
      // The suggested name follows another choice; one the user typed stays.
      await tap(t, find.text('Lock'));
      await t.enterText(find.byType(TextField), 'Bye');
      await tap(t, find.byTooltip('Back'));
      await tap(t, find.text('Sleep'));
      expect(find.widgetWithText(TextField, 'Bye'), findsOneWidget);
      await tap(t, find.text('Continue'));
      expect(find.textContaining('Always on'), findsOneWidget);
      await tap(t, find.text('Add action'));
      expect(client.sent('actions.save').single, allOf(containsPair('control', 'sleep'), containsPair('name', 'Bye'), containsPair('icon', 'power'), containsPair('pinned', true), isNot(contains('id'))));
      expect(find.text('What should your Mac do?'), findsNothing);
    });

    testWidgets('an agent that cannot open a terminal window does not offer it', (t) async {
      client.window = false;
      await start(t);
      await tap(t, find.text('Run a script'));
      await t.enterText(find.byType(TextField), 'echo hi');
      await t.pump();
      await tap(t, find.text('Continue'));
      await t.enterText(find.byType(TextField), 'Say hi');
      await t.pump();
      await tap(t, find.text('Continue'));
      expect(find.text('Folder'), findsOneWidget);
      expect(find.text('Open a Terminal window'), findsNothing);
    });

    testWidgets('a double tap answers one question, not two', (t) async {
      await start(t);
      final at = t.getCenter(find.text('Open an app or website'));
      await t.tapAt(at);
      await t.pump(const Duration(milliseconds: 60));
      await t.tapAt(at);
      await t.pumpAndSettle();
      expect(find.text('What should it open?'), findsOneWidget);
    });

    testWidgets('an app, or a website typed the way people do', (t) async {
      await start(t);
      await tap(t, find.text('Open an app or website'));
      await t.enterText(find.byType(TextField), 'mus');
      await t.pump();
      expect(find.text('Safari'), findsNothing);
      await tap(t, find.text('Music'));
      expect(find.widgetWithText(TextField, 'Music'), findsOneWidget);
      await tap(t, find.byTooltip('Back'));
      await tap(t, find.text('Website'));
      await t.enterText(find.byType(TextField), 'not a site');
      await tap(t, find.text('Continue'));
      expect(find.text('What should it open?'), findsOneWidget);
      await t.enterText(find.byType(TextField), 'www.example.com');
      await t.pump();
      await tap(t, find.text('Continue'));
      await tap(t, find.text('Continue'));
      await tap(t, find.text('Add action'));
      expect(client.sent('actions.save').single, allOf(containsPair('arg', 'https://www.example.com'), containsPair('name', 'example.com'), containsPair('control', 'openUrl')));
    });

    testWidgets('a script needs text and a name, and is not thrown away without asking', (t) async {
      await start(t);
      await tap(t, find.text('Run a script'));
      await tap(t, find.text('Continue'));
      expect(find.text('What should it run?'), findsOneWidget);
      await t.enterText(find.byType(TextField), 'echo hi');
      await t.pump();
      await tap(t, find.byTooltip('Close'));
      expect(find.text('Discard this action?'), findsOneWidget);
      await tap(t, find.text('Cancel'));
      await tap(t, find.text('Continue'));
      await tap(t, find.text('Continue'));
      expect(find.text('How should it look?'), findsOneWidget);
      await t.enterText(find.byType(TextField), 'Say hi');
      await t.pump();
      await tap(t, find.text('Continue'));
      // The system's back goes one step back too.
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(find.text('How should it look?'), findsOneWidget);
      await tap(t, find.text('Continue'));
      // A Terminal window unless told otherwise, and the background only after a question.
      expect(find.text('You can watch it and answer it'), findsOneWidget);
      Future<void> pickBackground() async {
        await tap(t, find.text('Terminal window').last);
        await tap(t, find.text('Background').last);
        expect(find.text('Run it in the background?'), findsOneWidget);
      }

      await pickBackground();
      await tap(t, find.text('Run in background'));
      expect(find.text("It can't ask you anything"), findsOneWidget);
      await tap(t, find.text('Background').last);
      await tap(t, find.text('Terminal window').last);
      await pickBackground();
      await tap(t, find.text('Keep Terminal window'));
      expect(find.text('You can watch it and answer it'), findsOneWidget);
      await tap(t, find.text('Add action'));
      expect(client.sent('actions.save').single, allOf(containsPair('window', true), containsPair('kind', 'script'), containsPair('script', 'echo hi'), containsPair('name', 'Say hi'), containsPair('timeoutSec', null)));
    });
  });

  testWidgets('a script that waits is yellow and can be answered; Stop asks about its window', (t) async {
    Map<String, dynamic> run({bool waiting = false}) => {'state': 'running', 'startedAt': 5, 'window': true, 'input': true, if (waiting) 'waiting': true};
    client.actions = [_action('a', name: 'Setup')..['run'] = run(waiting: true)];
    await show(t);
    Future<void> settle() async {
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
      await t.pump(const Duration(milliseconds: 400));
    }

    void event(String type, Map<String, dynamic> data) => client.feed.add(RiftEvent(seq: 0, ts: 0, type: type, data: {'id': 'a', ...data}));
    Color? label(String text) => t.widget<Text>(find.text(text).last).style?.color;
    expect(label('Waiting for your answer'), RiftColors.warning);

    await t.tap(find.text('Setup'));
    await settle();
    event('action.log', {'lines': <String>[], 'partial': 'Password: ', 'hidden': true});
    await settle();
    expect(find.text('Password: '), findsOneWidget);
    expect(t.widget<TextField>(find.byType(TextField)).obscureText, isTrue);
    await t.enterText(find.byType(TextField), 'hunter2');
    await t.tap(find.byTooltip('Send'));
    await settle();
    expect(client.sent('actions.input').single, {'id': 'a', 'text': 'hunter2\r'});
    expect(find.text('hunter2'), findsNothing);
    event('action.state', {'run': run()});
    event('action.log', {'lines': ['Password: '], 'partial': '', 'hidden': false});
    await settle();
    // The same run goes on: what it printed before is still there.
    expect(find.text('hello from the Mac'), findsOneWidget);
    expect(find.text('Waiting for your answer'), findsNothing);
    expect(t.widget<TextField>(find.byType(TextField)).obscureText, isFalse);
    await t.tap(find.text('Ctrl-C'));
    await settle();
    expect(client.sent('actions.input').last, {'id': 'a', 'text': '\x03'});

    Future<void> stop(String answer) async {
      await t.tap(find.text('Stop'));
      await settle();
      expect(find.textContaining('Close that window too?'), findsOneWidget);
      await t.tap(find.text(answer));
      await settle();
    }

    await stop('Cancel');
    expect(client.sent('actions.stop'), isEmpty);
    await stop('Stop, keep window');
    await stop('Stop and close window');
    expect(client.sent('actions.stop'), [{'id': 'a'}, {'id': 'a', 'close': true}]);
  });

  testWidgets('dragging across "Not on Home" adds to Home or takes off it', (t) async {
    client.actions = [_action('a', name: 'One'), _action('b', name: 'Two'), _action('c', name: 'Three')..['pinned'] = false];
    final c = container();
    addTearDown(c.dispose);
    await t.pumpWidget(UncontrolledProviderScope(
      container: c,
      child: const MaterialApp(home: Scaffold(body: Column(children: [ActionsRow(), Expanded(child: ActionsScreen())]))),
    ));
    await t.pumpAndSettle();
    final row = find.byType(ActionsRow), list = find.byType(ActionsScreen);
    Finder inRow(String s) => find.descendant(of: row, matching: find.text(s));
    Finder inList(String s) => find.descendant(of: list, matching: find.text(s));
    Future<void> drag(Finder what, double to) async {
      final from = t.getCenter(what);
      final g = await t.startGesture(from);
      await t.pump(const Duration(milliseconds: 700));
      for (var i = 1; i <= 10; i++) {
        await g.moveTo(Offset(from.dx, from.dy + (to - from.dy) * i / 10));
        await t.pump(const Duration(milliseconds: 50));
      }
      await t.pump(const Duration(milliseconds: 400));
      await g.up();
      await t.pumpAndSettle();
    }

    expect(inRow('Three'), findsNothing);
    // The section title stays put.
    await drag(inList('NOT ON HOME'), t.getCenter(inList('One')).dy);
    expect(client.sent('actions.reorder'), isEmpty);

    await drag(inList('Three'), t.getTopLeft(inList('One')).dy - 20);
    expect(client.sent('actions.reorder').single, {'ids': ['c', 'a', 'b'], 'pinned': ['c', 'a', 'b']});
    expect(t.getCenter(inRow('Three')).dx, lessThan(t.getCenter(inRow('One')).dx));
    expect(find.textContaining('take it off Home'), findsOneWidget);

    await drag(inList('One'), t.getCenter(inList('NOT ON HOME')).dy + 40);
    expect(client.sent('actions.reorder').last, {'ids': ['c', 'b', 'a'], 'pinned': ['c', 'b']});
    expect(inRow('One'), findsNothing);
  });

  testWidgets('leaving changed settings asks; unchanged ones just close', (t) async {
    client.actions = [_action('a', name: 'Backup')];
    final c = await show(t);
    Future<void> edit() async {
      c.read(linkedActionProvider.notifier).open('a');
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('Edit'));
      await t.pumpAndSettle();
    }

    await edit();
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.text('Edit action'), findsNothing);
    await t.tap(find.byTooltip('Edit'));
    await t.pumpAndSettle();
    await t.ensureVisible(find.text('Ask before running'));
    await t.pumpAndSettle();
    await t.tap(find.text('Ask before running'));
    await t.pumpAndSettle();
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.text('Discard your changes?'), findsOneWidget);
    expect(client.sent('actions.save'), isEmpty);
  });

  test('every icon has a name', () => expect(actionIconNames.keys, actionIcons.keys));

  test('links name an action', () {
    expect(linkedAction(Uri.parse('rift://action/abc-1')), 'abc-1');
    expect(linkedAction(Uri.parse('rift://action')), isNull);
    expect(linkedAction(Uri.parse('rift://chat?session=a')), isNull);
  });

  testWidgets('a tile shows a dot while it runs, a check for a moment, and a red dot that stays', (t) async {
    client.actions = [_action('a', name: 'Backup')];
    final c = container();
    addTearDown(c.dispose);
    await t.pumpWidget(UncontrolledProviderScope(container: c, child: const MaterialApp(home: Scaffold(body: ActionsRow()))));
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));
    Future<void> run(String state, int startedAt) async {
      client.feed.add(RiftEvent.fromJson({'seq': 0, 'ts': 1, 'type': 'action.state', 'data': {'id': 'a', 'run': {'state': state, 'startedAt': startedAt}}}));
      await t.pump();
      await t.pump();
    }

    Color? dot() => t.widgetList<Container>(find.descendant(of: find.byType(RunMark), matching: find.byType(Container))).map((w) => (w.decoration as BoxDecoration?)?.color).firstOrNull;
    final check = find.descendant(of: find.byType(RunMark), matching: find.byType(AppIcon));
    expect(dot(), isNull);
    await run('running', 5);
    expect(dot(), RiftColors.added);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.bySemanticsLabel('Backup, running'), findsOneWidget);
    await run('done', 5);
    expect(dot(), isNull);
    expect(check, findsOneWidget);
    await t.pump(const Duration(seconds: 3));
    expect(check, findsNothing);
    await run('running', 6);
    await run('failed', 6);
    await t.pump(const Duration(seconds: 30));
    expect(dot(), RiftColors.error);
    expect(check, findsNothing);
  });

  test('widget tiles mark running scripts and anything that failed', () {
    RiftAction a(String state, {String? control}) => RiftAction.fromJson({..._action('a', widget: true, control: control), 'run': {'state': state, 'startedAt': 1}});
    Object? mark(RiftAction x) => WidgetBridge.tiles([x], locked: false).single['run'];
    expect([mark(a('running')), mark(a('failed')), mark(a('done')), mark(a('running', control: 'mute')), mark(a('failed', control: 'mute'))], ['running', 'failed', null, null, 'failed']);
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
