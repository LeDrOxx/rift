import 'package:material_ui/material_ui.dart';

import '../../core/biometrics.dart';
import '../../core/host.dart';
import '../../core/storage.dart';
import '../../core/theme.dart';
import '../../core/app_icons.dart';

/// Asks once whether to lock Rift with Face ID (or fingerprint / screen lock on Android). Hidden
/// once answered, and never shown on a phone without a passcode or biometrics.
class BiometricLockCard extends StatefulWidget {
  const BiometricLockCard({super.key});
  @override
  State<BiometricLockCard> createState() => _BiometricLockCardState();
}

class _BiometricLockCardState extends State<BiometricLockCard> {
  bool _show = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _check();
  }

  Future<void> _check() async {
    if (await Prefs.faceIdLock() != null) return;
    if (!await Biometrics.available()) {
      await Prefs.setFaceIdLock(false);
      return;
    }
    if (mounted) setState(() => _show = true);
  }

  Future<void> _turnOn() async {
    setState(() => _busy = true);
    final ok = await Biometrics.authenticate();
    if (ok) await Prefs.setFaceIdLock(true);
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (ok) _show = false;
    });
    if (ok) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Rift now asks for ${Biometrics.lockName} after it has been away for a minute')));
  }

  Future<void> _notNow() async {
    await Prefs.setFaceIdLock(false);
    if (mounted) setState(() => _show = false);
  }

  @override
  Widget build(BuildContext context) {
    if (!_show) return const SizedBox.shrink();
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
      decoration: BoxDecoration(color: RiftColors.sidebar, borderRadius: BorderRadius.circular(16), border: Border.all(color: RiftColors.border)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const AppIcon(AppIcons.lock, color: RiftColors.accentText, size: 20),
          const SizedBox(width: 10),
          Expanded(child: Text('Lock Rift with ${Biometrics.lockName}?', style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15))),
        ]),
        const SizedBox(height: 4),
        Padding(
          padding: const EdgeInsets.only(left: 30),
          child: Text('Rift can run commands on your ${Host.word}. A lock keeps others with your phone out.', style: const TextStyle(fontSize: 12.5, color: RiftColors.textDim)),
        ),
        Row(mainAxisAlignment: MainAxisAlignment.end, children: [
          TextButton(onPressed: _busy ? null : _notNow, child: const Text('Not now')),
          const SizedBox(width: 4),
          FilledButton.tonal(onPressed: _busy ? null : _turnOn, child: Text(_busy ? 'Checking…' : 'Turn on')),
        ]),
      ]),
    );
  }
}
