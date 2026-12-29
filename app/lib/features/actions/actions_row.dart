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
          const Expanded(child: Text('Actions', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: RiftColors.textDim, letterSpacing: 0.3))),
          TextButton(
            onPressed: () => context.push('/actions'),
            child: Text(drafts > 0 ? '$drafts to review' : 'All', style: TextStyle(color: drafts > 0 ? RiftColors.warning : RiftColors.accentText)),
          ),
        ]),
      ),
      SizedBox(
        // Room for the icon and a two-line name, at the user's text size.
        height: 54 + MediaQuery.textScalerOf(context).scale(12.5) * 1.2 * 2,
        child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 16), children: [
          for (final a in pinned) ActionTile(action: a, live: state.live, enabled: online),
          _Tile(icon: AppIcons.plus, label: 'New', onTap: online ? () => context.push('/actions?new=1') : null),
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
    return _Tile(
      icon: actionIcon(a.icon),
      label: label,
      busy: a.running && !a.stepped,
      corner: a.stepped && live.volume != null ? '${live.volume}%' : null,
      on: on,
      status: failed ? RiftColors.error : (a.kind != 'control' && a.run?.state == 'done' ? RiftColors.added : null),
      semantics: failed ? '${a.name}, failed' : (label != a.name ? '${a.name}, $label' : a.stepped && live.volume != null ? '${a.name}, ${a.live(live)!.label}' : a.name),
      onTap: !enabled ? null : () => (a.running && !a.stepped) || failed ? showActionSheet(context, a.id!) : runAction(context, ref, a),
      onLongPress: enabled ? () => showActionSheet(context, a.id!) : null,
    );
  }
}

class _Tile extends StatelessWidget {
  const _Tile({required this.icon, required this.label, required this.onTap, this.onLongPress, this.busy = false, this.on = false, this.corner, this.status, this.semantics});
  final AppIconData icon;
  final String label;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final bool busy;
  final bool on;

  /// A few characters next to the icon, like the volume.
  final String? corner;
  final Color? status;
  final String? semantics;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(right: 10),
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
                  decoration: BoxDecoration(borderRadius: BorderRadius.circular(16), border: Border.all(color: busy || on ? RiftColors.accent.withValues(alpha: 0.6) : RiftColors.border)),
                  child: Stack(clipBehavior: Clip.none, children: [
                    Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      SizedBox(
                        height: 28,
                        child: Center(child: busy ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)) : AppIcon(icon, size: 24, color: RiftColors.accentText)),
                      ),
                      const SizedBox(height: 5),
                      Flexible(child: Text(label, maxLines: 2, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center, style: const TextStyle(fontSize: 12.5, height: 1.2, fontWeight: FontWeight.w500))),
                    ]),
                    if (corner != null && status == null) Positioned(top: -4, right: -3, child: Text(corner!, textScaler: TextScaler.noScaling, style: const TextStyle(fontSize: 9.5, color: RiftColors.textDim))),
                    if (status != null && !busy) Positioned(top: 0, right: 0, child: AppIcon(AppIcons.dot, size: 8, color: status)),
                  ]),
                ),
              ),
            ),
          ),
        ),
      );
}
