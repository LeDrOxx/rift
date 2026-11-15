import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/rpc_client.dart';
import '../../core/storage.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import 'mirror_view.dart';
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
  /// Launch configurations from the project's .vscode/launch.json (shared with VS Code).
  List<String> _configs = [];
  String? _config;
  String? _streamingId;
  bool _busy = false;
  final _logs = <({String line, bool error})>[];
  int _unseenErrors = 0;
  late final VideoClient _video;
  final List<StreamSubscription> _subs = [];

  @override
  bool get wantKeepAlive => true;

  RiftClient get _c => ref.read(clientProvider)!;

  @override
  void initState() {
    super.initState();
    _video = VideoClient(_c);
    Prefs.quality().then((q) => _quality = q);
    _subs.add(
      _c.events.listen((e) {
        switch (e.type) {
          case 'devices.changed':
            setState(() => _devices = ((e.data as List?) ?? []).map((d) => DeviceInfo.fromJson(Map<String, dynamic>.from(d as Map))).toList());
          case 'app.state' when e.project == widget.project:
            setState(() => _app = RunningApp.fromJson(e.map));
          case 'app.log' when e.project == widget.project:
            final isError = e.map['error'] == true;
            _logs.add((line: e.map['line'] as String? ?? '', error: isError));
            if (_logs.length > 800) _logs.removeRange(0, _logs.length - 800);
            if (isError) setState(() => _unseenErrors++);
          case 'app.reloaded' when e.project == widget.project:
            if (mounted) {
              final ok = e.map['ok'] == true;
              ScaffoldMessenger.of(context).showSnackBar(SnackBar(duration: const Duration(seconds: 2), content: Text(ok ? 'Hot reloaded after Claude\'s edit' : 'Reload: ${e.map['message']}')));
            }
          case 'stream.state':
            final id = e.map['deviceId'] as String?;
            if (id != _streamingId) setState(() => _streamingId = id);
            if (id != null && _video.state == 'idle') _video.connect().catchError((_) {});
            _video.knownSize((e.map['width'] as num?)?.toInt() ?? 0, (e.map['height'] as num?)?.toInt() ?? 0);
          case 'ui.navigate':
            final id = e.map['deviceId'] as String?;
            if (id != null) setState(() => _selected = id);
        }
      }),
    );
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
      final cfg = widget.isFlutter ? await _c.call('app.configs', {'project': widget.project}).catchError((_) => null) as Map? : null;
      setState(() {
        _devices = r.map((d) => DeviceInfo.fromJson(Map<String, dynamic>.from(d as Map))).toList();
        _app = app == null ? null : RunningApp.fromJson(Map<String, dynamic>.from(app as Map));
        _streamingId = (stream['device'] as Map?)?['id'] as String?;
        _configs = [for (final c in (cfg?['configs'] as List?) ?? const []) (c as Map)['name'] as String];
        _config = _configs.contains(_config) ? _config : cfg?['selected'] as String?;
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
    await _c.call('app.run', {'project': widget.project, 'deviceId': d.id, 'config': ?_config}, const Duration(minutes: 1));
    if (_streamingId != d.id) {
      await _c.call('stream.start', {'deviceId': d.id, 'quality': _quality});
      await _video.connect();
    }
  });

  /// Picks the launch.json configuration Run uses. Changing it while the app runs restarts with it.
  Widget _configPicker(bool appActive) => PopupMenuButton<String>(
        tooltip: 'Launch configuration',
        enabled: !_busy,
        initialValue: _config,
        onSelected: (name) {
          setState(() => _config = name);
          final d = _device;
          if (appActive && d != null && d.booted) _run();
        },
        itemBuilder: (_) => [for (final n in _configs) PopupMenuItem(value: n, child: Text(n))],
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.tune, size: 16, color: RiftColors.textDim),
            const SizedBox(width: 6),
            Flexible(child: Text(_config ?? 'Configuration', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, color: RiftColors.textDim))),
            const Icon(Icons.arrow_drop_down, size: 18, color: RiftColors.textDim),
          ]),
        ),
      );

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

  Future<void> _pickDevice() async {
    final picked = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      backgroundColor: RiftColors.sidebar,
      builder: (_) => _DeviceSheet(devices: _devices, selected: _device?.id, streamingId: _streamingId),
    );
    if (picked != null) setState(() => _selected = picked);
  }

  void _showLogs() {
    setState(() => _unseenErrors = 0);
    var errorsOnly = false;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: RiftColors.bg,
      builder: (_) => FractionallySizedBox(
        heightFactor: 0.75,
        child: StatefulBuilder(
          builder: (context, set) {
            final lines = _logs.reversed.where((l) => !errorsOnly || l.error).toList();
            return Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
                  child: Row(
                    children: [
                      const Text('Run logs', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
                      const SizedBox(width: 10),
                      FilterChip(label: const Text('Errors only'), selected: errorsOnly, showCheckmark: false, onSelected: (v) => set(() => errorsOnly = v)),
                      const Spacer(),
                      IconButton(
                        tooltip: 'Copy',
                        icon: const Icon(Icons.copy_rounded, size: 20),
                        onPressed: lines.isEmpty
                            ? null
                            : () {
                                Clipboard.setData(ClipboardData(text: lines.reversed.map((l) => l.line).join('\n')));
                                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(duration: Duration(seconds: 1), content: Text('Logs copied')));
                              },
                      ),
                      IconButton(tooltip: 'Clear', icon: const Icon(Icons.delete_outline, size: 21), onPressed: () => set(_logs.clear)),
                    ],
                  ),
                ),
                const Divider(height: 1),
                if (lines.isEmpty)
                  Expanded(
                    child: Center(
                      child: Text(errorsOnly ? 'No errors' : 'No logs yet. Run the app to see its output.', style: const TextStyle(color: RiftColors.textDim)),
                    ),
                  ),
                if (lines.isNotEmpty)
                  Expanded(
                    child: ListView.builder(
                      reverse: true,
                      itemCount: lines.length,
                      itemBuilder: (_, i) => Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 1),
                        child: SelectableText(
                          lines[i].line,
                          style: TextStyle(fontFamily: monoFont, fontSize: 11.5, color: lines[i].error ? RiftColors.error : RiftColors.text),
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final d = _device;
    final streamingThis = d != null && _streamingId == d.id;
    final appActive = _app?.active == true;
    return Column(
      children: [
        Material(
          color: RiftColors.sidebar,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 4, 4, 4),
            child: Row(
              children: [
                Expanded(
                  child: _DeviceButton(device: d, streaming: streamingThis, onTap: _devices.isEmpty ? null : _pickDevice),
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
                    onPressed: _busy
                        ? null
                        : () => _guard(() async {
                            await _video.disconnect();
                            await _c.call('devices.shutdown', {'id': d.id});
                            await _refresh();
                          }),
                  ),
              ],
            ),
          ),
        ),
        if (widget.isFlutter)
          Material(
            color: RiftColors.bg,
            child: Row(
              children: [
                const SizedBox(width: 4),
                TextButton.icon(
                  onPressed: _busy || d == null || !d.booted ? null : (appActive ? () => _guard(() async => _c.call('app.stop', {'project': widget.project})) : _run),
                  icon: Icon(appActive ? Icons.stop : Icons.play_arrow, color: appActive ? RiftColors.error : RiftColors.added),
                  label: Text(appActive ? 'Stop' : 'Run'),
                ),
                IconButton(
                  tooltip: 'Hot reload',
                  icon: const Icon(Icons.bolt, color: RiftColors.warning),
                  onPressed: _app?.state == 'running' ? () => _guard(() async => _c.call('app.reload', {'project': widget.project})) : null,
                ),
                IconButton(
                  tooltip: 'Hot restart',
                  icon: const Icon(Icons.restart_alt),
                  onPressed: _app?.state == 'running' ? () => _guard(() async => _c.call('app.reload', {'project': widget.project, 'full': true})) : null,
                ),
                if (_app != null) _AppStatePill(state: _app!.state),
                if (_configs.isNotEmpty) Flexible(child: _configPicker(appActive)),
                const Spacer(),
                IconButton(
                  tooltip: 'Logs',
                  icon: Badge(
                    isLabelVisible: _unseenErrors > 0,
                    label: Text(_unseenErrors > 99 ? '99+' : '$_unseenErrors'),
                    backgroundColor: RiftColors.error,
                    child: const Icon(Icons.article_outlined),
                  ),
                  onPressed: _showLogs,
                ),
              ],
            ),
          ),
        Expanded(
          child: ListenableBuilder(
            listenable: _video,
            builder: (context, _) {
              if (!streamingThis) {
                return _IdleDevice(device: d, busy: _busy, onStart: d == null ? null : _bootAndStream, onPick: _devices.isEmpty ? null : _pickDevice);
              }
              return MirrorSurface(video: _video);
            },
          ),
        ),
        if (streamingThis)
          Material(
            color: RiftColors.sidebar,
            child: SafeArea(
              top: false,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  if (d.platform == 'android') IconButton(tooltip: 'Back', icon: const Icon(Icons.arrow_back), onPressed: () => _button('back')),
                  IconButton(tooltip: 'Home', icon: const Icon(Icons.circle_outlined), onPressed: () => _button('home')),
                  IconButton(tooltip: 'App switcher', icon: const Icon(Icons.layers_outlined), onPressed: () => _button('appSwitch')),
                  IconButton(tooltip: 'Rotate', icon: const Icon(Icons.screen_rotation), onPressed: () => _button('rotate')),
                  IconButton(tooltip: 'Type', icon: const Icon(Icons.keyboard_outlined), onPressed: _type),
                  IconButton(tooltip: 'Lock', icon: const Icon(Icons.lock_outline), onPressed: () => _button('lock')),
                  IconButton(
                    tooltip: 'Full screen',
                    icon: const Icon(Icons.fullscreen),
                    onPressed: () => Navigator.of(context, rootNavigator: true).push(
                      MaterialPageRoute(
                        fullscreenDialog: true,
                        builder: (_) => FullscreenMirror(video: _video, platform: d.platform, onType: (_) => _type()),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

// ---- pieces ------------------------------------------------------------------------------------

({String label, Color color}) _deviceStatus(DeviceInfo d, {bool streaming = false}) => switch (d.state) {
  'booted' => (label: streaming ? 'Live' : 'Booted', color: RiftColors.added),
  'booting' => (label: 'Booting…', color: RiftColors.warning),
  _ => (label: 'Off', color: RiftColors.textDim),
};

IconData _platformIcon(String p) => p == 'android' ? Icons.android : Icons.phone_iphone;

class _StatusDot extends StatelessWidget {
  const _StatusDot(this.color);
  final Color color;
  @override
  Widget build(BuildContext context) => Container(
    width: 8,
    height: 8,
    decoration: BoxDecoration(color: color, shape: BoxShape.circle),
  );
}

/// The current device: name, OS and status. Tap to switch.
class _DeviceButton extends StatelessWidget {
  const _DeviceButton({required this.device, required this.streaming, required this.onTap});
  final DeviceInfo? device;
  final bool streaming;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) {
    final d = device;
    final st = d == null ? null : _deviceStatus(d, streaming: streaming);
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        child: Row(
          children: [
            Icon(d == null ? Icons.devices_outlined : _platformIcon(d.platform), size: 22, color: RiftColors.textDim),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    d?.name ?? 'Choose a device',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                  ),
                  if (d != null)
                    Row(
                      children: [
                        _StatusDot(st!.color),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            [st.label, if (d.os != null) d.os!].join(' · '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 12, color: RiftColors.textDim),
                          ),
                        ),
                      ],
                    ),
                ],
              ),
            ),
            const Icon(Icons.unfold_more_rounded, size: 20, color: RiftColors.textDim),
          ],
        ),
      ),
    );
  }
}

class _DeviceSheet extends StatelessWidget {
  const _DeviceSheet({required this.devices, required this.selected, required this.streamingId});
  final List<DeviceInfo> devices;
  final String? selected;
  final String? streamingId;
  @override
  Widget build(BuildContext context) {
    // Running devices first, then by platform and name.
    final sorted = [...devices]
      ..sort((a, b) {
        final r = (b.booted ? 1 : 0) - (a.booted ? 1 : 0);
        if (r != 0) return r;
        final p = a.platform.compareTo(b.platform);
        return p != 0 ? p : a.name.compareTo(b.name);
      });
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.7),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(20, 16, 20, 8),
            child: Text(
              'DEVICES',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: RiftColors.textDim, letterSpacing: 0.3),
            ),
          ),
          Flexible(
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.only(bottom: 16),
              children: [
                for (final d in sorted)
                  ListTile(
                    leading: Icon(_platformIcon(d.platform), color: d.booted ? RiftColors.text : RiftColors.textDim),
                    title: Text(d.name, style: TextStyle(fontWeight: d.id == selected ? FontWeight.w600 : FontWeight.w500)),
                    subtitle: Row(
                      children: [
                        _StatusDot(_deviceStatus(d, streaming: d.id == streamingId).color),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text([_deviceStatus(d, streaming: d.id == streamingId).label, if (d.os != null) d.os!].join(' · '), overflow: TextOverflow.ellipsis),
                        ),
                      ],
                    ),
                    trailing: d.id == selected ? const Icon(Icons.check_rounded, color: RiftColors.accentText) : null,
                    selected: d.id == selected,
                    selectedTileColor: RiftColors.accentSoft,
                    onTap: () => Navigator.pop(context, d.id),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _AppStatePill extends StatelessWidget {
  const _AppStatePill({required this.state});
  final String state;
  @override
  Widget build(BuildContext context) {
    final (label, color, spin) = switch (state) {
      'starting' => ('Building…', RiftColors.warning, true),
      'reloading' => ('Reloading…', RiftColors.warning, true),
      'running' => ('Running', RiftColors.added, false),
      'failed' => ('Failed', RiftColors.error, false),
      _ => ('Stopped', RiftColors.textDim, false),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(color: color.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(12)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (spin) SizedBox(width: 10, height: 10, child: CircularProgressIndicator(strokeWidth: 1.6, color: color)) else _StatusDot(color),
          const SizedBox(width: 6),
          Text(
            label,
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: color),
          ),
        ],
      ),
    );
  }
}

/// Shown until the selected device is streaming: what it is, and one clear action.
class _IdleDevice extends StatelessWidget {
  const _IdleDevice({required this.device, required this.busy, required this.onStart, required this.onPick});
  final DeviceInfo? device;
  final bool busy;
  final VoidCallback? onStart;
  final VoidCallback? onPick;
  @override
  Widget build(BuildContext context) {
    final d = device;
    if (d == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.devices_outlined, size: 48, color: RiftColors.textDim),
              const SizedBox(height: 12),
              const Text(
                'No simulators or emulators found on your Mac.',
                textAlign: TextAlign.center,
                style: TextStyle(color: RiftColors.textDim),
              ),
              if (onPick != null) ...[const SizedBox(height: 12), OutlinedButton(onPressed: onPick, child: const Text('Choose a device'))],
            ],
          ),
        ),
      );
    }
    final booting = busy || d.state == 'booting';
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 84,
              height: 84,
              decoration: BoxDecoration(
                color: RiftColors.sidebar,
                borderRadius: BorderRadius.circular(22),
                border: Border.all(color: RiftColors.border),
              ),
              child: Icon(_platformIcon(d.platform), size: 40, color: RiftColors.textDim),
            ),
            const SizedBox(height: 16),
            Text(d.name, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            Text(
              booting ? (d.booted ? 'Starting the stream…' : 'Booting… this can take a minute') : [d.booted ? 'Booted, not shown yet' : 'Turned off', if (d.os != null) d.os!].join(' · '),
              style: const TextStyle(fontSize: 13, color: RiftColors.textDim),
            ),
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: booting ? null : onStart,
              icon: booting ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : Icon(d.booted ? Icons.cast_rounded : Icons.power_settings_new_rounded),
              label: Text(d.booted ? 'Show screen' : 'Boot and show'),
            ),
            const SizedBox(height: 10),
            const Text('Device controls never use your Claude plan.', style: TextStyle(fontSize: 12, color: RiftColors.textDim)),
          ],
        ),
      ),
    );
  }
}
