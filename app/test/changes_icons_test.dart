import 'dart:convert';

import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rift/core/file_icons.dart';
import 'package:rift/core/models.dart';
import 'package:rift/core/rpc_client.dart';
import 'package:rift/core/theme.dart';
import 'package:rift/features/changes/changes_tab.dart';

/// The computer's theme has an icon for Dart files only.
class _Client extends RiftClient {
  _Client() : super(host: 'mac', token: 't') {
    state = ConnState.connected;
  }
  @override
  Future<dynamic> call(String method, [Map<String, dynamic> params = const {}, Duration timeout = const Duration(seconds: 60)]) async => {
        'icons': {
          for (final n in params['names'] as List)
            if ('$n'.endsWith('.dart')) n: {'kind': 'img', 'src': 'data:image/svg+xml;base64,${base64Encode(utf8.encode('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24"><path d="M2 2h20v20h-20z"/></svg>'))}'},
        },
      };
}

void main() {
  testWidgets("changed files show the computer's icon, or a type badge, and keep their status", (t) async {
    FileIcons.instance.attach(_Client());
    addTearDown(() => FileIcons.instance.attach(null));
    Widget row(String path, String status) => FileChangeRow(file: ChangedFile(path: path, status: status, added: 3, removed: 1), onTap: () {}, onDiscard: () {});
    await t.pumpWidget(MaterialApp(theme: riftTheme(), home: Scaffold(body: Column(children: [row('lib/main.dart', 'M'), row('agent/server.ts', '?'), row('old.txt', 'D')]))));
    await t.pump(const Duration(milliseconds: 50));
    await t.pump();

    final dart = find.widgetWithText(FileChangeRow, 'main.dart');
    expect(find.descendant(of: dart, matching: find.byWidgetPredicate((w) => w is SvgPicture && w.width == 20)), findsOneWidget);
    expect(find.descendant(of: dart, matching: find.text('M')), findsOneWidget);
    final ts = find.widgetWithText(FileChangeRow, 'server.ts');
    expect(find.descendant(of: ts, matching: find.text('TS')), findsOneWidget);
    expect(find.descendant(of: ts, matching: find.text('U')), findsOneWidget);
    expect(t.widget<Text>(find.text('old.txt')).style!.decoration, TextDecoration.lineThrough);
    expect(t.takeException(), isNull);
  });
}
