import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'models.dart';
import 'providers.dart';
import 'rpc_client.dart';
import 'theme.dart';
import 'host.dart';

/// Offline / reconnecting strip shown at the top of every screen.
class ConnectionBanner extends ConsumerWidget {
  const ConnectionBanner({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(connStateProvider);
    final client = ref.watch(clientProvider);
    if (s == ConnState.connected || s == ConnState.idle) return const SizedBox.shrink();
    if (s == ConnState.unpaired) {
      return _Strip(
        color: RiftColors.error,
        text: 'This $phoneWord is no longer paired with the ${Host.word}.',
        action: TextButton(onPressed: () => ref.read(pairingProvider.notifier).unpair(), child: const Text('Pair again')),
      );
    }
    return _Strip(
      color: RiftColors.panel,
      text: s == ConnState.connecting ? 'Connecting to your ${Host.word}…' : (client?.lastError ?? 'Offline — retrying…'),
      action: s == ConnState.offline ? TextButton(onPressed: () => client?.reconnectNow(), child: const Text('Retry')) : null,
      busy: s == ConnState.connecting,
    );
  }
}

/// "Quota reached · resets 15:00" banner with a live countdown.
class QuotaBanner extends ConsumerStatefulWidget {
  const QuotaBanner({super.key});
  @override
  ConsumerState<QuotaBanner> createState() => _QuotaBannerState();
}

class _QuotaBannerState extends ConsumerState<QuotaBanner> {
  Timer? _tick;
  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 30), (_) => mounted ? setState(() {}) : null);
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  /// The window the user closed the banner for (by its reset time); it comes back for the next one.
  static String? _dismissed;

  Widget _closable(String key, Color color, String text) {
    if (_dismissed == key) return const SizedBox.shrink();
    return _Strip(
      color: color,
      text: text,
      action: IconButton(
        visualDensity: VisualDensity.compact,
        tooltip: 'Dismiss',
        icon: const Icon(Icons.close, size: 18),
        onPressed: () => setState(() => _dismissed = key),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final q = ref.watch(quotaProvider);
    if (q.status == 'ok') return const SizedBox.shrink();
    if (q.status == 'warning') {
      // Only the 5-hour session window warns here; the weekly one is in the usage gauge.
      final w = ref.watch(usageProvider)?.windows.where((w) => w.key == 'five_hour').firstOrNull;
      final fiveHour = q.limitType == 'five_hour' || (w != null && w.usedPercent >= 80);
      if (!fiveHour) return const SizedBox.shrink();
      final used = w?.usedPercent ?? (q.limitType == 'five_hour' ? q.utilization?.round() : null);
      final resetsAt = w?.resetsAt ?? (q.limitType == 'five_hour' ? q.resetsAt : null);
      return _closable(
        'warn:$resetsAt',
        RiftColors.warning.withValues(alpha: 0.25),
        '5-hour limit running low${used != null ? ' · $used% used' : ''}${resetText(QuotaState(status: 'warning', resetsAt: resetsAt))}',
      );
    }
    final why = q.reason == 'extra_usage' ? 'Plan quota used up — stopped before extra paid usage' : 'Claude quota reached — prompting paused';
    return _closable('stop:${q.resetsAt}', RiftColors.error.withValues(alpha: 0.3), '$why${resetText(q)}');
  }
}

String resetText(QuotaState q) {
  if (q.resetsAt == null) return '';
  final at = DateTime.fromMillisecondsSinceEpoch(q.resetsAt!);
  final left = at.difference(DateTime.now());
  if (left.isNegative) return ' · resetting…';
  final hm = '${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}';
  final dur = left.inHours > 0 ? '${left.inHours}h ${left.inMinutes % 60}m' : '${left.inMinutes}m';
  return ' · resets $hm (in $dur)';
}

class _Strip extends StatelessWidget {
  const _Strip({required this.color, required this.text, this.action, this.busy = false});
  final Color color;
  final String text;
  final Widget? action;
  final bool busy;
  @override
  Widget build(BuildContext context) => Material(
        color: color,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Row(children: [
            if (busy) const Padding(padding: EdgeInsets.only(right: 8), child: SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 2))),
            Expanded(child: Text(text, style: const TextStyle(fontSize: 12.5))),
            ?action,
          ]),
        ),
      );
}

void showError(BuildContext context, Object e) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e is RpcException ? e.message : e.toString())));
}

Future<bool> confirm(BuildContext context, String title, String body, {String ok = 'OK', bool destructive = false}) async {
  final r = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(title),
      content: Text(body),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
        FilledButton(
          style: destructive ? FilledButton.styleFrom(backgroundColor: RiftColors.error) : null,
          onPressed: () => Navigator.pop(c, true),
          child: Text(ok),
        ),
      ],
    ),
  );
  return r ?? false;
}

class SectionHeader extends StatelessWidget {
  const SectionHeader(this.text, {super.key, this.trailing});
  final String text;
  final Widget? trailing;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 20, 8, 6),
        child: Row(children: [
          Text(text.toUpperCase(), style: const TextStyle(fontSize: 11, letterSpacing: 1.1, color: RiftColors.textDim, fontWeight: FontWeight.w600)),
          const Spacer(),
          ?trailing,
        ]),
      );
}
