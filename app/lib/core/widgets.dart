import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'errors.dart';
import 'models.dart';
import 'providers.dart';
import 'rpc_client.dart';
import 'theme.dart';
import 'host.dart';
import 'app_icons.dart';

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
      text: s == ConnState.connecting ? 'Connecting to your ${Host.word}…' : (client?.lastError ?? "Can't reach your ${Host.word} — retrying. $setupHint"),
      action: s == ConnState.offline ? TextButton(onPressed: () => client?.reconnectNow(), child: const Text('Retry')) : null,
      busy: s == ConnState.connecting,
    );
  }
}

/// Quota banner (5-hour vs weekly, warning vs reached) with a live countdown; dismissible per window.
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

  Widget _closable(String key, Color color, String title, String detail, {double? progress}) {
    if (_dismissed == key) return const SizedBox.shrink();
    return _Strip(
      color: color,
      text: title,
      detail: detail,
      progress: progress,
      action: IconButton(
        visualDensity: VisualDensity.compact,
        tooltip: 'Dismiss',
        icon: const AppIcon(AppIcons.close, size: 18),
        onPressed: () => setState(() => _dismissed = key),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final q = ref.watch(quotaProvider);
    final windows = ref.watch(usageProvider)?.windows ?? const <UsageWindow>[];
    if (q.status == 'exhausted') {
      final name = limitName(q.limitType);
      final title = q.reason == 'extra_usage' ? 'Plan limit used up — Rift stopped before paid extra usage' : '${capitalize(name)} reached — prompting paused';
      final when = resetText(q).replaceFirst(' · ', '');
      return _closable('stop:${q.limitType}:${q.resetsAt}', RiftColors.error.withValues(alpha: 0.3), title,
          '${when.isEmpty ? 'Resumes when the limit resets' : capitalize(when)}. Previews and devices keep working.');
    }
    // Warn for whichever window is running low: the agent's warning, else any window at 80 %+.
    UsageWindow? low;
    for (final w in windows) {
      if ((w.key == 'five_hour' || isWeekly(w.key)) && w.usedPercent >= 80 && (low == null || w.usedPercent > low.usedPercent)) low = w;
    }
    final type = q.status == 'warning' && q.limitType != null ? q.limitType : low?.key;
    if (type == null) return const SizedBox.shrink();
    final w = windows.where((w) => w.key == type).firstOrNull;
    final used = w?.usedPercent ?? q.utilization?.round();
    final resetsAt = w?.resetsAt ?? q.resetsAt;
    final when = resetText(QuotaState(status: 'warning', resetsAt: resetsAt)).replaceFirst(' · ', '');
    final name = limitName(type);
    final tip = isWeekly(type)
        ? 'The weekly limit is shared by Claude apps and Claude Code, so plan bigger tasks around it.'
        : "Shorter, focused prompts stretch what's left.";
    return _closable(
      'warn:$type:$resetsAt',
      RiftColors.warning.withValues(alpha: 0.22),
      used != null ? '$used% of your $name used' : 'Your $name is running low',
      '${when.isEmpty ? '' : '${capitalize(when)}. '}$tip',
      progress: used == null ? null : used / 100,
    );
  }
}

String resetText(QuotaState q) {
  if (q.resetsAt == null) return '';
  final at = DateTime.fromMillisecondsSinceEpoch(q.resetsAt!);
  final left = at.difference(DateTime.now());
  if (left.isNegative) return ' · resetting…';
  final hm = '${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}';
  const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  final when = DateUtils.isSameDay(at, DateTime.now()) ? hm : '${days[at.weekday - 1]} $hm';
  final dur = left.inDays > 0
      ? '${left.inDays}d ${left.inHours % 24}h'
      : left.inHours > 0
          ? '${left.inHours}h ${left.inMinutes % 60}m'
          : '${left.inMinutes}m';
  return ' · resets $when (in $dur)';
}

class _Strip extends StatelessWidget {
  const _Strip({required this.color, required this.text, this.detail, this.progress, this.action, this.busy = false});
  final Color color;
  final String text;
  final String? detail;
  final double? progress;
  final Widget? action;
  final bool busy;
  @override
  Widget build(BuildContext context) => Material(
        color: color,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Row(children: [
            if (busy) const Padding(padding: EdgeInsets.only(right: 8), child: SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 2))),
            Expanded(
              child: detail == null
                  ? Text(text, style: const TextStyle(fontSize: 12.5))
                  : Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                      Text(text, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                      const SizedBox(height: 2),
                      Text(detail!, style: const TextStyle(fontSize: 12, color: RiftColors.textDim)),
                      if (progress != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(2),
                            child: LinearProgressIndicator(value: progress!.clamp(0, 1), minHeight: 3, color: RiftColors.warning, backgroundColor: RiftColors.border),
                          ),
                        ),
                    ]),
            ),
            ?action,
          ]),
        ),
      );
}

void showError(BuildContext context, Object e) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(friendlyError(e))));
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
