import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rift/core/errors.dart';
import 'package:rift/core/host.dart';
import 'package:rift/core/providers.dart';
import 'package:rift/core/rpc_client.dart';
import 'package:rift/core/theme.dart';
import 'package:rift/features/home/start_actions.dart';
import 'package:shared_preferences/shared_preferences.dart';

Map<String, dynamic> dir(String path, [String? kind]) => {'name': path.split('/').last, 'path': path, 'dir': true, 'kind': ?kind};

class _Client extends RiftClient {
  _Client(this.tree) : super(host: 'localhost', token: 't') {
    state = ConnState.connected;
  }
  final Map<String?, Map<String, dynamic>> tree;
  final opened = <String>[];
  @override
  Future<dynamic> call(String method, [Map<String, dynamic>? params, Duration timeout = const Duration(seconds: 30)]) async {
    final path = params!['path'] as String?;
    if (method == 'host.browse') return tree[path]!;
    expect(method, 'host.openFolder');
    opened.add(path!);
    return {'path': path};
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    Host.fromHello({'host': {'os': 'darwin', 'name': 'Studio', 'home': '/Users/me'}, 'capabilities': ['home-chat']});
  });

  final mac = {
    null: {'path': '/Users/me', 'entries': [dir('/Users/me/Code'), {'name': 'a.txt', 'path': '/Users/me/a.txt', 'dir': false}]},
    '/Users/me/Code': {'path': '/Users/me/Code', 'parent': '/Users/me', 'entries': [dir('/Users/me/Code/shop', 'flutter')]},
    '/Users/me': {'path': '/Users/me', 'entries': [dir('/Users/me/Code')]},
  };

  Future<(_Client, List<String?>)> show(WidgetTester t, FolderUse use, Map<String?, Map<String, dynamic>> tree) async {
    final client = _Client(tree);
    final got = <String?>[];
    await t.pumpWidget(ProviderScope(
      overrides: [clientProvider.overrideWithValue(client)],
      child: MaterialApp(
        theme: riftTheme(),
        home: Scaffold(body: Consumer(builder: (context, ref, _) => TextButton(onPressed: () async => got.add(await pickFolder(context, ref, use: use)), child: const Text('go')))),
      ),
    ));
    await t.tap(find.text('go'));
    await t.pumpAndSettle();
    return (client, got);
  }

  testWidgets('a project: browse from home, no files, and any folder opens', (t) async {
    final (client, got) = await show(t, FolderUse.project, mac);
    expect(find.text('Home'), findsOneWidget);
    expect(find.textContaining('llowed'), findsNothing);
    expect(find.text('a.txt'), findsNothing);
    expect(find.text('Open'), findsNothing, reason: 'home itself is no project');
    await t.tap(find.text('Code'));
    await t.pumpAndSettle();
    expect(find.text('~/Code'), findsOneWidget);
    await t.tap(find.widgetWithText(FilledButton, 'Open'));
    await t.pumpAndSettle();
    expect([...got, ...client.opened], ['/Users/me/Code', '/Users/me/Code']);
  });

  testWidgets('cloning and scripts can use the home folder itself', (t) async {
    for (final (use, button) in [(FolderUse.clone, 'Clone here'), (FolderUse.script, 'Use folder')]) {
      final (client, got) = await show(t, use, mac);
      await t.tap(find.text('Code'));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('Up'));
      await t.pumpAndSettle();
      await t.tap(find.text(button));
      await t.pumpAndSettle();
      expect(got, ['/Users/me'], reason: use.name);
      expect(client.opened, isEmpty, reason: use.name);
    }
  });

  testWidgets('Windows starts at the drives, and a whole drive is no project', (t) async {
    await show(t, FolderUse.project, {
      null: {'path': '', 'entries': [{'name': 'D:', 'path': r'D:\', 'dir': true}]},
      r'D:\': {'path': r'D:\', 'parent': '', 'entries': [{'name': 'shop', 'path': r'D:\shop', 'dir': true, 'kind': 'git'}]},
    });
    expect(find.text('This PC'), findsOneWidget);
    await t.tap(find.text('D:'));
    await t.pumpAndSettle();
    expect(find.widgetWithText(FilledButton, 'Open'), findsNothing);
    expect(find.widgetWithText(TextButton, 'Open'), findsOneWidget);
  });

  test('refusals say what is wrong', () {
    expect(friendlyError(RpcException('FORBIDDEN', 'Outside allowed folders: /x')), contains('Open folder'));
    expect(friendlyError(RpcException('FORBIDDEN', 'No permission to open this folder')), 'No permission to open this folder');
  });
}
