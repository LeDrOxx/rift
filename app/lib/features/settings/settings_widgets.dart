import 'package:material_ui/material_ui.dart';

import '../../core/app_icons.dart';
import '../../core/theme.dart';

const _tile = 34.0, _gap = 12.0, _pad = 14.0;

/// A titled card of settings rows with hairlines between them, and an optional note below.
class SettingsGroup extends StatelessWidget {
  const SettingsGroup({super.key, required this.title, required this.children, this.note});
  final String title;
  final List<Widget> children;
  final String? note;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 24, 16, 0),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
            child: Semantics(
              header: true,
              child: Text(title, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: RiftColors.textDim, letterSpacing: 0.3)),
            ),
          ),
          Material(
            color: RiftColors.sidebar,
            clipBehavior: Clip.antiAlias,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: const BorderSide(color: RiftColors.border)),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              for (final (i, c) in children.indexed) ...[
                if (i > 0) const Divider(indent: _pad + _tile + _gap),
                c,
              ],
            ]),
          ),
          if (note != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
              child: Text(note!, style: const TextStyle(fontSize: 12, height: 1.35, color: RiftColors.textDim)),
            ),
        ]),
      );
}

/// One row: icon, title, an optional line below, and either a value with a chevron or [trailing].
class SettingsRow extends StatelessWidget {
  const SettingsRow({
    super.key, required this.icon, required this.title, this.subtitle, this.value, this.trailing, this.onTap, this.enabled = true, this.destructive = false,
  });
  final AppIconData icon;
  final String title;
  final String? subtitle;
  final String? value;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool enabled;
  final bool destructive;

  @override
  Widget build(BuildContext context) {
    final tint = destructive ? RiftColors.error : RiftColors.accentText;
    // With large text there's no room for the value beside the title: it goes below.
    final below = MediaQuery.textScalerOf(context).scale(15) > 20;
    final sub = below && value != null ? [value!, ?subtitle].join('\n') : subtitle;
    return Opacity(
      opacity: enabled ? 1 : 0.45,
      child: InkWell(
        onTap: enabled ? onTap : null,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 58),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: _pad, vertical: 10),
            child: Row(children: [
              Container(
                width: _tile,
                height: _tile,
                decoration: BoxDecoration(color: tint.withValues(alpha: 0.13), borderRadius: BorderRadius.circular(10)),
                child: Center(child: AppIcon(icon, size: 19, color: tint)),
              ),
              const SizedBox(width: _gap),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(title, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w500, color: destructive ? RiftColors.error : RiftColors.text)),
                  if (sub != null && sub.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(sub, style: const TextStyle(fontSize: 12.5, height: 1.3, color: RiftColors.textDim)),
                    ),
                ]),
              ),
              if (value != null && !below) ...[
                const SizedBox(width: 10),
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.4),
                  child: Text(value!, textAlign: TextAlign.end, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14, color: RiftColors.textDim)),
                ),
              ],
              if (trailing != null) ...[const SizedBox(width: 10), trailing!]
              else if (onTap != null && !destructive) ...[
                const SizedBox(width: 4),
                const AppIcon(AppIcons.chevronRight, size: 18, color: RiftColors.textDim),
              ],
            ]),
          ),
        ),
      ),
    );
  }
}

/// A row that toggles from anywhere on it.
class SettingsSwitch extends StatelessWidget {
  const SettingsSwitch({super.key, required this.icon, required this.title, this.subtitle, required this.value, required this.onChanged, this.enabled = true});
  final AppIconData icon;
  final String title;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;
  final bool enabled;

  @override
  Widget build(BuildContext context) => MergeSemantics(
        child: SettingsRow(
          icon: icon,
          title: title,
          subtitle: subtitle,
          enabled: enabled,
          onTap: () => onChanged(!value),
          trailing: Switch(value: value, onChanged: enabled ? onChanged : null),
        ),
      );
}
