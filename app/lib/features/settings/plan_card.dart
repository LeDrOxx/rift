import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/app_icons.dart';
import '../../core/errors.dart';
import '../../core/host.dart';
import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/rpc_client.dart';
import '../../core/theme.dart';
import '../chat/usage_gauge.dart';

/// The Claude account on the computer and how much of the plan is left. Opens the full usage sheet.
class PlanCard extends ConsumerStatefulWidget {
  const PlanCard({super.key});
  @override
  ConsumerState<PlanCard> createState() => _PlanCardState();
}

class _PlanCardState extends ConsumerState<PlanCard> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    Future.microtask(() => ref.read(usageProvider.notifier).refresh());
    _tick = Timer.periodic(const Duration(seconds: 30), (_) => mounted ? setState(() {}) : null);
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final connected = ref.watch(connStateProvider) == ConnState.connected;
    final account = (ref.watch(clientProvider)?.hello['account'] as Map?) ?? const {};
    final quota = ref.watch(quotaProvider);
    final u = ref.watch(usageProvider);
    final ok = account['ok'] == true;
    final error = account['error'] as String?;
    final plan = account['subscriptionType'] as String?;
    final email = account['email'] as String?;
    final windows = u != null && u.available ? _shown(u) : const <UsageWindow>[];
    final (tipIcon, tipColor, tip) = switch (u?.extraUsageEnabled) {
      true => (AppIcons.alert, RiftColors.warning, 'Extra usage is on. Rift still stops when your plan runs out, but other Claude apps could spend credits.'),
      false => (AppIcons.circleCheck, RiftColors.added, 'Extra usage is off, so nothing is charged beyond your plan.'),
      null => (AppIcons.info, RiftColors.textDim, 'Keep "extra usage" off in claude.ai settings to never pay beyond your plan. Rift also stops when it sees it start.'),
    };

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Material(
        type: MaterialType.transparency,
        child: Ink(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: RiftColors.border),
            gradient: const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [Color(0xFF26263A), Color(0xFF1C1C22)]),
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(18),
            onTap: () => showModalBottomSheet<void>(context: context, isScrollControlled: true, builder: (_) => const UsageSheet()),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Row(children: [
                  Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(color: RiftColors.accentSoft, borderRadius: BorderRadius.circular(12)),
                    child: const Center(child: AppIcon(AppIcons.aiSparkle, size: 24, color: RiftColors.accentText)),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(plan == null || plan.isEmpty ? 'Claude' : 'Claude ${capitalize(plan)}', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                      const SizedBox(height: 1),
                      Text(
                        ok
                            ? (email ?? 'Signed in on your ${Host.word}')
                            : error ?? (connected ? 'Checking your account…' : "Can't check while your ${Host.word} is offline"),
                        style: TextStyle(fontSize: 13, height: 1.3, color: !ok && error != null ? RiftColors.error : RiftColors.textDim),
                      ),
                    ]),
                  ),
                  const SizedBox(width: 8),
                  const AppIcon(AppIcons.chevronRight, size: 18, color: RiftColors.textDim),
                ]),
                if (quota.exhausted)
                  Container(
                    margin: const EdgeInsets.only(top: 14),
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                    decoration: BoxDecoration(color: RiftColors.error.withValues(alpha: 0.16), borderRadius: BorderRadius.circular(10)),
                    child: Text(
                      ['Limit reached, prompting is paused', if (quota.resetsAt != null) resetIn(quota.resetsAt)].join(' · '),
                      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                    ),
                  ),
                for (final w in windows) _Window(w),
                if (ok) ...[
                  const SizedBox(height: 16),
                  Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    AppIcon(tipIcon, size: 16, color: tipColor),
                    const SizedBox(width: 8),
                    Expanded(child: Text(tip, style: const TextStyle(fontSize: 12, height: 1.35, color: RiftColors.textDim))),
                  ]),
                ],
              ]),
            ),
          ),
        ),
      ),
    );
  }

  /// The 5-hour and weekly windows, plus any other that would stop you sooner.
  static List<UsageWindow> _shown(UsageSnapshot u) {
    // No five_hour entry means no session window is open: nothing used yet.
    final session = u.windows.where((w) => w.key == 'five_hour').firstOrNull ?? UsageWindow(key: 'five_hour', label: 'Session (5-hour)', usedPercent: 0);
    final weekly = u.windows.where((w) => w.key == 'seven_day').firstOrNull;
    final tightest = u.tightest;
    return [session, ?weekly, if (tightest != null && tightest.key != 'five_hour' && tightest.key != 'seven_day') tightest];
  }
}

class _Window extends StatelessWidget {
  const _Window(this.w);
  final UsageWindow w;
  @override
  Widget build(BuildContext context) {
    final color = usageColor(w.usedPercent);
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text(w.label, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500))),
          const SizedBox(width: 8),
          Text('${w.leftPercent}% left', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: color, fontFeatures: const [FontFeature.tabularFigures()])),
        ]),
        const SizedBox(height: 7),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(value: w.usedPercent.clamp(0, 100) / 100, minHeight: 6, color: color, backgroundColor: RiftColors.border),
        ),
        if (w.resetsAt != null)
          Padding(
            padding: const EdgeInsets.only(top: 5),
            child: Text(capitalize(resetIn(w.resetsAt)), style: const TextStyle(fontSize: 12, color: RiftColors.textDim)),
          ),
      ]),
    );
  }
}
