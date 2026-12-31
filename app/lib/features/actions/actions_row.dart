import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/app_icons.dart';
import '../../core/host.dart';
import '../../core/providers.dart';
import '../../core/rpc_client.dart';
import '../../core/theme.dart';
import 'action_sheet.dart';
import 'actions_model.dart';

/// Home: the pinned actions as one-tap tiles. Hidden when the agent doesn't have actions.
class ActionsRow extends ConsumerWidget {
  const ActionsRow({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final online = ref.watch(connStateProvider) == ConnState.connected;
    final state = ref.watch(actionsProvider);
    final all = state.actions;
    if (all == null || !Host.supports('actions')) return const SizedBox.shrink();
    final pinned = all.where((a) => a.pinned && !a.draft).toList();
    final drafts = all.where((a) => a.draft).length;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 14, 8, 0),
        child: Row(children: [
          Expanded(child: Text('Run on your ${Host.word}', style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: RiftColors.textDim, letterSpacing: 0.3))),
          TextButton(
            onPressed: () => context.push('/actions'),
            child: Text(drafts > 0 ? '$drafts to review' : 'All', style: TextStyle(color: drafts > 0 ? RiftColors.warning : RiftColors.accentText)),
          ),
        ]),
      ),
      SizedBox(
        height: ActionTileView.height(context),
        child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 16), children: [
          for (final a in pinned) ActionTile(action: a, live: state.live, enabled: online),
          ActionTileView(icon: AppIcons.plus, label: 'New', onTap: online ? () => context.push('/actions?new=1') : null),
        ]),
      ),
    ]);
  }
}

class ActionTile extends ConsumerWidget {
  const ActionTile({super.key, required this.action, required this.live, required this.enabled});
  final RiftAction action;
  final ControlState live;
  final bool enabled;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final a = action;
    final failed = a.run?.state == 'failed';
    // A control shows what the computer is doing now, not that it once worked.
    final on = enabled && a.live(live)?.on == true;
    final label = on && a.control != 'volume' ? a.live(live)!.label : a.name;
    return ActionTileView(
      icon: actionIcon(a.icon),
      label: label,
      // Controls with a state of their own show that instead of a check mark.
      mark: RunMark(run: a.stepped && a.running ? null : a.run, celebrate: a.live(live) == null),
      corner: a.stepped && live.volume != null && !failed ? '${live.volume}%' : null,
      on: on,
      semantics: failed ? '${a.name}, failed' : a.running && !a.stepped ? '${a.name}, running' : (label != a.name ? '${a.name}, $label' : a.stepped && live.volume != null ? '${a.name}, ${a.live(live)!.label}' : a.name),
      onTap: !enabled ? null : () => (a.running && !a.stepped) || failed ? showActionSheet(context, a.id!) : runAction(context, ref, a),
      onLongPress: enabled ? () => showActionSheet(context, a.id!) : null,
    );
  }
}

/// How an action looks on Home.
class ActionTileView extends StatelessWidget {
  const ActionTileView({super.key, required this.icon, required this.label, required this.onTap, this.onLongPress, this.on = false, this.corner, this.mark, this.semantics, this.margin = const EdgeInsets.only(right: 10)});
  final AppIconData icon;
  final String label;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final bool on;

  /// A few characters next to the icon, like the volume.
  final String? corner;

  /// How the last run went ([RunMark]), in the corner.
  final Widget? mark;
  final String? semantics;
  final EdgeInsets margin;

  /// Room for the icon and a two-line name, at the user's text size.
  static double height(BuildContext context) => 54 + MediaQuery.textScalerOf(context).scale(12.5) * 1.2 * 2;

  @override
  Widget build(BuildContext context) => Padding(
        padding: margin,
        child: Semantics(
          button: true,
          label: semantics ?? label,
          excludeSemantics: true,
          child: Opacity(
            opacity: onTap == null ? 0.5 : 1,
            child: Material(
              color: on ? RiftColors.accentSoft : RiftColors.sidebar,
              borderRadius: BorderRadius.circular(16),
              child: InkWell(
                borderRadius: BorderRadius.circular(16),
                onTap: onTap,
                onLongPress: onLongPress,
                child: Container(
                  width: 88,
                  padding: const EdgeInsets.fromLTRB(8, 10, 8, 8),
                  decoration: BoxDecoration(borderRadius: BorderRadius.circular(16), border: Border.all(color: on ? RiftColors.accent.withValues(alpha: 0.6) : RiftColors.border)),
                  child: Stack(clipBehavior: Clip.none, children: [
                    Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      SizedBox(
                        height: 28,
                        child: Center(child: AppIcon(icon, size: 24, color: RiftColors.accentText)),
                      ),
                      const SizedBox(height: 5),
                      Flexible(child: Text(label, maxLines: 2, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center, style: const TextStyle(fontSize: 12.5, height: 1.2, fontWeight: FontWeight.w500))),
                    ]),
                    if (corner != null) Positioned(top: -4, right: -3, child: Text(corner!, textScaler: TextScaler.noScaling, style: const TextStyle(fontSize: 9.5, color: RiftColors.textDim))),
                    if (mark != null) Positioned(top: -4, right: -4, child: mark!),
                  ]),
                ),
              ),
            ),
          ),
        ),
      );
}

/// A green dot while an action runs (yellow when it waits for an answer), a check mark for a moment once it worked, and a red dot that
/// stays when it failed or lacks a permission.
class RunMark extends StatefulWidget {
  const RunMark({super.key, required this.run, this.celebrate = true});
  final ActionRun? run;

  /// Whether to show the check mark.
  final bool celebrate;
  @override
  State<RunMark> createState() => _RunMarkState();
}

class _RunMarkState extends State<RunMark> with SingleTickerProviderStateMixin {
  late final _pulse = AnimationController(vsync: this, duration: const Duration(milliseconds: 900));
  Timer? _done;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _animate();
  }

  @override
  void didUpdateWidget(RunMark old) {
    super.didUpdateWidget(old);
    final now = widget.run, was = old.run;
    if (now?.state != 'done') {
      _done?.cancel();
      _done = null;
    } else if (widget.celebrate && was != null && (was.state == 'running' || was.startedAt != now!.startedAt)) {
      _done?.cancel();
      _done = Timer(const Duration(seconds: 2), () => setState(() => _done = null));
    }
    _animate();
  }

  void _animate() {
    if (widget.run?.state != 'running' || MediaQuery.disableAnimationsOf(context)) {
      _pulse.stop();
      _pulse.value = 1;
    } else if (!_pulse.isAnimating) {
      _pulse.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _done?.cancel();
    _pulse.dispose();
    super.dispose();
  }

  Widget _dot(Color c) => Container(width: 8, height: 8, margin: const EdgeInsets.all(4), decoration: BoxDecoration(shape: BoxShape.circle, color: c));

  @override
  Widget build(BuildContext context) => switch (widget.run?.state) {
        'running' when widget.run!.waiting => _dot(RiftColors.warning),
        'running' || 'done' when widget.run!.warning != null => _dot(RiftColors.error),
        'running' => FadeTransition(opacity: _pulse.drive(Tween(begin: 0.3, end: 1)), child: _dot(RiftColors.added)),
        'failed' => _dot(RiftColors.error),
        _ when _done != null => const AppIcon(AppIcons.check, size: 16, color: RiftColors.added),
        _ => const SizedBox.shrink(),
      };
}
