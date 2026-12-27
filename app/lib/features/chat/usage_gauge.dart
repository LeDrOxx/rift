import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/skeleton.dart';
import '../../core/theme.dart';
import '../../core/app_icons.dart';

Color usageColor(int usedPercent) => usedPercent >= 90
    ? RiftColors.error
    : usedPercent >= 70
        ? RiftColors.warning
        : RiftColors.added;

String resetIn(int? resetsAt) {
  if (resetsAt == null) return '';
  final at = DateTime.fromMillisecondsSinceEpoch(resetsAt);
  final left = at.difference(DateTime.now());
  if (left.isNegative) return 'resetting…';
  final hm = '${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}';
  final sameDay = DateUtils.isSameDay(at, DateTime.now());
  const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  final when = sameDay ? hm : '${days[at.weekday - 1]} $hm';
  final dur = left.inDays > 0
      ? '${left.inDays}d ${left.inHours % 24}h'
      : left.inHours > 0
          ? '${left.inHours}h ${left.inMinutes % 60}m'
          : '${left.inMinutes}m';
  return 'resets in $dur ($when)';
}

String resetRemaining(int? resetsAt) {
  if (resetsAt == null) return '5-hour';
  final at = DateTime.fromMillisecondsSinceEpoch(resetsAt);
  final left = at.difference(DateTime.now());
  if (left.isNegative) return 'resetting…';
  if (left.inDays > 0) return '${left.inDays}d ${left.inHours % 24}h';
  if (left.inHours > 0) return '${left.inHours}h ${left.inMinutes % 60}m';
  if (left.inMinutes > 0) return '${left.inMinutes}m';
  return '< 1m';
}

/// Compact "% left" ring for the chat app bar. Shows the 5-hour session window; tap for all windows.
class UsageGauge extends ConsumerStatefulWidget {
  const UsageGauge({super.key});

  @override
  ConsumerState<UsageGauge> createState() => _UsageGaugeState();
}

class _UsageGaugeState extends ConsumerState<UsageGauge> {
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

  @override
  Widget build(BuildContext context) {
    final u = ref.watch(usageProvider);
    final quota = ref.watch(quotaProvider);
    // Always preview the 5-hour session window; weekly and others live in the details sheet.
    // No five_hour entry means no active session window, i.e. nothing used yet.
    final w = u?.windows.where((w) => w.key == 'five_hour').firstOrNull ?? UsageWindow(key: 'five_hour', label: 'Session (5-hour)', usedPercent: 0);
    if (u == null || !u.available) {
      return IconButton(tooltip: 'Plan usage', icon: const AppIcon(AppIcons.gauge, color: RiftColors.textDim), onPressed: () => _open(context));
    }
    final used = quota.exhausted ? 100 : w.usedPercent;
    final color = usageColor(used);
    return InkWell(
      borderRadius: BorderRadius.circular(18),
      onTap: () => _open(context),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(value: used / 100, strokeWidth: 3, color: color, backgroundColor: RiftColors.border),
          ),
          const SizedBox(width: 6),
          Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${100 - used}% left', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: color)),
            Text(w.key == 'five_hour' ? resetRemaining(w.resetsAt) : w.key == 'seven_day' ? 'weekly' : w.label, style: const TextStyle(fontSize: 9.5, color: RiftColors.textDim)),
          ]),
        ]),
      ),
    );
  }

  void _open(BuildContext context) {
    showModalBottomSheet(context: context, backgroundColor: RiftColors.sidebar, isScrollControlled: true, builder: (_) => const UsageSheet());
  }
}

class UsageSheet extends ConsumerStatefulWidget {
  const UsageSheet({super.key});
  @override
  ConsumerState<UsageSheet> createState() => _UsageSheetState();
}

class _UsageSheetState extends ConsumerState<UsageSheet> {
  bool _refreshing = false;
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _refresh();
    _tick = Timer.periodic(const Duration(seconds: 30), (_) => mounted ? setState(() {}) : null);
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    setState(() => _refreshing = true);
    await ref.read(usageProvider.notifier).refresh(force: true);
    if (mounted) setState(() => _refreshing = false);
  }

  @override
  Widget build(BuildContext context) {
    final u = ref.watch(usageProvider);
    final quota = ref.watch(quotaProvider);
    final updated = u == null ? null : DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(u.fetchedAt));
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Text('Plan usage${u?.subscription != null ? ' · Claude ${_cap(u!.subscription!)}' : ''}', style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
            const Spacer(),
            _refreshing
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : IconButton(icon: const AppIcon(AppIcons.refresh, size: 20), onPressed: _refresh, tooltip: 'Refresh'),
          ]),
          if (quota.exhausted)
            Container(
              margin: const EdgeInsets.only(top: 4, bottom: 8),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: RiftColors.error.withValues(alpha: 0.2), borderRadius: BorderRadius.circular(8)),
              child: const Text('Limit reached — prompting is paused until the reset below.', style: TextStyle(fontSize: 13)),
            ),
          if (u == null)
            const SkeletonList(rows: 3, rowHeight: 66, subtitle: true, inset: 0)
          else if (!u.available)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Text(u.error ?? 'Usage isn’t available for this account.', style: const TextStyle(color: RiftColors.textDim)),
            )
          else ...[
            for (final w in u.windows) _WindowRow(w: w),
            const SizedBox(height: 8),
            Row(children: [
              AppIcon(u.extraUsageEnabled == true ? AppIcons.alert : AppIcons.circleCheck, size: 16, color: u.extraUsageEnabled == true ? RiftColors.warning : RiftColors.added),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  u.extraUsageEnabled == true
                      ? 'Extra usage is ON — Rift still stops when the plan runs out, but other Claude apps could spend credits.'
                      : 'Extra usage is off — nothing is charged beyond your plan.',
                  style: const TextStyle(fontSize: 12, color: RiftColors.textDim),
                ),
              ),
            ]),
          ],
          if (updated != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(
                u!.stale
                    ? 'Some numbers may be out of date — the last reading looked incomplete (network change?). Tap refresh to retry.'
                    : 'Updated ${updated.inMinutes < 1 ? 'just now' : '${updated.inMinutes}m ago'} · shared with Claude Code, VS Code and claude.ai',
                style: const TextStyle(fontSize: 11, color: RiftColors.textDim),
              ),
            ),
        ]),
      ),
    );
  }

  String _cap(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);
}

class _WindowRow extends StatelessWidget {
  const _WindowRow({required this.w});
  final UsageWindow w;
  @override
  Widget build(BuildContext context) {
    final color = usageColor(w.usedPercent);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text(w.label, style: const TextStyle(fontWeight: FontWeight.w500))),
          Text('${w.leftPercent}% left', style: TextStyle(color: color, fontWeight: FontWeight.w600)),
        ]),
        const SizedBox(height: 6),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(value: w.usedPercent / 100, minHeight: 8, color: color, backgroundColor: RiftColors.border),
        ),
        const SizedBox(height: 4),
        Text('${w.usedPercent}% used · ${resetIn(w.resetsAt)}', style: const TextStyle(fontSize: 12, color: RiftColors.textDim)),
      ]),
    );
  }
}
