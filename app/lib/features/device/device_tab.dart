import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/rpc_client.dart';
import '../../core/storage.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import 'video_client.dart';

/// Live simulator/emulator + run controls. Buttons here never use Claude quota.
class DeviceTab extends ConsumerStatefulWidget {
  const DeviceTab({super.key, required this.project, required this.isFlutter, this.preferDeviceId});
  final String project;
  final bool isFlutter;
  final String? preferDeviceId;
  @override
  ConsumerState<DeviceTab> createState() => _DeviceTabState();
}

class _DeviceTabState extends ConsumerState<DeviceTab> with AutomaticKeepAliveClientMixin {
  List<DeviceInfo> _devices = [];
  String? _selected;
  String _quality = 'balanced';
  RunningApp? _app;
  String? _streamingId;
  bool _busy = false;
  final _logs = <({String line, bool error})>[];
  late final VideoClient _video;
  final List<StreamSubscription> _subs = [];
  final _pointerIds = <int, int>{};

  @override
  bool get wantKeepAlive => true;

  RiftClient get _c => ref.read(clientProvider)!;

  @override
  void initState() {
    super.initState();
    _video = VideoClient(_c);
    Prefs.quality().then((q) => _quality = q);
    _subs.add(_c.events.listen((e) {
      switch (e.type) {
        case 'devices.changed':
          setState(() => _devices = ((e.data as List?) ?? []).map((d) => DeviceInfo.fromJson(Map<String, dynamic>.from(d as Map))).toList());
        case 'app.state' when e.project == widget.project:
          setState(() => _app = RunningApp.fromJson(e.map));
        case 'app.log' when e.project == widget.project:
          _logs.add((line: e.map['line'] as String? ?? '', error: e.map['error'] == true));
          if (_logs.length > 800) _logs.removeRange(0, _logs.length - 800);
        case 'app.reloaded' when e.project == widget.project:
          if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(duration: const Duration(seconds: 2), content: Text(e.map['ok'] == true ? 'Hot reloaded after Claude\'s edit' : 'Reload: ${e.map['message']}')));
        case 'stream.state':
          final id = e.map['deviceId'] as String?;
          if (id != _streamingId) setState(() => _streamingId = id);
          if (id != null && _video.state == 'idle') _video.connect().catchError((_) {});
          _video.knownSize((e.map['width'] as num?)?.toInt() ?? 0, (e.map['height'] as num?)?.toInt() ?? 0);
        case 'ui.navigate':
          final id = e.map['deviceId'] as String?;
          if (id != null) setState(() => _selected = id);
      }
    }));
    _refresh();
  }

  @override
  void didUpdateWidget(DeviceTab old) {
    super.didUpdateWidget(old);
    if (widget.preferDeviceId != null && widget.preferDeviceId != old.preferDeviceId) setState(() => _selected = widget.preferDeviceId);
  }

  @override
  void dispose() {
    for (final s in _subs) {
      s.cancel();
    }
    _video.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    try {
      final r = await _c.call('devices.list') as List;
      final app = await _c.call('app.get', {'project': widget.project});
      final stream = await _c.call('stream.get') as Map;
      setState(() {
        _devices = r.map((d) => DeviceInfo.fromJson(Map<String, dynamic>.from(d as Map))).toList();
        _app = app == null ? null : RunningApp.fromJson(Map<String, dynamic>.from(app as Map));
        _streamingId = (stream['device'] as Map?)?['id'] as String?;
        _video.knownSize((stream['width'] as num?)?.toInt() ?? 0, (stream['height'] as num?)?.toInt() ?? 0);
        _selected ??= widget.preferDeviceId ?? _streamingId ?? _devices.where((d) => d.booted).firstOrNull?.id ?? _devices.firstOrNull?.id;
      });
      if (_streamingId != null && _video.state == 'idle') await _video.connect();
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  DeviceInfo? get _device => _devices.where((d) => d.id == _selected || d.avd == _selected || d.serial == _selected).firstOrNull;

  Future<void> _guard(Future<void> Function() fn) async {
    setState(() => _busy = true);
    try {
      await fn();
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _bootAndStream() => _guard(() async {
        var d = _device!;
        if (!d.booted) {
          final r = await _c.call('devices.boot', {'id': d.id}, const Duration(minutes: 5)) as Map;
          d = DeviceInfo.fromJson(Map<String, dynamic>.from(r));
          setState(() => _selected = d.id);
        }
        await _c.call('stream.start', {'deviceId': d.id, 'quality': _quality}, const Duration(seconds: 90));
        setState(() => _streamingId = d.id);
        await _video.connect();
        await _refresh();
      });

  Future<void> _run() => _guard(() async {
        final d = _device;
        if (d == null || !d.booted) throw RpcException('NOT_BOOTED', 'Boot the device first');
        await _c.call('app.run', {'project': widget.project, 'deviceId': d.id}, const Duration(minutes: 1));
        if (_streamingId != d.id) {
          await _c.call('stream.start', {'deviceId': d.id, 'quality': _quality});
          await _video.connect();
        }
      });

  void _sendTouch(PointerEvent e, String action, Size box) {
    final w = _video.width, h = _video.height;
    if (w == 0 || h == 0) return;
    // Map from the widget box (video letterboxed with BoxFit.contain) to 0..1 video coords.
    final scale = (box.width / w < box.height / h) ? box.width / w : box.height / h;
    final vw = w * scale, vh = h * scale;
    final ox = (box.width - vw) / 2, oy = (box.height - vh) / 2;
    final x = (e.localPosition.dx - ox) / vw, y = (e.localPosition.dy - oy) / vh;
    if (action == 'down' && (x < 0 || x > 1 || y < 0 || y > 1)) return;
    final id = _pointerIds.putIfAbsent(e.pointer, () => _pointerIds.length);
    if (action == 'up' || action == 'cancel') _pointerIds.remove(e.pointer);
    _video.input({'type': 'touch', 'action': action, 'x': x.clamp(0.0, 1.0), 'y': y.clamp(0.0, 1.0), 'pointer': id});
  }

  void _button(String b) {
    HapticFeedback.selectionClick();
    _video.input({'type': 'button', 'button': b});
  }

  Future<void> _type() async {
    final t = TextEditingController();
    final r = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Type into the device'),
        content: TextField(controller: t, autofocus: true, onSubmitted: (v) => Navigator.pop(c, v)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, t.text), child: const Text('Send')),
        ],
      ),
    );
    if (r != null && r.isNotEmpty) {
      _video.input({'type': 'text', 'text': r});
      _video.input({'type': 'key', 'key': 'enter'});
    }
  }

  void _showLogs() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: RiftColors.bg,
      builder: (_) => FractionallySizedBox(
        heightFactor: 0.75,
        child: StatefulBuilder(builder: (context, set) {
          final lines = _logs.reversed.toList();
          return Column(children: [
            ListTile(title: const Text('flutter run logs'), trailing: IconButton(icon: const Icon(Icons.delete_outline), onPressed: () => set(_logs.clear))),
            const Divider(),
            Expanded(
              child: ListView.builder(
                reverse: true,
                itemCount: lines.length,
                itemBuilder: (_, i) => Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 1),
                  child: SelectableText(lines[i].line, style: TextStyle(fontFamily: monoFont, fontSize: 11.5, color: lines[i].error ? RiftColors.error : RiftColors.text)),
                ),
              ),
            ),
          ]);
        }),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final d = _device;
    final streamingThis = d != null && _streamingId == d.id;
    final appActive = _app?.active == true;
    return Column(children: [
      Material(
        color: RiftColors.sidebar,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 4, 4, 4),
          child: Row(children: [
            Expanded(
              child: DropdownButton<String>(
                isExpanded: true,
                underline: const SizedBox(),
                value: d?.id,
                hint: const Text('Choose a device'),
                items: [
                  for (final x in _devices)
                    DropdownMenuItem(
                      value: x.id,
                      child: Row(children: [
                        Icon(x.platform == 'ios' ? Icons.phone_iphone : Icons.android, size: 18, color: x.booted ? RiftColors.added : RiftColors.textDim),
                        const SizedBox(width: 8),
                        Expanded(child: Text('${x.name}${x.os != null ? '  ${x.os}' : ''}', overflow: TextOverflow.ellipsis)),
                      ]),
                    ),
                ],
                onChanged: (v) => setState(() => _selected = v),
              ),
            ),
            PopupMenuButton<String>(
              tooltip: 'Quality',
              icon: const Icon(Icons.high_quality_outlined),
              initialValue: _quality,
              onSelected: (q) async {
                setState(() => _quality = q);
                await Prefs.setQuality(q);
                if (_streamingId != null) await _guard(() async => _c.call('stream.start', {'deviceId': _streamingId, 'quality': q}));
              },
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'low', child: Text('Low (cellular)')),
                PopupMenuItem(value: 'balanced', child: Text('Balanced')),
                PopupMenuItem(value: 'sharp', child: Text('Sharp')),
              ],
            ),
            if (d != null && d.booted)
              IconButton(
                tooltip: 'Shut down',
                icon: const Icon(Icons.power_settings_new),
                onPressed: _busy ? null : () => _guard(() async {
                      await _video.disconnect();
                      await _c.call('devices.shutdown', {'id': d.id});
                      await _refresh();
                    }),
              ),
          ]),
        ),
      ),
      if (widget.isFlutter)
        Material(
          color: RiftColors.bg,
          child: Row(children: [
            const SizedBox(width: 4),
            TextButton.icon(
              onPressed: _busy || d == null ? null : (appActive ? () => _guard(() async => _c.call('app.stop', {'project': widget.project})) : _run),
              icon: Icon(appActive ? Icons.stop : Icons.play_arrow, color: appActive ? RiftColors.error : RiftColors.added),
              label: Text(appActive ? 'Stop' : 'Run'),
            ),
            IconButton(tooltip: 'Hot reload', icon: const Icon(Icons.bolt, color: RiftColors.warning), onPressed: _app?.state == 'running' ? () => _guard(() async => _c.call('app.reload', {'project': widget.project})) : null),
            IconButton(tooltip: 'Hot restart', icon: const Icon(Icons.restart_alt), onPressed: _app?.state == 'running' ? () => _guard(() async => _c.call('app.reload', {'project': widget.project, 'full': true})) : null),
            Text(_app == null ? '' : _app!.state, style: const TextStyle(fontSize: 12, color: RiftColors.textDim)),
            const Spacer(),
            IconButton(tooltip: 'Logs', icon: const Icon(Icons.article_outlined), onPressed: _showLogs),
          ]),
        ),
      Expanded(
        child: ListenableBuilder(
          listenable: _video,
          builder: (context, _) {
            if (!streamingThis) {
              return Center(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Icon(d?.platform == 'android' ? Icons.android : Icons.phone_iphone, size: 56, color: RiftColors.textDim),
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    onPressed: _busy || d == null ? null : _bootAndStream,
                    icon: _busy ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.cast),
                    label: Text(d == null ? 'No device' : d.booted ? 'Show ${d.name}' : 'Boot ${d.name}'),
                  ),
                ]),
              );
            }
            return LayoutBuilder(builder: (context, box) {
              final size = Size(box.maxWidth, box.maxHeight);
              return Stack(children: [
                Positioned.fill(
                  child: Listener(
                    onPointerDown: (e) => _sendTouch(e, 'down', size),
                    onPointerMove: (e) => _sendTouch(e, 'move', size),
                    onPointerUp: (e) => _sendTouch(e, 'up', size),
                    onPointerCancel: (e) => _sendTouch(e, 'cancel', size),
                    child: RTCVideoView(_video.renderer, objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitContain),
                  ),
                ),
                if (_video.state != 'connected')
                  Positioned(
                    top: 8,
                    left: 0,
                    right: 0,
                    child: Center(
                      child: Chip(
                        label: ConstrainedBox(
                          constraints: BoxConstraints(maxWidth: size.width - 80),
                          child: Text(_video.state == 'failed' ? (_video.error ?? 'Video failed') : 'Connecting video…', maxLines: 3),
                        ),
                        onDeleted: _video.state == 'failed' ? () => _video.connect(force: true).catchError((_) {}) : null,
                        deleteIcon: const Icon(Icons.refresh, size: 16),
                      ),
                    ),
                  ),
              ]);
            });
          },
        ),
      ),
      if (streamingThis)
        Material(
          color: RiftColors.sidebar,
          child: SafeArea(
            top: false,
            child: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
              if (d.platform == 'android') IconButton(tooltip: 'Back', icon: const Icon(Icons.arrow_back), onPressed: () => _button('back')),
              IconButton(tooltip: 'Home', icon: const Icon(Icons.circle_outlined), onPressed: () => _button('home')),
              IconButton(tooltip: 'App switcher', icon: const Icon(Icons.layers_outlined), onPressed: () => _button('appSwitch')),
              IconButton(tooltip: 'Rotate', icon: const Icon(Icons.screen_rotation), onPressed: () => _button('rotate')),
              IconButton(tooltip: 'Type', icon: const Icon(Icons.keyboard_outlined), onPressed: _type),
              IconButton(tooltip: 'Lock', icon: const Icon(Icons.lock_outline), onPressed: () => _button('lock')),
            ]),
          ),
        ),
    ]);
  }
}
