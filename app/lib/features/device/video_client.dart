import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../../core/rpc_client.dart';
import '../../core/host.dart';

/// Receives the Mac's H.264 track over WebRTC and sends touches over the "input" data channel.
/// ICE uses host candidates only (no STUN/TURN) — over Tailscale both ends have 100.x addresses.
///
/// Only one connection attempt runs at a time; signals carry a peerId and anything for an older
/// peer is ignored; signals are applied strictly in order (offer before candidates).
class VideoClient extends ChangeNotifier {
  VideoClient(this.client);

  final RiftClient client;
  final renderer = RTCVideoRenderer();
  RTCPeerConnection? _pc;
  RTCDataChannel? _dc;
  StreamSubscription? _sig;
  bool _initialised = false;
  Future<void>? _inFlight;
  String? _peerId;
  Future<void> _queue = Future.value();
  final _pendingRemoteIce = <RTCIceCandidate>[];
  bool _remoteSet = false;

  String state = 'idle'; // idle connecting connected failed
  String? error;
  int width = 0;
  int height = 0;

  /// Connects unless a connection is already up or being set up. `force` restarts it.
  Future<void> connect({bool force = false}) {
    if (!force && (state == 'connected' || _inFlight != null)) return _inFlight ?? Future.value();
    final f = _connect().whenComplete(() => _inFlight = null);
    _inFlight = f;
    return f;
  }

  Future<void> _connect() async {
    if (!_initialised) {
      await renderer.initialize();
      _initialised = true;
    }
    await _teardown();
    error = null;
    _set('connecting');
    final pc = await createPeerConnection({'iceServers': [], 'sdpSemantics': 'unified-plan'});
    _pc = pc;
    _peerId = null;
    _remoteSet = false;
    _pendingRemoteIce.clear();

    pc.onTrack = (e) async {
      if (e.track.kind != 'video') return;
      if (e.streams.isNotEmpty) {
        renderer.srcObject = e.streams.first;
      } else {
        final s = await createLocalMediaStream('rift');
        await s.addTrack(e.track);
        renderer.srcObject = s;
      }
      notifyListeners();
    };
    pc.onDataChannel = (dc) {
      _dc = dc;
      dc.onMessage = (m) {
        try {
          final j = jsonDecode(m.text) as Map<String, dynamic>;
          if (j['type'] == 'size') {
            width = (j['width'] as num).toInt();
            height = (j['height'] as num).toInt();
            notifyListeners();
          }
        } catch (_) {}
      };
    };
    pc.onIceCandidate = (c) {
      if (c.candidate == null || _peerId == null) return;
      client.call('stream.ice', {'peerId': _peerId, 'candidate': c.candidate, 'mid': c.sdpMid ?? 'video'}).catchError((_) => null);
    };
    pc.onConnectionState = (s) {
      if (pc != _pc) return;
      switch (s) {
        case RTCPeerConnectionState.RTCPeerConnectionStateConnected:
          _set('connected');
        case RTCPeerConnectionState.RTCPeerConnectionStateFailed:
          error = 'Video connection failed (no network path between this $phoneWord and your ${Host.word} over Tailscale)';
          _set('failed');
        case RTCPeerConnectionState.RTCPeerConnectionStateDisconnected:
          _set('connecting');
        default:
          break;
      }
    };

    // Serialize signal handling: each message waits for the previous one.
    _sig = client.webrtcSignals.listen((m) {
      _queue = _queue.then((_) => _handleSignal(pc, m)).catchError((e) {
        debugPrint('webrtc signal error: $e');
      });
    });

    try {
      await client.call('stream.connect');
    } catch (e) {
      error = e.toString();
      _set('failed');
      rethrow;
    }
    // If nothing connects within 20 s, say so instead of spinning forever.
    Timer(const Duration(seconds: 20), () {
      if (pc == _pc && state == 'connecting') {
        error = 'Video timed out. Check Tailscale is on, then tap retry.';
        _set('failed');
      }
    });
  }

  Future<void> _handleSignal(RTCPeerConnection pc, Map<String, dynamic> m) async {
    if (pc != _pc) return;
    final peerId = m['peerId'] as String?;
    if (m['type'] == 'offer') {
      if (_peerId != null && peerId != _peerId) return; // offer for a stale peer
      _peerId = peerId;
      await pc.setRemoteDescription(RTCSessionDescription(m['sdp'] as String, 'offer'));
      _remoteSet = true;
      final answer = await pc.createAnswer({});
      await pc.setLocalDescription(answer);
      await client.call('stream.answer', {'peerId': _peerId, 'sdp': answer.sdp});
      for (final c in _pendingRemoteIce) {
        await pc.addCandidate(c);
      }
      _pendingRemoteIce.clear();
    } else if (m['type'] == 'ice') {
      if (_peerId != null && peerId != _peerId) return;
      final cand = RTCIceCandidate((m['candidate'] as String).replaceFirst(RegExp(r'^a='), ''), m['mid'] as String?, null);
      if (_remoteSet) {
        await pc.addCandidate(cand);
      } else {
        _pendingRemoteIce.add(cand);
      }
    }
  }

  /// Video size from the stream status (backup for the data-channel size message).
  void knownSize(int w, int h) {
    if (w <= 0 || h <= 0 || (w == width && h == height)) return;
    width = w;
    height = h;
    notifyListeners();
  }

  /// Sends an input event; falls back to the WebSocket when the data channel isn't open.
  void input(Map<String, dynamic> ev) {
    final dc = _dc;
    if (dc != null && dc.state == RTCDataChannelState.RTCDataChannelOpen) {
      dc.send(RTCDataChannelMessage(jsonEncode(ev)));
    } else {
      client.call('stream.input', {'event': ev}).catchError((_) => null);
    }
  }

  Future<void> _teardown() async {
    await _sig?.cancel();
    _sig = null;
    final dc = _dc, pc = _pc;
    _dc = null;
    _pc = null;
    _peerId = null;
    await dc?.close();
    await pc?.close();
    renderer.srcObject = null;
  }

  Future<void> disconnect({bool notifyMac = true}) async {
    await _teardown();
    if (notifyMac) client.call('stream.disconnect').catchError((_) => null);
    _set('idle');
  }

  void _set(String s) {
    state = s;
    notifyListeners();
  }

  @override
  void dispose() {
    disconnect();
    if (_initialised) renderer.dispose();
    super.dispose();
  }
}
