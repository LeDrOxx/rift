import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/providers.dart';
import '../../core/storage.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});
  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  bool _faceId = true;

  void _err(Object e) {
    if (mounted) showError(context, e);
  }

  @override
  void initState() {
    super.initState();
    Prefs.faceIdLock().then((v) => setState(() => _faceId = v));
  }

  Future<void> _set(Map<String, dynamic> patch) => ref.read(settingsProvider.notifier).set(patch).catchError(_err);

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(settingsProvider);
    final client = ref.watch(clientProvider);
    final account = (client?.hello['account'] as Map?) ?? const {};
    final quota = ref.watch(quotaProvider);
    final topic = s['ntfyTopic'] as String?;
    final server = (s['ntfyServer'] as String?) ?? 'https://ntfy.sh';
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(children: [
        const SectionHeader('Claude account (on your Mac)'),
        ListTile(
          leading: Icon(account['ok'] == true ? Icons.verified_outlined : Icons.error_outline, color: account['ok'] == true ? RiftColors.added : RiftColors.error),
          title: Text(account['subscriptionType'] != null ? 'Claude ${account['subscriptionType']}' : 'Unknown'),
          subtitle: Text(account['ok'] == true ? '${account['email'] ?? ''} · subscription login, no API key' : '${account['error'] ?? 'Checking…'}', style: const TextStyle(fontSize: 12)),
        ),
        ListTile(
          leading: const Icon(Icons.speed),
          title: Text(switch (quota.status) { 'exhausted' => 'Quota reached', 'warning' => 'Quota running low', _ => 'Quota OK' }),
          subtitle: Text(resetText(quota).replaceFirst(' · ', ''), style: const TextStyle(fontSize: 12)),
        ),
        const ListTile(
          dense: true,
          leading: Icon(Icons.info_outline, size: 18),
          title: Text('To never pay beyond your plan, keep "extra usage" off in claude.ai settings. Rift also stops when it sees extra usage start.', style: TextStyle(fontSize: 12, color: RiftColors.textDim)),
        ),
        const SectionHeader('Claude behaviour'),
        ListTile(
          title: const Text('Permission mode'),
          subtitle: const Text('Ask = approve each tool from the phone', style: TextStyle(fontSize: 12)),
          trailing: DropdownButton<String>(
            value: (s['permissionMode'] as String?) ?? 'default',
            underline: const SizedBox(),
            items: const [
              DropdownMenuItem(value: 'default', child: Text('Ask')),
              DropdownMenuItem(value: 'acceptEdits', child: Text('Auto-accept edits')),
              DropdownMenuItem(value: 'plan', child: Text('Plan first')),
            ],
            onChanged: (v) => _set({'permissionMode': v}),
          ),
        ),
        SwitchListTile(
          title: const Text('Auto hot reload'),
          subtitle: const Text('Reload the running app after Claude edits .dart files (no quota used)', style: TextStyle(fontSize: 12)),
          value: s['autoHotReload'] == true,
          onChanged: (v) => _set({'autoHotReload': v}),
        ),
        const SectionHeader('Notifications'),
        SwitchListTile(
          title: const Text('Push notifications'),
          subtitle: const Text('Approvals, finished turns, quota. Generic text only.', style: TextStyle(fontSize: 12)),
          value: s['notifications'] == true,
          onChanged: (v) => _set({'notifications': v}),
        ),
        if (topic != null) ...[
          ListTile(
            title: const Text('ntfy topic'),
            subtitle: Text(topic, style: const TextStyle(fontFamily: monoFont, fontSize: 12)),
            trailing: IconButton(
              icon: const Icon(Icons.copy, size: 18),
              onPressed: () {
                Clipboard.setData(ClipboardData(text: topic));
                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Topic copied')));
              },
            ),
          ),
          ListTile(
            leading: const Icon(Icons.notifications_active_outlined),
            title: const Text('Subscribe in the ntfy app'),
            subtitle: const Text('Install ntfy from the App Store, then tap here', style: TextStyle(fontSize: 12)),
            onTap: () => launchUrl(Uri.parse('ntfy://${Uri.parse(server).host}/$topic'), mode: LaunchMode.externalApplication).catchError((_) => launchUrl(Uri.parse('https://apps.apple.com/app/ntfy/id1625396347'))),
          ),
        ],
        const SectionHeader('Security'),
        SwitchListTile(
          title: const Text('Face ID lock'),
          subtitle: const Text('Rift can run code on your Mac', style: TextStyle(fontSize: 12)),
          value: _faceId,
          onChanged: (v) async {
            await Prefs.setFaceIdLock(v);
            setState(() => _faceId = v);
          },
        ),
        ListTile(
          leading: const Icon(Icons.link_off, color: RiftColors.error),
          title: const Text('Unpair this iPhone', style: TextStyle(color: RiftColors.error)),
          subtitle: Text(ref.watch(pairingProvider).value?.host ?? '', style: const TextStyle(fontSize: 12)),
          onTap: () async {
            if (!await confirm(context, 'Unpair?', 'You will need to scan a new QR code from the Mac. To also revoke it on the Mac run: rift revoke <id>.', ok: 'Unpair', destructive: true)) return;
            await ref.read(pairingProvider.notifier).unpair();
            if (context.mounted) context.go('/pair');
          },
        ),
        const SizedBox(height: 24),
        Center(child: Text('Rift app 0.1.0 · agent ${client?.hello['agentVersion'] ?? '?'}', style: const TextStyle(fontSize: 12, color: RiftColors.textDim))),
        const SizedBox(height: 24),
      ]),
    );
  }
}
