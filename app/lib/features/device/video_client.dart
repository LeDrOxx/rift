import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../../core/rpc_client.dart';

/// Receives the Mac's H.264 track over WebRTC and sends touches over the "input" data channel.
/// ICE uses host candidates only (no STUN/TURN) — over Tailscale both ends have 100.x addresses.
class VideoClient extends ChangeNotifier {
  VideoClient(this.client);

  final RiftClient client;
  final renderer = RTCVideoRenderer();
  RTCPeerConnection? _pc;
  RTCDataChannel? _dc;
  StreamSubscription? _sig;
  bool _initialised = false;

  String state = 'idle'; // idle connecting connected failed
  int width = 0;
  int height = 0;

  Future<void> connect() async {
    if (!_initialised) {
      await renderer.initialize();
      _initialised = true;
    }
    await disconnect(notifyMac: false);
    _set('connecting');
    final pc = await createPeerConnection({'iceServers': [], 'sdpSemantics': 'unified-plan'});
    _pc = pc;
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
      if (c.candidate == null) return;
      client.call('stream.ice', {'candidate': c.candidate, 'mid': c.sdpMid ?? 'video'}).catchError((_) => null);
    };
    pc.onConnectionState = (s) {
      if (s == RTCPeerConnectionState.RTCPeerConnectionStateConnected) _set('connected');
      if (s == RTCPeerConnectionState.RTCPeerConnectionStateFailed) _set('failed');
      if (s == RTCPeerConnectionState.RTCPeerConnectionStateDisconnected) _set('connecting');
    };
    _sig = client.webrtcSignals.listen((m) async {
      try {
        if (m['type'] == 'offer') {
          await pc.setRemoteDescription(RTCSessionDescription(m['sdp'] as String, 'offer'));
          final answer = await pc.createAnswer({});
          await pc.setLocalDescription(answer);
          await client.call('stream.answer', {'sdp': answer.sdp});
        } else if (m['type'] == 'ice') {
          final cand = (m['candidate'] as String).replaceFirst(RegExp(r'^a='), '');
          await pc.addCandidate(RTCIceCandidate(cand, m['mid'] as String?, null));
        }
      } catch (e) {
        debugPrint('webrtc signal error: $e');
      }
    });
    try {
      await client.call('stream.connect');
    } catch (e) {
      _set('failed');
      rethrow;
    }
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

  Future<void> disconnect({bool notifyMac = true}) async {
    await _sig?.cancel();
    _sig = null;
    await _dc?.close();
    _dc = null;
    await _pc?.close();
    _pc = null;
    renderer.srcObject = null;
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
