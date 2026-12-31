import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rift/core/rpc_client.dart';
import 'package:rift/core/theme.dart';
import 'package:rift/features/changes/branches_sheet.dart';

class _Client extends RiftClient {
  _Client({this.dirty = false}) : super(host: 'mac', token: 't') {
    state = ConnState.connected;
  }
  bool dirty;
  final calls = <(String, Map<String, dynamic>)>[];
  @override
  Future<dynamic> call(String method, [Map<String, dynamic> params = const {}, Duration timeout = const Duration(seconds: 60)]) async {
    calls.add((method, params));
    switch (method) {
      case 'git.branches':
        Map<String, dynamic> b(String name, String kind, [bool current = false]) => {'name': name, 'kind': kind, 'current': current, 'ts': 1000, 'subject': 'work'};
        return {'current': 'main', 'branches': [b('main', 'branch', true), b('side', 'branch'), b('origin/away', 'remote')]};
      case 'git.checkout':
        if (dirty) throw RpcException('DIRTY', 'would be overwritten by checkout');
        return {'branch': '${params['ref']}'.replaceFirst('origin/', '')};
      case 'git.stash':
        dirty = false;
    }
    return {'ok': true};
  }
}

void main() {
  Future<List<String?>> open(WidgetTester t, _Client c) async {
    final got = <String?>[];
    await t.pumpWidget(MaterialApp(
      theme: riftTheme(),
      home: Scaffold(body: Builder(builder: (context) => TextButton(onPressed: () async => got.add(await showBranches(context, c, '/p')), child: const Text('go')))),
    ));
    await t.tap(find.text('go'));
    await t.pumpAndSettle();
    return got;
  }

  testWidgets('switches to a local or a remote branch', (t) async {
    final c = _Client();
    final got = await open(t, c);
    await t.tap(find.text('side'));
    await t.pumpAndSettle();
    expect(c.calls.last.$2, {'project': '/p', 'ref': 'side', 'kind': 'branch'});
    await t.tap(find.text('go'));
    await t.pumpAndSettle();
    await t.tap(find.text('origin/away'));
    await t.pumpAndSettle();
    expect(c.calls.last.$2['kind'], 'remote');
    expect(got, ['side', 'away']);
  });

  testWidgets('creates a branch from the current one and switches to it', (t) async {
    final c = _Client();
    final got = await open(t, c);
    await t.tap(find.text('New branch…'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 'my feature');
    await t.pump();
    await t.tap(find.text('Create and switch'));
    await t.pumpAndSettle();
    expect(c.calls.last.$1, 'git.branchCreate');
    expect(c.calls.last.$2, {'project': '/p', 'name': 'my-feature', 'at': 'HEAD', 'checkout': true});
    expect(got, ['my-feature']);
  });

  testWidgets('stashes changes in the way only when asked to', (t) async {
    final c = _Client(dirty: true);
    final got = await open(t, c);
    await t.tap(find.text('side'));
    await t.pumpAndSettle();
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();
    expect(c.calls.where((x) => x.$1 == 'git.stash'), isEmpty);
    await t.tap(find.text('go'));
    await t.pumpAndSettle();
    await t.tap(find.text('side'));
    await t.pumpAndSettle();
    await t.tap(find.text('Stash and switch'));
    await t.pumpAndSettle();
    expect(c.calls.map((x) => x.$1).toList().sublist(c.calls.length - 3), ['git.checkout', 'git.stash', 'git.checkout']);
    expect(got, [null, 'side']);
  });
}
