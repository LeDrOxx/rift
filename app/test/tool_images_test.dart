import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rift/core/rpc_client.dart';
import 'package:rift/features/chat/attachment_view.dart';
import 'package:rift/features/chat/chat_controller.dart';

const _png = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==';

class _Client extends RiftClient {
  _Client() : super(host: 'mac', token: 't');
  final calls = <(String, Object?)>[];

  @override
  Future<dynamic> call(String method, [Map<String, dynamic> params = const {}, Duration timeout = const Duration(seconds: 60)]) async {
    calls.add((method, params['ref']));
    return {'name': 'Image 1', 'mediaType': 'image/png', 'size': 70, 'data': _png};
  }
}

void main() {
  testWidgets('images a tool returned show as small thumbnails and open full screen on tap', (tester) async {
    final client = _Client();
    final chat = ChatController(client, 's', project: '/x/shop');
    final refs = attachmentRefs([
      {'ref': 'a', 'kind': 'image', 'name': 'Image 1'},
      {'ref': 'b', 'kind': 'image', 'name': 'Image 2'},
    ]);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: ToolImages(chat: chat, images: refs))));
    await tester.pump();
    await tester.pump();
    expect(client.calls, [('session.attachment', 'a'), ('session.attachment', 'b')]);
    expect(find.byType(Image), findsNWidgets(2));
    expect(tester.getSize(find.byType(Image).first), const Size(60, 60));

    await tester.tap(find.byType(Image).last);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('2 of 2'), findsOneWidget);
    expect(find.byType(InteractiveViewer), findsOneWidget);
  });
}
