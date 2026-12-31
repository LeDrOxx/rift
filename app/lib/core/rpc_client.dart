import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'models.dart';
import 'storage.dart';
import 'errors.dart';
import 'host.dart';

const protocolVersion = 1;

/// wss via `tailscale serve` normally; plain ws only for a local agent (simulator testing).
Uri wsUri(String host) => Uri.parse('${_isLocal(host) ? 'ws' : 'wss'}://$host/ws');

bool _isLocal(String host) => host.startsWith('127.0.0.1') || host.startsWith('localhost');

/// Opens the WebSocket. With [ip] set, TCP goes straight to the Mac's Tailscale IP while TLS still
/// uses (and verifies) the real hostname. Needed because Dart's resolver on iOS doesn't see
/// Tailscale's VPN-scoped MagicDNS (Safari does).
WebSocketChannel openChannel(String host, String? ip) {
  final uri = wsUri(host);
  if (ip == null || ip.isEmpty || _isLocal(host)) return WebSocketChannel.connect(uri);
  final client = HttpClient()
    ..findProxy = ((_) => 'DIRECT')
    ..connectionFactory = (Uri u, String? proxyHost, int? proxyPort) async {
      final secure = u.scheme == 'https' || u.scheme == 'wss';
      final port = (u.hasPort && u.port != 0) ? u.port : (secure ? 443 : 80);
      final task = await Socket.startConnect(ip, port);
      final socket = secure ? task.socket.then((s) => SecureSocket.secure(s, host: u.host)) : task.socket;
      return ConnectionTask.fromSocket(socket, task.cancel);
    };
  return IOWebSocketChannel.connect(uri, customClient: client);
}

class RpcException implements Exception {
  RpcException(this.code, this.message, [this.data]);
  final String code;
  final String message;
  final dynamic data;
  @override
  String toString() => message;
}

enum ConnState { idle, connecting, connected, offline, unpaired }

/// WebSocket JSON-RPC client with auto-reconnect (exponential backoff) and durable-event replay
/// via `lastSeq`, so the chat survives network switches and app suspension.
class RiftClient extends ChangeNotifier {
  RiftClient({required this.host, required this.token, this.ip});

  final String host;
  final String token;
  String? ip;

  WebSocketChannel? _ch;
  StreamSubscription? _sub;
  int _nextId = 0;
  final _calls = <int, Completer<dynamic>>{};
  final _events = StreamController<RiftEvent>.broadcast();
  final _signals = StreamController<Map<String, dynamic>>.broadcast();
  final _notes = StreamController<({String method, Map<String, dynamic> params})>.broadcast();
  int _lastSeq = 0;

  /// Chats open in the app: only what they missed is replayed after a reconnect. Any other chat is
  /// read from its transcript when it opens, so its events would only delay the connection.
  final _watched = <String>[];
  int _attempt = 0;
  Timer? _retry;
  bool _disposed = false;
  bool _foreground = true;

  ConnState state = ConnState.idle;
  String? lastError;
  Map<String, dynamic> hello = const {};

  Stream<RiftEvent> get events => _events.stream;
  Stream<Map<String, dynamic>> get webrtcSignals => _signals.stream;
  /// Other per-connection notifications (`term.data`, `term.exit`).
  Stream<({String method, Map<String, dynamic> params})> get notifications => _notes.stream;
  bool get connected => state == ConnState.connected;

  Future<void> start() async {
    await _connect();
  }

  void watchSession(String id) => _watched.add(id);
  void unwatchSession(String id) => _watched.remove(id);

  /// Opens the socket, or closes it if that takes too long: left alone it could still connect later
  /// and stay open unused, which the computer would see as one more phone.
  static Future<WebSocketChannel> _open(String host, String? ip) async {
    final ch = openChannel(host, ip);
    try {
      await ch.ready.timeout(const Duration(seconds: 12));
      return ch;
    } catch (_) {
      unawaited(ch.ready.then((_) => ch.sink.close(), onError: (_) => null));
      rethrow;
    }
  }

  Future<void> _connect() async {
    if (_disposed || state == ConnState.connecting || state == ConnState.connected || state == ConnState.unpaired) return;
    _set(ConnState.connecting);
    try {
      final ch = await _open(host, ip);
      _ch = ch;
      _sub = ch.stream.listen(_onMessage, onDone: _onClosed, onError: (_) => _onClosed());
      final replay = _watched.isNotEmpty;
      final r = await call('hello', {
        'protocolVersion': protocolVersion,
        'token': token,
        if (replay) ...{'lastSeq': _lastSeq, 'replaySessions': _watched.toSet().toList()},
      }, const Duration(seconds: 15));
      hello = Map<String, dynamic>.from(r as Map);
      final seq = (hello['lastSeq'] as num?)?.toInt() ?? 0;
      if (!replay) _lastSeq = max(_lastSeq, seq);
      Host.fromHello(hello);
      final newIp = hello['tailscaleIp'] as String?;
      if (newIp != null && newIp != ip) {
        ip = newIp;
        unawaited(PairingStore.saveIp(newIp));
      }
      _attempt = 0;
      lastError = null;
      _set(ConnState.connected);
      // This reply comes after the replayed events, so everything up to `seq` is handled by then.
      unawaited(call('app.visibility', {'foreground': _foreground}).then((_) {
        if (identical(_ch, ch)) _lastSeq = max(_lastSeq, seq);
      }, onError: (_) {}));
    } on RpcException catch (e) {
      lastError = friendlyError(e);
      if (e.code == 'BAD_TOKEN') {
        _set(ConnState.unpaired);
        await _close();
        return;
      }
      await _close();
      _scheduleRetry();
    } catch (e) {
      lastError = _friendly(e);
      await _close();
      _scheduleRetry();
    }
  }

  String _friendly(Object e) {
    final s = e.toString();
    if (s.contains('Failed host lookup')) {
      return "Can't find your ${Host.word} on the network. Turn on Tailscale on this phone (with \"Use Tailscale DNS\") and make sure the Rift desktop app is running and set up on your ${Host.word}.";
    }
    if (s.contains('SocketException') || s.contains('TimeoutException') || s.contains('WebSocket')) {
      return "Can't reach your ${Host.word}. Make sure it's awake, the Rift desktop app is running and its setup is complete, and Tailscale is on on both devices.";
    }
    return s;
  }

  void _onMessage(dynamic raw) {
    final Map<String, dynamic> m;
    try {
      m = jsonDecode(raw as String) as Map<String, dynamic>;
    } catch (_) {
      return;
    }
    final id = m['id'];
    if (id is int && _calls.containsKey(id)) {
      final c = _calls.remove(id)!;
      final err = m['error'];
      if (err != null) {
        c.completeError(RpcException('${err['code']}', '${err['message']}', err['data']));
      } else {
        c.complete(m['result']);
      }
      return;
    }
    switch (m['method']) {
      case 'event':
        final ev = RiftEvent.fromJson(Map<String, dynamic>.from(m['params'] as Map));
        if (ev.seq > _lastSeq) _lastSeq = ev.seq;
        _events.add(ev);
      case 'webrtc.signal':
        _signals.add(Map<String, dynamic>.from(m['params'] as Map));
      case final String method when m['params'] is Map:
        _notes.add((method: method, params: Map<String, dynamic>.from(m['params'] as Map)));
    }
  }

  void _onClosed() {
    for (final c in _calls.values) {
      if (!c.isCompleted) c.completeError(RpcException('DISCONNECTED', 'Connection lost'));
    }
    _calls.clear();
    _sub?.cancel();
    _sub = null;
    _ch = null;
    if (state == ConnState.unpaired || _disposed) return;
    _set(ConnState.offline);
    _scheduleRetry();
  }

  void _scheduleRetry() {
    if (_disposed || state == ConnState.unpaired) return;
    _set(ConnState.offline);
    _retry?.cancel();
    final secs = min(30, pow(2, _attempt).toInt());
    _attempt++;
    _retry = Timer(Duration(seconds: secs), _connect);
  }

  /// Reconnect immediately (e.g. app came to the foreground or network changed).
  void reconnectNow() {
    if (state == ConnState.connected || state == ConnState.connecting || state == ConnState.unpaired) return;
    _retry?.cancel();
    _attempt = 0;
    _connect();
  }

  void setForeground(bool fg) {
    _foreground = fg;
    if (fg && connected) {
      // After iOS suspends the app the socket can look open while it's dead: a quick round trip
      // proves it, and a timeout drops it so we reconnect and replay what was missed.
      final ch = _ch;
      unawaited(call('app.visibility', {'foreground': true}, const Duration(seconds: 3)).then((_) => null, onError: (Object _) {
        if (identical(_ch, ch) && state == ConnState.connected) {
          unawaited(ch?.sink.close());
          _onClosed();
          reconnectNow();
        }
      }));
      return;
    }
    if (connected) unawaited(call('app.visibility', {'foreground': fg}).catchError((_) => null));
    if (fg) reconnectNow();
  }

  Future<dynamic> call(String method, [Map<String, dynamic> params = const {}, Duration timeout = const Duration(seconds: 60)]) {
    final ch = _ch;
    if (ch == null) return Future.error(RpcException('OFFLINE', lastError ?? 'Not connected to your ${Host.word}'));
    final id = ++_nextId;
    final c = Completer<dynamic>();
    _calls[id] = c;
    ch.sink.add(jsonEncode({'jsonrpc': '2.0', 'id': id, 'method': method, 'params': params}));
    return c.future.timeout(timeout, onTimeout: () {
      _calls.remove(id);
      throw RpcException('TIMEOUT', '$method timed out');
    });
  }

  void _set(ConnState s) {
    if (state == s) return;
    state = s;
    if (!_disposed) notifyListeners();
  }

  Future<void> _close() async {
    await _sub?.cancel();
    _sub = null;
    await _ch?.sink.close();
    _ch = null;
  }

  @override
  void dispose() {
    _disposed = true;
    _retry?.cancel();
    _close();
    _events.close();
    _signals.close();
    _notes.close();
    super.dispose();
  }

  /// One-off pairing: hello (no token) → pair.claim → token.
  static Future<String> pair({required String host, required String code, required String deviceName, String? ip}) async {
    final ch = await _open(host, ip);
    final pending = <int, Completer<dynamic>>{};
    final sub = ch.stream.listen((raw) {
      final m = jsonDecode(raw as String) as Map<String, dynamic>;
      final c = pending.remove(m['id']);
      if (c == null) return;
      final err = m['error'];
      err != null ? c.completeError(RpcException('${err['code']}', '${err['message']}')) : c.complete(m['result']);
    });
    var n = 0;
    Future<dynamic> rpc(String method, Map<String, dynamic> params) {
      final id = ++n;
      final c = Completer<dynamic>();
      pending[id] = c;
      ch.sink.add(jsonEncode({'jsonrpc': '2.0', 'id': id, 'method': method, 'params': params}));
      return c.future.timeout(const Duration(seconds: 15));
    }

    try {
      await rpc('hello', {'protocolVersion': protocolVersion});
      final r = await rpc('pair.claim', {'code': code, 'deviceName': deviceName}) as Map;
      return r['token'] as String;
    } finally {
      await sub.cancel();
      await ch.sink.close();
    }
  }
}
