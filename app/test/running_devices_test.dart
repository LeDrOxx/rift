import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rift/core/models.dart';
import 'package:rift/core/providers.dart';
import 'package:rift/core/rpc_client.dart';
import 'package:rift/core/theme.dart';
import 'package:rift/features/home/running_devices.dart';

Map<String, dynamic> dev(String id, String platform, String name, [String state = 'booted']) => {'id': id, 'platform': platform, 'name': name, 'state': state};

class _Client extends RiftClient {
  _Client(this.devices) : super(host: 'mac', token: 't') {
    state = ConnState.connected;
  }
  List<Map<String, dynamic>> devices;
  final closed = <String>[];
  bool fail = false;
  final _ev = StreamController<RiftEvent>.broadcast();
  @override
  Stream<RiftEvent> get events => _ev.stream;
  void push(List<Map<String, dynamic>> list) => _ev.add(RiftEvent(seq: 0, ts: 0, type: 'devices.changed', data: list));
  @override
  Future<dynamic> call(String method, [Map<String, dynamic> params = const {}, Duration timeout = const Duration(seconds: 60)]) async {
    if (method == 'devices.list') return devices;
    expect(method, 'devices.shutdown');
    if (fail) throw RpcException('NOT_FOUND', 'No device');
    closed.add(params['id'] as String);
    return {'ok': true};
  }
}

void main() {
  final iphone = dev('A', 'ios', 'iPhone 17');
  final pixel = dev('emulator-5554', 'android', 'Pixel 9');

  Future<void> show(WidgetTester t, _Client c) async {
    await t.pumpWidget(ProviderScope(
      overrides: [clientProvider.overrideWithValue(c)],
      child: MaterialApp(theme: riftTheme(), home: const Scaffold(body: RunningDevicesRow())),
    ));
    await t.pumpAndSettle();
  }

  testWidgets('shows only while something runs', (t) async {
    final c = _Client([dev('A', 'ios', 'iPhone 17', 'shutdown')]);
    await show(t, c);
    expect(find.byType(InkWell), findsNothing);
    c.push([iphone]);
    await t.pumpAndSettle();
    expect(find.text('iPhone 17'), findsOneWidget);
    expect(find.text('Device running'), findsOneWidget);
    c.push([]);
    await t.pumpAndSettle();
    expect(find.byType(InkWell), findsNothing);
  });

  testWidgets('closes one, then all; the sheet leaves with the last', (t) async {
    final c = _Client([iphone, pixel]);
    await show(t, c);
    await t.tap(find.text('2 devices running'));
    await t.pumpAndSettle();
    await t.tap(find.text('Close').first);
    await t.pump();
    expect(c.closed, ['A']);
    expect(find.text('Closing…'), findsOneWidget);
    await t.tap(find.text('Close all'));
    await t.pump();
    expect(c.closed, ['A', 'emulator-5554']);
    c.push([]);
    await t.pumpAndSettle();
    expect(find.text('Running devices'), findsNothing);
    expect(find.byType(RunningDevicesRow), findsOneWidget);
    await t.pump(const Duration(seconds: 16));
    expect(t.takeException(), isNull);
  });

  testWidgets('says so when closing fails, and can retry', (t) async {
    final c = _Client([iphone])..fail = true;
    await show(t, c);
    await t.tap(find.text('iPhone 17'));
    await t.pumpAndSettle();
    await t.tap(find.text('Close'));
    await t.pumpAndSettle();
    expect(find.text("Couldn't close iPhone 17. No device"), findsOneWidget);
    expect(find.text('Close'), findsOneWidget);
  });
}
