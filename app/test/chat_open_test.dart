import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:rift/core/models.dart';
import 'package:rift/core/rpc_client.dart';
import 'package:rift/features/chat/chat_controller.dart';

class _Client extends RiftClient {
  _Client(this.replies) : super(host: 'mac', token: 't');
  final Map<String, FutureOr<dynamic> Function(Map<String, dynamic> params)> replies;
  final calls = <String>[];
  final _live = StreamController<RiftEvent>.broadcast();

  @override
  Stream<RiftEvent> get events => _live.stream;

  void emit(String type, Map<String, dynamic> data, {int seq = 0, String session = 's'}) =>
      _live.add(RiftEvent(seq: seq, ts: DateTime.now().millisecondsSinceEpoch, type: type, sessionId: session, data: data));

  @override
  Future<dynamic> call(String method, [Map<String, dynamic> params = const {}, Duration timeout = const Duration(seconds: 60)]) async {
    calls.add(method);
    final r = replies[method];
    if (r == null) throw RpcException('NO_METHOD', method);
    return r(params);
  }
}

Map<String, dynamic> _msg(String kind, String text) => {'kind': kind, 'text': text};
List<String> _texts(ChatController c) => [for (final i in c.items) i.text];

void main() {
  test('the newest messages show from the opening reply; older ones go in front', () async {
    final older = Completer<List>();
    Object? before;
    final client = _Client({
      'session.open': (_) => {
            'id': 's',
            'project': '/real/shop',
            'state': 'idle',
            'transcript': {'items': [_msg('user', 'three'), _msg('assistant', 'four')], 'start': 2},
          },
      'session.transcript': (p) {
        before = p['before'];
        return older.future;
      },
    });
    final chat = await ChatController.open(client, 'session.open', {'id': 's'}, project: '/shop');
    expect(_texts(chat), ['three', 'four']);
    expect(chat.project, '/real/shop');
    expect(client.calls.where((c) => c == 'session.open').length, 1);

    // A live message while the older part loads stays last.
    client.emit('user.message', {'text': 'five'}, seq: 9);
    await pumpEventQueue();
    older.complete([_msg('user', 'one'), _msg('assistant', 'two')]);
    await pumpEventQueue();
    expect(before, 2);
    expect(_texts(chat), ['one', 'two', 'three', 'four', 'five']);
    expect(chat.hasMore, false);
    expect(chat.loading, false);
    chat.dispose();
  });

  test('what happens while the chat opens is neither lost nor doubled', () async {
    final reply = Completer<Map>();
    final client = _Client({'session.open': (_) => reply.future});
    final opening = ChatController.open(client, 'session.open', {'id': 's'}, project: '/shop');
    client
      ..emit('session.state', {'state': 'running'})
      ..emit('assistant.delta', {'text': 'do'})
      ..emit('assistant.message', {'text': 'done'}, seq: 5)
      ..emit('assistant.message', {'text': 'next'}, seq: 6)
      ..emit('assistant.message', {'text': 'elsewhere'}, seq: 7, session: 'other');
    await pumpEventQueue();
    reply.complete({
      'id': 's',
      'state': 'idle',
      'transcript': {'items': [_msg('user', 'go'), _msg('assistant', 'done')], 'start': 0},
    });
    final chat = await opening;
    expect(_texts(chat), ['go', 'done', 'next']);
    expect(chat.busy, false); // the reply is newer than the early events
    chat.dispose();
  });

  test('the older part is fetched again when it failed', () async {
    var tries = 0;
    final client = _Client({
      'session.open': (_) => {'id': 's', 'transcript': {'items': [_msg('user', 'two')], 'start': 1}},
      'session.transcript': (_) => ++tries == 1 ? throw RpcException('DISCONNECTED', 'Connection lost') : [_msg('user', 'one')],
    });
    final chat = await ChatController.open(client, 'session.open', {'id': 's'}, project: '/shop');
    await pumpEventQueue();
    expect(_texts(chat), ['two']);
    await chat.loadMore();
    expect(_texts(chat), ['one', 'two']);
    chat.dispose();
  });

  test('an agent without the opening page still loads the whole chat', () async {
    final client = _Client({
      'session.resumeLast': (_) => {'id': 's', 'state': 'idle'},
      'session.transcript': (p) => p.containsKey('before') ? fail('not paged') : [_msg('user', 'one'), _msg('assistant', 'two')],
    });
    final chat = await ChatController.open(client, 'session.resumeLast', {'project': '/shop'}, project: '/shop');
    await chat.ready;
    expect(_texts(chat), ['one', 'two']);
    chat.dispose();
  });
}
