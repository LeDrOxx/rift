import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:rift/core/host.dart';
import 'package:rift/core/pip.dart';
import 'package:rift/core/providers.dart';
import 'package:rift/core/rpc_client.dart';
import 'package:rift/core/speech.dart';
import 'package:rift/core/theme.dart';
import 'package:rift/features/chat/pip_view.dart';
import 'package:rift/features/settings/notifications_sheet.dart';
import 'package:rift/features/settings/settings_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Set to a folder to also write a picture of each state there (macOS fonts).
final _shots = Platform.environment['SETTINGS_SHOTS'];

const _settings = {
  'permissionMode': 'default', 'maxTurns': 200, 'subagents': true, 'autoHotReload': true, 'notifications': true,
  'previewMode': 'both', 'ntfyTopic': 'rift-4f9c1e7ab2d84c06', 'ntfyServer': 'https://ntfy.sh',
};

class _Client extends RiftClient {
  _Client() : super(host: 'studio.example.ts.net', token: 't') {
    state = ConnState.connected;
    hello = {
      'agentVersion': '0.3.12',
      'account': {'ok': true, 'subscriptionType': 'max', 'email': 'me@example.com'},
      'settings': _settings,
    };
  }
  final sets = <Map<String, dynamic>>[];

  /// Holds back `settings.set` replies until completed.
  Completer<void>? gate;
  var saved = Map<String, dynamic>.of(_settings);

  @override
  Future<dynamic> call(String method, [Map<String, dynamic> params = const {}, Duration timeout = const Duration(seconds: 60)]) async {
    if (method == 'usage.get') {
      final now = DateTime.now();
      return {
        'available': true, 'fetchedAt': now.millisecondsSinceEpoch, 'extraUsageEnabled': false,
        'windows': [
          {'key': 'five_hour', 'label': 'Session (5-hour)', 'usedPercent': 38, 'resetsAt': now.add(const Duration(hours: 2, minutes: 11)).millisecondsSinceEpoch},
          {'key': 'seven_day', 'label': 'Weekly (all models)', 'usedPercent': 74, 'resetsAt': now.add(const Duration(days: 3)).millisecondsSinceEpoch},
        ],
      };
    }
    if (method != 'settings.set') return {'ok': true};
    sets.add(params);
    await gate?.future;
    return saved = {...saved, ...params};
  }
}

class _Paired extends PairingNotifier {
  @override
  Future<Pairing?> build() async => (host: 'studio.example.ts.net', token: 't', ip: null);
}

void main() {
  late _Client client;

  setUpAll(() async {
    if (_shots == null) return;
    for (final f in ['Roboto', 'CupertinoSystemText', '.SF UI Text', 'Menlo']) {
      final file = File(f == 'Menlo' ? '/System/Library/Fonts/Menlo.ttc' : '/System/Library/Fonts/SFNS.ttf');
      await (FontLoader(f)..addFont(Future.value(ByteData.sublistView(file.readAsBytesSync())))).load();
    }
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PackageInfo.setMockInitialValues(appName: 'Rift', packageName: 'rift', version: '0.2.28', buildNumber: '32', buildSignature: '');
    Host.fromHello({'host': {'os': 'darwin', 'name': 'Studio'}, 'capabilities': <String>[]});
    client = _Client();
    SpeechService.instance.enabled = false;
  });

  final boundary = GlobalKey();
  Future<void> shot(WidgetTester t, String name) async {
    if (_shots == null) return;
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await t.pump();
    await expectLater(find.byKey(boundary), matchesGoldenFile(Uri.file('$_shots/$name.png')));
  }

  Future<void> show(WidgetTester t, {Size size = const Size(393, 1900), double scale = 1}) async {
    t.view.physicalSize = size * 2;
    t.view.devicePixelRatio = 2;
    addTearDown(t.view.reset);
    final c = ProviderContainer(overrides: [clientProvider.overrideWithValue(client), pairingProvider.overrideWith(_Paired.new)]);
    addTearDown(c.dispose);
    await t.pumpWidget(RepaintBoundary(
      key: boundary,
      child: UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: riftTheme(),
          builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)), child: child!),
          home: const SettingsScreen(),
        ),
      ),
    ));
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));
    addTearDown(() => t.pumpWidget(const SizedBox()));
  }

  Finder toggle(String title) => find.descendant(of: find.ancestor(of: find.text(title), matching: find.byType(MergeSemantics)), matching: find.byType(Switch));
  bool isOn(WidgetTester t, String title) => t.widget<Switch>(toggle(title)).value;

  testWidgets('shows the plan, usage and every setting', (t) async {
    await show(t);
    expect(find.text('Claude Max'), findsOneWidget);
    expect(find.text('62% left'), findsOneWidget);
    expect(find.text('26% left'), findsOneWidget);
    for (final s in ['Permissions', 'Turn limit', 'Subagents', 'I build', 'Auto hot reload', 'Read replies aloud', 'Push notifications', 'Studio', 'Online']) {
      expect(find.text(s), findsOneWidget, reason: s);
    }
    // Values line up on the right, whatever their length.
    expect(t.getTopRight(find.text('200')).dx, t.getTopRight(find.text('Ask before edits')).dx);
    await shot(t, 'main');
  });

  testWidgets('a picker saves the choice', (t) async {
    await show(t, size: const Size(393, 852));
    await t.scrollUntilVisible(find.text('Permissions'), 200, scrollable: find.byType(Scrollable).first);
    await t.tap(find.text('Permissions'));
    await t.pumpAndSettle();
    await shot(t, 'permissions');
    await t.tap(find.text('Plan mode'));
    await t.pumpAndSettle();
    expect(client.sets, [{'permissionMode': 'plan'}]);
    expect(find.text('Plan mode'), findsOneWidget);
  });

  testWidgets('a switch moves right away, and goes back if saving fails', (t) async {
    await show(t);
    client.gate = Completer();
    await t.tap(find.text('Subagents'));
    await t.pump();
    expect(isOn(t, 'Subagents'), isFalse);
    client.gate!.completeError(RpcException('X', 'Nope'));
    await t.pump();
    await t.pump();
    expect(isOn(t, 'Subagents'), isTrue);
    await t.pump(const Duration(seconds: 1));
    expect(find.byType(SnackBar), findsOneWidget);
  });

  testWidgets('offline, computer settings are locked and phone settings still work', (t) async {
    client.state = ConnState.offline;
    await show(t);
    await t.tap(find.text('Subagents'));
    await t.tap(find.text('Permissions'));
    await t.pump(const Duration(milliseconds: 400));
    expect(client.sets, isEmpty);
    expect(find.text('What Claude may do without asking you first.'), findsNothing);
    expect(find.text('Offline'), findsOneWidget);
    await t.tap(find.text('Read replies aloud'));
    await t.pump();
    expect(isOn(t, 'Read replies aloud'), isTrue);
    expect(find.text('Speed'), findsOneWidget);
    await shot(t, 'offline');
  });

  testWidgets('notification setup opens from its row, which hides when pushes are off', (t) async {
    await show(t, size: const Size(393, 1900));
    await t.tap(find.textContaining('Set up on this'));
    await t.pumpAndSettle();
    expect(find.byType(NotificationsSheet), findsOneWidget);
    expect(find.text('rift-4f9c1e7ab2d84c06'), findsOneWidget);
    await shot(t, 'notifications');
    await t.tapAt(const Offset(10, 10));
    await t.pumpAndSettle();
    await t.tap(find.text('Push notifications'));
    await t.pump();
    await t.pump();
    expect(find.textContaining('Set up on this'), findsNothing);
  });

  testWidgets('the floating window style is picked from live previews', (t) async {
    final pip = PipService.instance..supported = true;
    addTearDown(() => pip
      ..supported = false
      ..minimal = false);
    await show(t, size: const Size(393, 852));
    await t.scrollUntilVisible(find.text('Window style'), 200, scrollable: find.byType(Scrollable).first);
    await t.ensureVisible(find.text('Window style'));
    await t.pump();
    expect(find.text('Detailed'), findsOneWidget);
    await t.tap(find.text('Window style'));
    // Never settles: the previews pulse.
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    final previews = t.widgetList<PipView>(find.byType(PipView)).map((p) => p.snapshot!.minimal);
    expect(previews, [false, true]);
    await shot(t, 'pip_style');
    await t.tap(find.text('Minimal'));
    await t.pumpAndSettle();
    expect(pip.minimal, true);
    expect(find.byType(PipView), findsNothing);
    expect(find.text('Minimal'), findsOneWidget);
    await pip.setEnabled(false);
    await t.pump();
    expect(find.text('Window style'), findsNothing);
    await pip.setEnabled(true);
  });

  testWidgets('fits a small phone with large text', (t) async {
    SpeechService.instance.enabled = true;
    await show(t, size: const Size(320, 6000), scale: 1.8);
    expect(t.takeException(), isNull);
    await shot(t, 'large_text');
    await t.tap(find.textContaining('Set up on this'));
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  });
}
