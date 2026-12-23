import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/rpc_client.dart';
import '../../core/storage.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import 'device_keyboard.dart';
import 'mirror_view.dart';
import 'video_client.dart';
import '../../core/host.dart';
import '../../core/app_icons.dart';

/// Live simulator/emulator + run controls. Buttons here never use Claude quota.
class DeviceTab extends ConsumerStatefulWidget {
  const DeviceTab({super.key, required this.project, required this.projectKind, this.preferDeviceId});
  final String project;
  /// The project's kind from the agent: flutter, react-native and native projects get the run bar.
  final String projectKind;
  final String? preferDeviceId;
  @override
  ConsumerState<DeviceTab> createState() => _DeviceTabState();
}

class _DeviceTabState extends ConsumerState<DeviceTab> with AutomaticKeepAliveClientMixin {
  List<DeviceInfo> _devices = [];
  String? _selected;
  /// The selection came from the user (picker, Boot) or Claude, not from the default rule: keep it
  /// even while that device is off.
  bool _userPicked = false;
  /// A device picked from "Show all devices" that isn't in the short list (yet: it joins it once booted).
  DeviceInfo? _picked;
  String _quality = 'balanced';
  RunningApp? _app;
  /// Run configurations: Flutter launch.json configs (shared with VS Code) or Xcode schemes.
  List<String> _configs = [];
  String? _config;
  String? _streamingId;
  bool _busy = false;
  bool _keyboardOpen = false;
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
            setState(() => _setDevices((e.data as List?) ?? const []));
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
            if (id != _streamingId) {
              setState(() {
                _streamingId = id;
                if (id != null && !_userPicked) _selected = id;
              });
            }
            if (id != null && _video.state == 'idle') _video.connect().catchError((_) {});
            _video.knownSize((e.map['width'] as num?)?.toInt() ?? 0, (e.map['height'] as num?)?.toInt() ?? 0);
          case 'ui.navigate':
            final id = e.map['deviceId'] as String?;
            if (id != null) {
              setState(() {
                _selected = id;
                _userPicked = true;
              });
            }
        }
      }),
    );
    _refresh();
  }

  @override
  void didUpdateWidget(DeviceTab old) {
    super.didUpdateWidget(old);
    if (widget.preferDeviceId != null && widget.preferDeviceId != old.preferDeviceId) {
      setState(() {
        _selected = widget.preferDeviceId;
        _userPicked = true;
      });
    }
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
      final cfg = _runnable ? await _c.call('app.configs', {'project': widget.project, 'platform': ?_device?.platform}).catchError((_) => null) as Map? : null;
      setState(() {
        _app = app == null ? null : RunningApp.fromJson(Map<String, dynamic>.from(app as Map));
        _streamingId = (stream['device'] as Map?)?['id'] as String?;
        _configs = [for (final c in (cfg?['configs'] as List?) ?? const []) (c as Map)['name'] as String];
        _config = _configs.contains(_config) ? _config : cfg?['selected'] as String?;
        _video.knownSize((stream['width'] as num?)?.toInt() ?? 0, (stream['height'] as num?)?.toInt() ?? 0);
        if (_selected == null && widget.preferDeviceId != null) {
          _selected = widget.preferDeviceId;
          _userPicked = true;
        }
        _setDevices(r);
      });
      if (_streamingId != null && _video.state == 'idle') await _video.connect();
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  /// Takes a new device list (call inside setState). The default is always a running device: the
  /// streaming one, then any booted simulator or emulator, then the first (the most recently used).
  /// The list changes as devices start and stop (in Rift or outside it), so the default follows;
  /// only a device the user picked themselves stays selected while it's off.
  void _setDevices(List raw) {
    _devices = _parseDevices(raw);
    if (_picked != null && _devices.any((d) => d.id == _picked!.id)) _picked = null;
    final d = _device;
    final off = d != null && !d.booted && d.state != 'booting';
    if (d == null || (off && !_userPicked)) {
      if (d == null) _userPicked = false;
      _selected = _streamingId ?? _devices.where((d) => d.booted).firstOrNull?.id ?? _devices.firstOrNull?.id;
    }
  }

  DeviceInfo? get _device => [..._devices, ?_picked].where((d) => d.id == _selected || d.avd == _selected || d.serial == _selected).firstOrNull;

  List<DeviceInfo> _parseDevices(List raw) => raw.map((d) => DeviceInfo.fromJson(Map<String, dynamic>.from(d as Map))).toList();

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
      setState(() {
        _selected = d.id;
        _userPicked = true;
      });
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

  /// Fresh capture on the Mac (new idb/scrcpy session) plus a new WebRTC connection: the fix for a
  /// frozen or black picture.
  Future<void> _refreshVideo() => _guard(() async {
    final id = _streamingId;
    if (id == null) return;
    HapticFeedback.selectionClick();
    await _c.call('stream.start', {'deviceId': id, 'quality': _quality, 'restart': true}, const Duration(seconds: 90));
    await _video.connect(force: true);
  });

  Future<void> _setQuality(String q) async {
    setState(() => _quality = q);
    await Prefs.setQuality(q);
    if (_streamingId != null) await _guard(() async => _c.call('stream.start', {'deviceId': _streamingId, 'quality': q}));
  }

  Future<void> _shutDown(DeviceInfo d) => _guard(() async {
    await _video.disconnect();
    await _c.call('devices.shutdown', {'id': d.id});
    await _refresh();
  });

  /// Device extras that don't need to be one tap away: video quality and shutting the device down.
  Widget _deviceMenu(DeviceInfo? d) => PopupMenuButton<String>(
        tooltip: 'More',
        icon: const AppIcon(AppIcons.moreVertical),
        onSelected: (v) {
          if (v == 'shutdown' && d != null) {
            _shutDown(d);
          } else if (v.startsWith('q:')) {
            _setQuality(v.substring(2));
          }
        },
        itemBuilder: (_) => [
          const PopupMenuItem(enabled: false, height: 32, child: Text('Video quality', style: TextStyle(fontSize: 12, color: RiftColors.textDim))),
          for (final (q, label) in const [('low', 'Low (cellular)'), ('balanced', 'Balanced'), ('sharp', 'Sharp')])
            CheckedPopupMenuItem(value: 'q:$q', checked: _quality == q, child: Text(label)),
          if (d != null && d.booted) ...[
            const PopupMenuDivider(),
            PopupMenuItem(
              value: 'shutdown',
              enabled: !_busy,
              child: const ListTile(dense: true, contentPadding: EdgeInsets.zero, leading: AppIcon(AppIcons.power), title: Text('Shut down device')),
            ),
          ],
        ],
      );

  /// Run when idle; while the app is up the same button stops it and shows what it's doing.
  Widget _runButton(DeviceInfo? d) {
    final state = _app?.state;
    final active = _app?.active == true;
    final (Widget icon, String label, Color color) = switch (state) {
      'starting' => (_Spinner(RiftColors.warning), 'Building…', RiftColors.warning),
      'reloading' => (_Spinner(RiftColors.warning), 'Reloading…', RiftColors.warning),
      'running' => (const AppIcon(AppIcons.stop, color: RiftColors.error), 'Stop', RiftColors.error),
      'failed' => (const AppIcon(AppIcons.refresh, color: RiftColors.error), 'Retry', RiftColors.error),
      _ => (const AppIcon(AppIcons.play, color: RiftColors.added), 'Run', RiftColors.added),
    };
    return Tooltip(
      message: active ? 'Stop the app' : (state == 'failed' ? 'Last run failed. Run again' : 'Run the app'),
      child: TextButton.icon(
        onPressed: _busy || d == null || !d.booted ? null : (active ? () => _guard(() async => _c.call('app.stop', {'project': widget.project})) : _run),
        icon: icon,
        label: Text(label, style: TextStyle(color: active || state == 'failed' ? color : null)),
      ),
    );
  }

  bool get _runnable => const {'flutter', 'react-native', 'native'}.contains(widget.projectKind);

  /// What the two reload buttons do, by kind: (light action, heavy action) as (icon, tooltip).
  /// Light = app.reload, heavy = app.reload full.
  ((AppIconData, Color?, String), (AppIconData, Color?, String)) get _reloadActions {
    final kind = _app?.kind ?? (widget.projectKind == 'native' ? 'native' : widget.projectKind);
    return switch (kind) {
      'flutter' => ((AppIcons.bolt, RiftColors.warning, 'Hot reload'), (AppIcons.rollback, null, 'Hot restart')),
      'react-native' => ((AppIcons.refresh, RiftColors.warning, 'Reload JS'), (AppIcons.wrench, null, 'Rebuild and reinstall')),
      _ => ((AppIcons.rollback, RiftColors.warning, 'Relaunch'), (AppIcons.wrench, null, 'Rebuild and reinstall')),
    };
  }

  /// Picks the configuration Run uses. Changing it while the app runs restarts with it.
  Widget _configPicker(bool appActive) => PopupMenuButton<String>(
        tooltip: 'Run configuration',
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
            const AppIcon(AppIcons.sliders, size: 16, color: RiftColors.textDim),
            const SizedBox(width: 6),
            Flexible(child: Text(_config ?? 'Configuration', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, color: RiftColors.textDim))),
            const AppIcon(AppIcons.caretDown, size: 18, color: RiftColors.textDim),
          ]),
        ),
      );

  void _button(String b) {
    HapticFeedback.selectionClick();
    _video.input({'type': 'button', 'button': b});
  }

  void _toggleKeyboard() => setState(() => _keyboardOpen = !_keyboardOpen);

  Future<void> _pickDevice() async {
    final picked = await showModalBottomSheet<DeviceInfo>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      backgroundColor: RiftColors.sidebar,
      builder: (_) => _DeviceSheet(
        devices: _devices,
        selected: _device?.id,
        streamingId: _streamingId,
        loadAll: () async => _parseDevices(await _c.call('devices.list', {'all': true}) as List),
      ),
    );
    if (picked != null) {
      setState(() {
        _selected = picked.id;
        _userPicked = true;
        _picked = _devices.any((d) => d.id == picked.id) ? null : picked;
      });
    }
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
                        icon: const AppIcon(AppIcons.copy, size: 20),
                        onPressed: lines.isEmpty
                            ? null
                            : () {
                                Clipboard.setData(ClipboardData(text: lines.reversed.map((l) => l.line).join('\n')));
                                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(duration: Duration(seconds: 1), content: Text('Logs copied')));
                              },
                      ),
                      IconButton(tooltip: 'Clear', icon: const AppIcon(AppIcons.trash, size: 21), onPressed: () => set(_logs.clear)),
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
                if (streamingThis) IconButton(tooltip: 'Refresh video', icon: const AppIcon(AppIcons.refresh), onPressed: _busy ? null : _refreshVideo),
                _deviceMenu(d),
              ],
            ),
          ),
        ),
        if (_runnable)
          Material(
            color: RiftColors.bg,
            child: Row(
              children: [
                const SizedBox(width: 4),
                _runButton(d),
                for (final (full, (icon, color, tip)) in [(false, _reloadActions.$1), (true, _reloadActions.$2)])
                  IconButton(
                    tooltip: tip,
                    icon: AppIcon(icon, color: color),
                    onPressed: _app?.state == 'running' ? () => _guard(() async => _c.call('app.reload', {'project': widget.project, if (full) 'full': true}, const Duration(minutes: 10))) : null,
                  ),
                if (_configs.isNotEmpty) Flexible(child: _configPicker(appActive)),
                const Spacer(),
                IconButton(
                  tooltip: 'Logs',
                  icon: Badge(
                    isLabelVisible: _unseenErrors > 0,
                    label: Text(_unseenErrors > 99 ? '99+' : '$_unseenErrors'),
                    backgroundColor: RiftColors.error,
                    child: const AppIcon(AppIcons.fileText),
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
        if (streamingThis && _keyboardOpen)
          DeviceKeyboardBar(
            video: _video,
            onClose: () => setState(() => _keyboardOpen = false),
          ),
        if (streamingThis)
          Material(
            color: RiftColors.sidebar,
            child: SafeArea(
              top: false,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  if (d.platform == 'android') IconButton(tooltip: 'Back', icon: const AppIcon(AppIcons.arrowLeft), onPressed: () => _button('back')),
                  IconButton(tooltip: 'Home', icon: const AppIcon(AppIcons.circle), onPressed: () => _button('home')),
                  IconButton(tooltip: 'App switcher', icon: const AppIcon(AppIcons.layers), onPressed: () => _button('appSwitch')),
                  IconButton(tooltip: 'Rotate', icon: const AppIcon(AppIcons.smartphoneRotate), onPressed: () => _button('rotate')),
                  IconButton(
                    tooltip: _keyboardOpen ? 'Hide keyboard' : 'Direct keyboard',
                    icon: AppIcon(_keyboardOpen ? AppIcons.keyboard : AppIcons.keyboard, color: _keyboardOpen ? RiftColors.accentText : null),
                    onPressed: _toggleKeyboard,
                  ),
                  IconButton(tooltip: 'Lock', icon: const AppIcon(AppIcons.lock), onPressed: () => _button('lock')),
                  IconButton(
                    tooltip: 'Full screen',
                    icon: const AppIcon(AppIcons.maximize),
                    onPressed: () => Navigator.of(context, rootNavigator: true).push(
                      MaterialPageRoute(
                        fullscreenDialog: true,
                        builder: (_) => FullscreenMirror(video: _video, platform: d.platform, onRefresh: _refreshVideo),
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

AppIconData _platformIcon(String p) => p == 'android' ? AppIcons.robot : AppIcons.smartphone;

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
            AppIcon(d == null ? AppIcons.monitorSmartphone : _platformIcon(d.platform), size: 22, color: RiftColors.textDim),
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
            const AppIcon(AppIcons.chevronsUpDown, size: 20, color: RiftColors.textDim),
          ],
        ),
      ),
    );
  }
}

/// Device picker. Shows the agent's short list (running devices, else the most recent per platform);
/// "Show all devices" fetches every simulator and emulator.
class _DeviceSheet extends StatefulWidget {
  const _DeviceSheet({required this.devices, required this.selected, required this.streamingId, required this.loadAll});
  final List<DeviceInfo> devices;
  final String? selected;
  final String? streamingId;
  final Future<List<DeviceInfo>> Function() loadAll;
  @override
  State<_DeviceSheet> createState() => _DeviceSheetState();
}

class _DeviceSheetState extends State<_DeviceSheet> {
  List<DeviceInfo>? _all;
  bool _showAll = false;
  bool _loading = false;
  String? _error;

  Future<void> _toggleAll(bool on) async {
    setState(() {
      _showAll = on;
      _error = null;
    });
    if (!on || _all != null) return;
    setState(() => _loading = true);
    try {
      final all = await widget.loadAll();
      if (mounted) setState(() => _all = all);
    } catch (e) {
      if (mounted) setState(() => _error = 'Couldn\'t load devices');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final selected = widget.selected, streamingId = widget.streamingId;
    final source = _showAll && _all != null ? _all! : widget.devices;
    // Running devices first, then by platform and name.
    final sorted = [...source]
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
              children: [
                for (final d in sorted)
                  ListTile(
                    leading: AppIcon(_platformIcon(d.platform), color: d.booted ? RiftColors.text : RiftColors.textDim),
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
                    trailing: d.id == selected ? const AppIcon(AppIcons.check, color: RiftColors.accentText) : null,
                    selected: d.id == selected,
                    selectedTileColor: RiftColors.accentSoft,
                    onTap: () => Navigator.pop(context, d),
                  ),
              ],
            ),
          ),
          const Divider(height: 1),
          if (!_showAll)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const AppIcon(AppIcons.info, size: 16, color: RiftColors.textDim),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Showing running devices, or your most recent one per platform. Turn on "Show all devices" to pick any '
                      'simulator or emulator; anything you start on your ${Host.word} shows up here too.',
                      style: const TextStyle(fontSize: 12.5, color: RiftColors.textDim, height: 1.35),
                    ),
                  ),
                ],
              ),
            ),
          SafeArea(
            top: false,
            child: SwitchListTile(
              dense: true,
              contentPadding: const EdgeInsets.symmetric(horizontal: 20),
              title: const Text('Show all devices'),
              subtitle: _error != null ? Text(_error!, style: const TextStyle(color: RiftColors.error)) : null,
              secondary: _loading ? const _Spinner(RiftColors.textDim) : null,
              value: _showAll,
              onChanged: _loading ? null : _toggleAll,
            ),
          ),
        ],
      ),
    );
  }
}

class _Spinner extends StatelessWidget {
  const _Spinner(this.color);
  final Color color;
  @override
  Widget build(BuildContext context) => SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 1.8, color: color));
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
              const AppIcon(AppIcons.monitorSmartphone, size: 48, color: RiftColors.textDim),
              const SizedBox(height: 12),
              Text(
                'No ${Host.iosSim ? 'simulators or emulators' : 'emulators'} found on your ${Host.word}.',
                textAlign: TextAlign.center,
                style: const TextStyle(color: RiftColors.textDim),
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
              child: AppIcon(_platformIcon(d.platform), size: 40, color: RiftColors.textDim),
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
              icon: booting ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : AppIcon(d.booted ? AppIcons.cast : AppIcons.power),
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
