import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rift/core/rpc_client.dart';
import 'package:rift/features/chat/chat_controller.dart';
import 'package:rift/features/chat/rich_markdown.dart';

const _png = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==';

class _Client extends RiftClient {
  _Client({this.missing = false}) : super(host: 'mac', token: 't');
  final bool missing;
  final calls = <(String, Object?)>[];

  @override
  Future<dynamic> call(String method, [Map<String, dynamic> params = const {}, Duration timeout = const Duration(seconds: 60)]) async {
    calls.add((method, params['path']));
    if (missing) throw RpcException('NOT_FOUND', 'That item no longer exists');
    return {'name': 'shot.png', 'mediaType': 'image/png', 'size': 70, 'data': _png};
  }
}

void main() {
  Future<void> show(WidgetTester tester, _Client client, String text) async {
    final chat = ChatController(client, 's', project: '/x/shop');
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: RichMarkdown(text: text, chat: chat))));
    await tester.pump();
    await tester.pump();
  }

  testWidgets('a temporary image shows in the reply and opens on tap', (tester) async {
    final client = _Client();
    await show(tester, client, '![Home screen](/tmp/my%20shot.png)');
    expect(client.calls, [('host.raw', '/tmp/my shot.png')]);
    expect(find.byType(Image), findsOneWidget);

    // Decoding is real async work; until then the image has no size to tap.
    await tester.runAsync(() => precacheImage(tester.widget<Image>(find.byType(Image)).image, tester.element(find.byType(Image))));
    await tester.pump();
    await tester.tap(find.byType(Image));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('my shot.png'), findsOneWidget);
    // Straight to the file: no project diff for something outside the project.
    expect(client.calls.map((c) => c.$1).toSet(), {'host.raw'});
    expect(find.byType(InteractiveViewer), findsOneWidget);
  });

  testWidgets('a project image is read from the project', (tester) async {
    final client = _Client();
    await show(tester, client, '![Logo](assets/logo.png)');
    expect(client.calls, [('fs.raw', 'assets/logo.png')]);
  });

  testWidgets('a deleted image becomes a link', (tester) async {
    await show(tester, _Client(missing: true), '![Home screen](/tmp/shot.png)');
    expect(find.text('Home screen'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
