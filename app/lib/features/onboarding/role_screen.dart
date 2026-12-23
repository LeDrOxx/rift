import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/providers.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import '../../core/app_icons.dart';

/// The preview modes, shared by onboarding and Settings.
const previewModes = <({String value, AppIconData icon, String title, String subtitle})>[
  (value: 'mobile', icon: AppIcons.smartphone, title: 'Mobile apps', subtitle: 'Flutter on an Android emulator or the iOS Simulator'),
  (value: 'web', icon: AppIcons.globe, title: 'Web apps', subtitle: 'Frontend and backend, previewed in Chrome on your computer'),
  (value: 'both', icon: AppIcons.monitorSmartphone, title: 'Both', subtitle: 'Switch between devices and the browser in the preview tab'),
];

/// Shown once after pairing: decides what the preview tab looks like. Changeable in Settings.
class RoleScreen extends ConsumerStatefulWidget {
  const RoleScreen({super.key});
  @override
  ConsumerState<RoleScreen> createState() => _RoleScreenState();
}

class _RoleScreenState extends ConsumerState<RoleScreen> {
  String? _picked;
  bool _saving = false;

  Future<void> _save() async {
    final mode = _picked;
    if (mode == null) return;
    setState(() => _saving = true);
    try {
      await ref.read(settingsProvider.notifier).set({'previewMode': mode});
      if (mounted) context.go('/home');
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 32, 20, 16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Text('What do you build?', style: TextStyle(fontSize: 26, fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            const Text('Rift sets up the preview tab for it. You can change this later in Settings.', style: TextStyle(color: RiftColors.textDim)),
            const SizedBox(height: 24),
            for (final m in previewModes) ...[
              _ModeCard(
                icon: m.icon,
                title: m.title,
                subtitle: m.subtitle,
                selected: _picked == m.value,
                onTap: () => setState(() => _picked = m.value),
              ),
              const SizedBox(height: 12),
            ],
            const Spacer(),
            FilledButton(
              onPressed: _picked == null || _saving ? null : _save,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: _saving ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Text('Continue'),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

class _ModeCard extends StatelessWidget {
  const _ModeCard({required this.icon, required this.title, required this.subtitle, required this.selected, required this.onTap});
  final AppIconData icon;
  final String title;
  final String subtitle;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? RiftColors.accentText.withValues(alpha: 0.12) : RiftColors.sidebar,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: selected ? RiftColors.accentText : RiftColors.border, width: selected ? 1.5 : 1),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(children: [
            AppIcon(icon, size: 30, color: selected ? RiftColors.accentText : RiftColors.textDim),
            const SizedBox(width: 16),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                const SizedBox(height: 2),
                Text(subtitle, style: const TextStyle(fontSize: 13, color: RiftColors.textDim)),
              ]),
            ),
            AppIcon(selected ? AppIcons.radioButtonChecked : AppIcons.radioButton, color: selected ? RiftColors.accentText : RiftColors.textDim),
          ]),
        ),
      ),
    );
  }
}
