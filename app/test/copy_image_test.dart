import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rift/core/rpc_client.dart';
import 'package:rift/features/chat/attachment_view.dart';
import 'package:rift/features/chat/chat_controller.dart';
import 'package:rift/features/chat/image_copy.dart';
import 'package:rift/features/chat/rich_markdown.dart';
import 'package:rift/features/files/file_viewer.dart';

const _png = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==';
const _webp = 'UklGRhoAAABXRUJQVlA4TA0AAAAvAAAAEAcQERGIiP4HAA==';

class _Client extends RiftClient {
  _Client() : super(host: 'mac', token: 't');

  @override
  Future<dynamic> call(String method, [Map<String, dynamic> params = const {}, Duration timeout = const Duration(seconds: 60)]) async =>
      {'name': 'shot.png', 'mediaType': 'image/png', 'size': 70, 'data': _png};
}

void main() {
  final copied = <Map>[];
  var fails = false;

  setUp(() {
    copied.clear();
    fails = false;
    TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('rift/clipboard'), (c) async {
      if (c.method != 'writeImage') return null;
      if (fails) throw PlatformException(code: 'image');
      copied.add(c.arguments as Map);
      return null;
    });
  });

  ChatController chat() => ChatController(_Client(), 's', project: '/x/shop');

  Future<void> pump(WidgetTester tester, Widget body) async {
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: body)));
    await tester.pump();
    await tester.pump();
  }

  Future<void> decode(WidgetTester tester) async {
    final image = find.byType(Image).last;
    await tester.runAsync(() => precacheImage(tester.widget<Image>(image).image, tester.element(image)));
    await tester.pump();
  }

  void expectPng() {
    expect(copied, hasLength(1));
    expect(copied.single['type'], 'image/png');
    expect(copied.single['bytes'], base64Decode(_png));
  }

  testWidgets('long press on a thumbnail copies the original image', (tester) async {
    await pump(tester, ToolImages(chat: chat(), images: attachmentRefs([{'ref': 'a', 'kind': 'image', 'name': 'Image 1'}])));
    await tester.longPress(find.byType(Image));
    await tester.pumpAndSettle();
    expect(copied, isEmpty);
    await tester.tap(find.text('Copy image'));
    await tester.pumpAndSettle();
    expectPng();
    expect(find.text('Image copied'), findsOneWidget);
    expect(find.byType(ImageViewerScreen), findsNothing);
  });

  testWidgets('long press on an image in a reply wins over text selection', (tester) async {
    await pump(tester, RichMarkdown(text: 'Look:\n\n![Home](/tmp/shot.png)', chat: chat()));
    await decode(tester);
    await tester.longPress(find.byType(Image));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Copy image'));
    await tester.pumpAndSettle();
    expectPng();
  });

  testWidgets('the full-screen viewer copies the image on screen', (tester) async {
    await pump(tester, ImageViewerScreen(chat: chat(), images: attachmentRefs([{'ref': 'a', 'kind': 'image', 'name': 'Image 1'}])));
    await tester.tap(find.byTooltip('Copy image'));
    await tester.pump();
    expectPng();
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('an image file has a copy button, and says when it fails', (tester) async {
    fails = true;
    await pump(tester, FileViewer(source: FileSource.project(_Client(), '/x/shop', 'shot.png')));
    await decode(tester);
    await tester.tap(find.text('Copy image'));
    await tester.pump();
    await tester.pump();
    expect(find.text(copyImageError), findsOneWidget);
    expect(find.text('Copied'), findsNothing);

    fails = false;
    await tester.tap(find.text('Copy image'));
    await tester.pump();
    await tester.pump();
    expect(find.text('Copied'), findsOneWidget);
    expectPng();
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('Copy image'), findsOneWidget);
  });

  testWidgets('WebP is copied as PNG', (tester) async {
    await tester.runAsync(() => copyImage(base64Decode(_webp)));
    expect(copied.single['type'], 'image/png');
    expect((copied.single['bytes'] as Uint8List).sublist(1, 4), ascii.encode('PNG'));
  });

  testWidgets('an image known only by its provider is copied as PNG', (tester) async {
    final bytes = await tester.runAsync(() => pngOf(MemoryImage(base64Decode(_png))));
    expect(bytes!.sublist(1, 4), ascii.encode('PNG'));
  });
}
