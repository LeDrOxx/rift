import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/host.dart';
import '../../core/providers.dart';
import '../../core/rpc_client.dart';
import '../../core/theme.dart';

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

/// The computer at the top of the home screen: name, connection and live stats (battery, network,
/// CPU, temperature). Polls `system.stats` every 2 s while shown and connected.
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
    final osIcon = switch (Host.os) { 'darwin' => Icons.laptop_mac_rounded, 'win32' => Icons.laptop_windows_rounded, _ => Icons.computer_rounded };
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
            child: Icon(osIcon, color: RiftColors.accentText, size: 22),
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
          ? Icons.battery_charging_full_rounded
          : pct > 80
          ? Icons.battery_full_rounded
          : pct > 50
          ? Icons.battery_5_bar_rounded
          : pct > 20
          ? Icons.battery_3_bar_rounded
          : Icons.battery_alert_rounded;
      final mins = (b['minutesLeft'] as num?)?.toInt();
      tiles.add(_Stat(icon: icon, color: pct <= 20 && !charging ? RiftColors.error : RiftColors.added, value: '$pct%', label: charging ? 'Charging' : (b['plugged'] == true ? 'Plugged in' : (mins != null ? '${mins ~/ 60}h ${mins % 60}m left' : 'Battery'))));
    } else if (s != null) {
      tiles.add(const _Stat(icon: Icons.power_rounded, color: RiftColors.added, value: 'AC', label: 'Power'));
    }
    if (s?.rxBps != null) {
      tiles.add(_Stat(icon: Icons.south_rounded, color: RiftColors.accentText, value: _rate(s!.rxBps!), label: 'Down'));
      tiles.add(_Stat(icon: Icons.north_rounded, color: RiftColors.accentText, value: _rate(s.txBps ?? 0), label: 'Up'));
    }
    if (s?.cpu != null) tiles.add(_Stat(icon: Icons.memory_rounded, color: RiftColors.secondary, value: '${s!.cpu!.round()}%', label: 'CPU'));
    if (s?.tempC != null || s?.thermal != null) {
      final color = switch (s!.thermal) { 'serious' || 'critical' => RiftColors.error, 'fair' => RiftColors.warning, _ => RiftColors.added };
      final word = switch (s.thermal) { 'fair' => 'Warm', 'serious' => 'Hot', 'critical' => 'Critical', _ => 'Normal' };
      tiles.add(_Stat(icon: Icons.thermostat_rounded, color: color, value: s.tempC != null ? '${s.tempC!.round()}°C' : word, label: s.tempC != null ? 'Temp · $word' : 'Thermal'));
    }
    if (tiles.isEmpty) {
      return const SizedBox(height: 44, child: Align(alignment: Alignment.centerLeft, child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))));
    }
    return Wrap(spacing: 8, runSpacing: 8, children: tiles);
  }
}

class _Stat extends StatelessWidget {
  const _Stat({required this.icon, required this.color, required this.value, required this.label});
  final IconData icon;
  final Color color;
  final String value;
  final String label;
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.18), borderRadius: BorderRadius.circular(12)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 16, color: color),
          const SizedBox(width: 6),
          Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text(value, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, fontFeatures: [FontFeature.tabularFigures()])),
            Text(label, style: const TextStyle(fontSize: 10.5, color: RiftColors.textDim)),
          ]),
        ]),
      );
}
