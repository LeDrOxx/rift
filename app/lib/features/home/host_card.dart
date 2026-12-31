import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/host.dart';
import '../../core/providers.dart';
import '../../core/rpc_client.dart';
import '../../core/skeleton.dart';
import '../../core/theme.dart';
import '../../core/app_icons.dart';
import 'running_devices.dart';

/// A `system.stats` reply.
class HostStats {
  HostStats.fromJson(Map<String, dynamic> j)
      : battery = j['battery'] is Map ? Map<String, dynamic>.from(j['battery'] as Map) : null,
        rxBps = (j['net'] as Map?)?['rxBps'] as num?,
        txBps = (j['net'] as Map?)?['txBps'] as num?,
        cpu = j['cpu'] as num?,
        tempC = (j['temp'] as Map?)?['cpuC'] as num?,
        thermal = (j['temp'] as Map?)?['state'] as String?;
  final Map<String, dynamic>? battery;
  final num? rxBps;
  final num? txBps;
  final num? cpu;
  final num? tempC;
  final String? thermal;
}

String _rate(num bps) {
  if (bps >= 1024 * 1024) return '${(bps / 1024 / 1024).toStringAsFixed(1)} MB/s';
  if (bps >= 1024) return '${(bps / 1024).toStringAsFixed(0)} KB/s';
  return '${bps.round()} B/s';
}

enum TempTone { normal, warm, hot }

/// How warm the computer is. The degrees decide when they're known: macOS keeps calling itself
/// "nominal" well past 90°C, until it slows down.
(String, TempTone) tempLevel(num? celsius, String? thermal) {
  // Rounded like the number shown, so 75°C never reads "Normal".
  if (celsius?.round() case final c?) return c >= 85 ? ('Hot', TempTone.hot) : c >= 75 ? ('Warm', TempTone.warm) : ('Normal', TempTone.normal);
  return switch (thermal) {
    'fair' => ('Warm', TempTone.warm),
    'serious' => ('Hot', TempTone.hot),
    'critical' => ('Critical', TempTone.hot),
    _ => ('Normal', TempTone.normal),
  };
}

/// The computer at the top of the home screen: name, connection and live stats (battery, network,
/// CPU, temperature), then the devices running on it. Polls `system.stats` every 2 s while shown and connected.
class HostCard extends ConsumerStatefulWidget {
  const HostCard({super.key});
  @override
  ConsumerState<HostCard> createState() => _HostCardState();
}

class _HostCardState extends ConsumerState<HostCard> with WidgetsBindingObserver {
  Timer? _timer;
  HostStats? _stats;
  bool _foreground = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _timer = Timer.periodic(const Duration(seconds: 2), (_) => _poll());
    WidgetsBinding.instance.addPostFrameCallback((_) => _poll());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) => _foreground = s == AppLifecycleState.resumed;

  Future<void> _poll() async {
    final c = ref.read(clientProvider);
    // Only while this screen is the visible route (not under the chat or a project).
    final visible = mounted && (ModalRoute.of(context)?.isCurrent ?? true);
    if (c == null || !c.connected || !_foreground || !visible || !Host.supports('system-stats')) return;
    try {
      final r = await c.call('system.stats', const {}, const Duration(seconds: 8)) as Map;
      if (mounted) setState(() => _stats = HostStats.fromJson(Map<String, dynamic>.from(r)));
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final conn = ref.watch(connStateProvider);
    final client = ref.watch(clientProvider);
    final online = conn == ConnState.connected;
    final (pillColor, pillText) = switch (conn) {
      ConnState.connected => (RiftColors.added, 'Online'),
      ConnState.connecting => (RiftColors.warning, 'Connecting'),
      _ => (RiftColors.error, 'Offline'),
    };
    final name = Host.name.isNotEmpty ? Host.name : (ref.watch(pairingProvider).value?.host.split('.').first ?? 'Your ${Host.word}');
    final osIcon = switch (Host.os) { 'darwin' => AppIcons.laptop, 'win32' => AppIcons.laptop, _ => AppIcons.desktopComputer };
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: RiftColors.border),
        gradient: const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [Color(0xFF26263A), Color(0xFF1C1C22)]),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(color: RiftColors.accentSoft, borderRadius: BorderRadius.circular(12)),
            child: AppIcon(osIcon, color: RiftColors.accentText, size: 28),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
              Text('Your ${Host.word}', style: const TextStyle(fontSize: 12.5, color: RiftColors.textDim)),
            ]),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
            decoration: BoxDecoration(color: pillColor.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(20)),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Container(width: 7, height: 7, decoration: BoxDecoration(color: pillColor, shape: BoxShape.circle)),
              const SizedBox(width: 6),
              Text(pillText, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: pillColor)),
            ]),
          ),
        ]),
        const SizedBox(height: 14),
        if (!online)
          Row(children: [
            Expanded(
              child: Text(client?.lastError ?? "Can't reach your ${Host.word} right now.", maxLines: 3, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5, color: RiftColors.textDim)),
            ),
            const SizedBox(width: 8),
            TextButton(onPressed: conn == ConnState.connecting ? null : () => client?.reconnectNow(), child: const Text('Retry')),
          ])
        else if (Host.supports('system-stats'))
          _StatsRow(stats: _stats)
        else
          Text('Update Rift on your ${Host.word} to see battery and network here.', style: const TextStyle(fontSize: 12.5, color: RiftColors.textDim)),
        const RunningDevicesRow(),
      ]),
    );
  }
}

class _StatsRow extends StatelessWidget {
  const _StatsRow({required this.stats});
  final HostStats? stats;

  @override
  Widget build(BuildContext context) {
    final s = stats;
    final tiles = <Widget>[];
    final b = s?.battery;
    if (b != null) {
      final pct = (b['percent'] as num?)?.round() ?? 0;
      final charging = b['charging'] == true;
      final icon = charging
          ? AppIcons.batteryCharging
          : pct > 80
          ? AppIcons.batteryFull
          : pct > 50
          ? AppIcons.batteryFull
          : pct > 20
          ? AppIcons.batteryMedium
          : AppIcons.batteryLow;
      final mins = (b['minutesLeft'] as num?)?.toInt();
      tiles.add(_Stat(icon: icon, color: pct <= 20 && !charging ? RiftColors.error : RiftColors.added, value: '$pct%', label: charging ? 'Charging' : (b['plugged'] == true ? 'Plugged in' : (mins != null ? '${mins ~/ 60}h ${mins % 60}m left' : 'Battery'))));
    } else if (s != null) {
      tiles.add(const _Stat(icon: AppIcons.plug, color: RiftColors.added, value: 'AC', label: 'Power'));
    }
    if (s?.rxBps != null) {
      tiles.add(_Stat(icon: AppIcons.arrowDown, color: RiftColors.accentText, value: _rate(s!.rxBps!), label: 'Down'));
      tiles.add(_Stat(icon: AppIcons.arrowUp, color: RiftColors.accentText, value: _rate(s.txBps ?? 0), label: 'Up'));
    }
    if (s?.cpu != null) tiles.add(_Stat(icon: AppIcons.cpu, color: RiftColors.secondary, value: '${s!.cpu!.round()}%', label: 'CPU'));
    if (s?.tempC != null || s?.thermal != null) {
      final (word, tone) = tempLevel(s!.tempC, s.thermal);
      final color = switch (tone) { TempTone.normal => RiftColors.added, TempTone.warm => RiftColors.warning, TempTone.hot => RiftColors.error };
      // Warm and Hot color their word too; Normal stays quiet.
      final wordColor = tone == TempTone.normal ? null : color;
      tiles.add(s.tempC != null
          ? _Stat(icon: AppIcons.thermometer, color: color, value: '${s.tempC!.round()}°C', label: 'Temp · $word', labelColor: wordColor)
          : _Stat(icon: AppIcons.thermometer, color: color, value: word, label: 'Thermal', valueColor: wordColor));
    }
    if (tiles.isEmpty) {
      return const Skeleton(
        child: Wrap(spacing: 8, runSpacing: 8, children: [Bone(width: 92, height: 44, radius: 12), Bone(width: 84, height: 44, radius: 12), Bone(width: 76, height: 44, radius: 12)]),
      );
    }
    return Wrap(spacing: 8, runSpacing: 8, children: tiles);
  }
}

class _Stat extends StatelessWidget {
  const _Stat({required this.icon, required this.color, required this.value, required this.label, this.valueColor, this.labelColor});
  final AppIconData icon;
  final Color color;
  final Color? valueColor;
  final Color? labelColor;
  final String value;
  final String label;
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.18), borderRadius: BorderRadius.circular(12)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          AppIcon(icon, size: 16, color: color),
          const SizedBox(width: 6),
          Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text(value, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: valueColor, fontFeatures: const [FontFeature.tabularFigures()])),
            Text(label, style: TextStyle(fontSize: 10.5, color: labelColor ?? RiftColors.textDim)),
          ]),
        ]),
      );
}
