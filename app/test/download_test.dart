import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rift/core/rpc_client.dart';
import 'package:rift/core/theme.dart';
import 'package:rift/features/files/download.dart';
import 'package:rift/features/files/file_viewer.dart';

class _Client extends RiftClient {
  _Client(this.bytes) : super(host: 'mac', token: 't') {
    state = ConnState.connected;
  }
  Uint8List bytes;
  int modified = 1;

  /// Called before each piece is sent.
  void Function(int offset)? on;
  final asked = <int>[];

  @override
  Future<dynamic> call(String method, [Map<String, dynamic> params = const {}, Duration timeout = const Duration(seconds: 60)]) async {
    expect(method, 'host.chunk');
    final at = params['offset'] as int;
    asked.add(at);
    if (!connected) throw RpcException('OFFLINE', 'offline');
    on?.call(at);
    return {'size': bytes.length, 'modified': modified, 'mediaType': '', 'data': base64Encode(bytes.sublist(at, min(bytes.length, at + (params['length'] as int))))};
  }

  void connect(bool on) {
    state = on ? ConnState.connected : ConnState.offline;
    notifyListeners();
  }
}

void main() {
  final bytes = Uint8List.fromList(List.generate(5 * 1024 * 1024 + 77, (i) => (i * 31) >> 3 & 255));
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('rift-download-test'));
  tearDown(() => dir.deleteSync(recursive: true));
  FileDownload download(_Client c, [String name = 'app.apk']) => FileDownload(FileSource.host(c, '/Users/me/$name'), folder: () async => Directory('${dir.path}/d'));

  test('a big file arrives whole, and replaces the previous one', () async {
    Directory('${dir.path}/d').createSync();
    File('${dir.path}/d/old').writeAsStringSync('x');
    final d = download(_Client(bytes));
    await d.start();
    expect((d.state, d.received), (DownloadState.done, bytes.length));
    expect(d.file!.path, endsWith('/app.apk'));
    expect(d.file!.readAsBytesSync(), bytes);
    expect(File('${dir.path}/d/old').existsSync(), false);
    final empty = download(_Client(Uint8List(0)));
    await empty.start();
    expect((empty.state, empty.file!.lengthSync()), (DownloadState.done, 0));
  });

  test('carries on where it was after losing the connection', () async {
    final c = _Client(bytes);
    var dropped = false;
    c.on = (at) {
      if (at < 2 * 1024 * 1024 || dropped) return;
      dropped = true;
      c.connect(false);
      throw RpcException('DISCONNECTED', 'lost');
    };
    final d = download(c);
    final states = <DownloadState>{};
    d.addListener(() {
      states.add(d.state);
      if (d.state == DownloadState.reconnecting) Future<void>.delayed(const Duration(milliseconds: 700), () => c.connect(true));
    });
    await d.start();
    expect(d.file!.readAsBytesSync(), bytes);
    expect(states, contains(DownloadState.reconnecting));
    expect(c.asked.where((a) => a == 0), hasLength(1), reason: 'not from the start');
  });

  test('stops when the file changes, and says why', () async {
    final c = _Client(bytes);
    c.on = (at) => c.modified = at > 1024 * 1024 ? 2 : 1;
    final d = download(c);
    await d.start();
    expect((d.state, d.file), (DownloadState.failed, null));
    expect(d.error, contains('changed'));
  });

  test('cancelling stops asking and leaves nothing behind', () async {
    final c = _Client(bytes);
    final d = download(c);
    c.on = (at) {
      if (at == 1024 * 1024) d.dispose();
    };
    await d.start();
    expect(c.asked.length, lessThan(10));
    expect(Directory('${dir.path}/d').listSync(), isEmpty);
  });

  testWidgets('the sheet: progress, then saving closes it', (t) async {
    final saves = <Object?>[];
    var answer = false;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('rift/files'), (c) async {
      saves.add(c.arguments);
      return answer;
    });
    final c = _Client(bytes)..connect(false);
    final d = download(c, 'report.pdf');
    await t.pumpWidget(MaterialApp(theme: riftTheme(), home: Scaffold(body: DownloadSheet(d))));
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.text('Cancel'), findsOneWidget);
    await t.runAsync(() async {
      c.connect(true);
      while (d.state != DownloadState.done) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await t.pump(const Duration(milliseconds: 600));
      }
    });
    await t.pump();
    expect(find.text('5.0 MB, ready on this phone'), findsOneWidget);
    expect(find.text('Close'), findsOneWidget);
    expect(find.text('Open'), findsOneWidget);
    await t.tap(find.text('Save to phone'));
    await t.pump();
    expect(saves, [d.file!.path]);
    expect(find.text('Save to phone'), findsOneWidget, reason: 'backed out of the picker');
    answer = true;
    await t.tap(find.text('Save to phone'));
    await t.pumpAndSettle();
    expect(find.byType(DownloadSheet), findsNothing);
  });
}
