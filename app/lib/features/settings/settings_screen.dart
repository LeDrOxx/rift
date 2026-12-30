import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/biometrics.dart';
import '../../core/pip.dart';
import '../../core/providers.dart';
import '../../core/speech.dart';
import '../../core/storage.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import '../chat/usage_gauge.dart';
import '../onboarding/role_screen.dart';
import '../../core/host.dart';
import '../../core/app_icons.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});
  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  bool _faceId = false;
  Timer? _tick;
  bool _testingNotif = false;

  void _err(Object e) {
    if (mounted) showError(context, e);
  }

  Future<void> _sendTestNotification(String server, String topic) async {
    setState(() => _testingNotif = true);
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final uri = Uri.parse('${server.replaceAll(RegExp(r'/+$'), '')}/$topic');
      final req = await client.postUrl(uri);
      req.headers.set('Title', 'Rift Test');
      req.headers.set('Priority', '4');
      req.headers.set('Tags', 'bell');
      req.add(utf8.encode('Test notification from Rift! Push notifications are working.'));
      final res = await req.close().timeout(const Duration(seconds: 15));
      if (!mounted) return;
      if (res.statusCode >= 200 && res.statusCode < 300) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Test notification sent! Check your notifications.')));
      } else {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('ntfy returned HTTP ${res.statusCode}')));
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Failed to send: $e')));
    } finally {
      client.close(force: true);
      if (mounted) setState(() => _testingNotif = false);
    }
  }

  @override
  void initState() {
    super.initState();
    Prefs.faceIdLock().then((v) => mounted ? setState(() => _faceId = v == true) : null);
    Future.microtask(() => ref.read(usageProvider.notifier).refresh());
    _tick = Timer.periodic(const Duration(seconds: 30), (_) => mounted ? setState(() {}) : null);
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  Future<void> _set(Map<String, dynamic> patch) => ref.read(settingsProvider.notifier).set(patch).catchError(_err);

  /// Lists the phone's voices for its language; the first entry follows the Accessibility setting.
  Future<void> _pickVoice(BuildContext context, SpeechService sp) async {
    final voices = await sp.voices();
    if (!context.mounted) return;
    final current = sp.voice?['name'];
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.6,
        builder: (ctx, scroll) => ListView(
          controller: scroll,
          children: [
            ListTile(
              title: const Text('Phone voice'),
              subtitle: Text(Platform.isIOS ? 'The voice set in Accessibility > Spoken Content' : "The system text-to-speech voice", style: const TextStyle(fontSize: 12)),
              trailing: current == null ? const AppIcon(AppIcons.check) : null,
              onTap: () => _chooseVoice(ctx, sp, null),
            ),
            const Divider(height: 1),
            for (final v in voices)
              ListTile(
                title: Text(v['name']!),
                subtitle: Text([v['locale'], if ((v['quality'] ?? '') != '' && v['quality'] != 'default') v['quality']].join(' · '), style: const TextStyle(fontSize: 12)),
                trailing: v['name'] == current ? const AppIcon(AppIcons.check) : null,
                onTap: () => _chooseVoice(ctx, sp, v),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _chooseVoice(BuildContext ctx, SpeechService sp, Map<String, String>? v) async {
    Navigator.pop(ctx);
    await sp.setVoice(v);
    final was = sp.enabled;
    if (was) sp.say('This is how replies will sound.');
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(settingsProvider);
    final client = ref.watch(clientProvider);
    final account = (client?.hello['account'] as Map?) ?? const {};
    final quota = ref.watch(quotaProvider);
    final u = ref.watch(usageProvider);
    final w = u?.tightest;
    final topic = s['ntfyTopic'] as String?;
    final server = (s['ntfyServer'] as String?) ?? 'https://ntfy.sh';
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        children: [
          SectionHeader('Claude account (on your ${Host.word})'),
          ListTile(
            leading: AppIcon(account['ok'] == true ? AppIcons.badgeCheck : AppIcons.alertCircle, color: account['ok'] == true ? RiftColors.added : RiftColors.error),
            title: Text(account['subscriptionType'] != null ? 'Claude ${account['subscriptionType']}' : 'Unknown'),
            subtitle: Text(account['ok'] == true ? '${account['email'] ?? ''} · subscription login, no API key' : '${account['error'] ?? 'Checking…'}', style: const TextStyle(fontSize: 12)),
          ),
          ListTile(
            leading: AppIcon(AppIcons.gauge, color: w != null ? usageColor(quota.exhausted ? 100 : w.usedPercent) : null),
            title: Text(switch (quota.status) {
              'exhausted' => 'Quota reached',
              'warning' => 'Quota running low${w != null ? ' (${w.leftPercent}% left)' : ''}',
              _ => w != null ? 'Quota: ${w.leftPercent}% left' : 'Quota OK',
            }),
            subtitle: Text(
              w != null ? '${w.label} · ${w.usedPercent}% used${w.resetsAt != null ? ' · ${resetIn(w.resetsAt)}' : ''}' : resetText(quota).replaceFirst(' · ', ''),
              style: const TextStyle(fontSize: 12),
            ),
            trailing: const AppIcon(AppIcons.chevronRight, size: 20, color: RiftColors.textDim),
            onTap: () => showModalBottomSheet(context: context, backgroundColor: RiftColors.sidebar, isScrollControlled: true, builder: (_) => const UsageSheet()),
          ),
          const ListTile(
            dense: true,
            leading: AppIcon(AppIcons.info, size: 18),
            title: Text(
              'To never pay beyond your plan, keep "extra usage" off in claude.ai settings. Rift also stops when it sees extra usage start.',
              style: TextStyle(fontSize: 12, color: RiftColors.textDim),
            ),
          ),
          if (s.containsKey('previewMode')) ...[
            const SectionHeader('Preview'),
            ListTile(
              title: const Text('I build'),
              subtitle: Text(previewModes.where((m) => m.value == ref.watch(previewModeProvider)).first.subtitle, style: const TextStyle(fontSize: 12)),
              trailing: DropdownButton<String>(
                value: ref.watch(previewModeProvider),
                underline: const SizedBox(),
                items: [for (final m in previewModes) DropdownMenuItem(value: m.value, child: Text(m.title))],
                onChanged: (v) => _set({'previewMode': v}),
              ),
            ),
          ],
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
                DropdownMenuItem(value: 'auto', child: Text('Auto (safety check)')),
                DropdownMenuItem(value: 'plan', child: Text('Plan first')),
              ],
              onChanged: (v) => _set({'permissionMode': v}),
            ),
          ),
          if (s['maxTurns'] is int)
            ListTile(
              title: const Text('Turn limit per prompt'),
              subtitle: const Text('How many steps Claude may take before it pauses and asks you to continue. Applies to new chats', style: TextStyle(fontSize: 12)),
              trailing: DropdownButton<int>(
                value: s['maxTurns'] as int,
                underline: const SizedBox(),
                items: [
                  for (final n in {50, 100, 200, 500, 1000, s['maxTurns'] as int}.toList()..sort()) DropdownMenuItem(value: n, child: Text('$n')),
                ],
                onChanged: (v) => _set({'maxTurns': v}),
              ),
            ),
          SwitchListTile(
            title: const Text('Auto hot reload'),
            subtitle: const Text('Reload the running app after Claude edits .dart files (no quota used)', style: TextStyle(fontSize: 12)),
            value: s['autoHotReload'] == true,
            onChanged: (v) => _set({'autoHotReload': v}),
          ),
          SwitchListTile(
            title: const Text('Allow subagents'),
            subtitle: const Text('Claude can split work across helper agents. Uses more quota. Applies to new chats.', style: TextStyle(fontSize: 12)),
            value: s['subagents'] == true,
            onChanged: (v) => _set({'subagents': v}),
          ),
          ListenableBuilder(
            listenable: PipService.instance,
            builder: (context, _) {
              final pip = PipService.instance;
              if (!pip.supported) return const SizedBox.shrink();
              return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                const SectionHeader('Chat'),
                SwitchListTile(
                  title: const Text('Floating chat window'),
                  subtitle: Text(
                    'Follow Claude in a small window when you leave Rift while it works.${_faceId ? ' With ${Biometrics.lockName} on, it only shows the status.' : ''}',
                    style: const TextStyle(fontSize: 12),
                  ),
                  value: pip.enabled,
                  onChanged: pip.setEnabled,
                ),
              ]);
            },
          ),
          const SectionHeader('Voice'),
          ListenableBuilder(
            listenable: SpeechService.instance,
            builder: (context, _) {
              final sp = SpeechService.instance;
              return Column(
                children: [
                  SwitchListTile(
                    title: const Text('Read replies aloud'),
                    subtitle: const Text("Speaks Claude's progress messages in the open chat. Commands and code stay silent. On-device voice, no quota used.", style: TextStyle(fontSize: 12)),
                    value: sp.enabled,
                    onChanged: sp.setEnabled,
                  ),
                  if (sp.enabled)
                    ListTile(
                      title: const Text('Voice'),
                      subtitle: Text(sp.voice?['name'] ?? 'Phone voice (Accessibility settings)', style: const TextStyle(fontSize: 12)),
                      trailing: const AppIcon(AppIcons.chevronRight),
                      onTap: () => _pickVoice(context, sp),
                    ),
                  if (sp.enabled)
                    ListTile(
                      title: const Text('Speed'),
                      subtitle: Slider(
                        value: sp.rate,
                        min: SpeechService.minRate,
                        max: SpeechService.maxRate,
                        divisions: 8,
                        onChanged: sp.setRate,
                        onChangeEnd: (_) => sp.say('This is how replies will sound.'),
                      ),
                    ),
                ],
              );
            },
          ),
          const SectionHeader('Notifications'),
          SwitchListTile(
            title: const Text('Push notifications'),
            subtitle: const Text('Approvals, finished turns, quota. Generic text only.', style: TextStyle(fontSize: 12)),
            value: s['notifications'] == true,
            onChanged: (v) => _set({'notifications': v}),
          ),
          if (topic != null) ...[
            Container(
              margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: RiftColors.sidebar,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: RiftColors.border),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const AppIcon(AppIcons.info, size: 20, color: RiftColors.accentText),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('Subscribe in ntfy to receive pushes', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                        const SizedBox(height: 3),
                        const Text(
                          'Free Apple signing cannot receive APNs pushes directly. Install the free ntfy app and subscribe to your private topic.',
                          style: TextStyle(fontSize: 12, color: RiftColors.textDim),
                        ),
                        const SizedBox(height: 8),
                        InkWell(
                          onTap: () => launchUrl(
                            Uri.parse('ntfy://${Uri.parse(server).host}/$topic'),
                            mode: LaunchMode.externalApplication,
                          ).catchError((_) => launchUrl(Uri.parse('https://apps.apple.com/app/ntfy/id1625396347'))),
                          borderRadius: BorderRadius.circular(4),
                          child: const Padding(
                            padding: EdgeInsets.symmetric(vertical: 2),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  'Subscribe in ntfy app',
                                  style: TextStyle(fontSize: 12, color: RiftColors.accentText, fontWeight: FontWeight.w600),
                                ),
                                SizedBox(width: 4),
                                AppIcon(AppIcons.externalLink, size: 14, color: RiftColors.accentText),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            ListTile(
              title: const Text('ntfy topic'),
              subtitle: Text(topic, style: const TextStyle(fontFamily: monoFont, fontSize: 12)),
              trailing: IconButton(
                icon: const AppIcon(AppIcons.copy, size: 18),
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: topic));
                  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Topic copied')));
                },
              ),
            ),
            ListTile(
              leading: const AppIcon(AppIcons.bellRing),
              title: const Text('Test notifications'),
              subtitle: const Text('Send a test push to your phone via ntfy', style: TextStyle(fontSize: 12)),
              trailing: _testingNotif ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const AppIcon(AppIcons.send, size: 20, color: RiftColors.textDim),
              onTap: _testingNotif ? null : () => _sendTestNotification(server, topic),
            ),
          ],
          const SectionHeader('Security'),
          SwitchListTile(
            title: Text(Biometrics.settingLabel),
            subtitle: Text('Ask for ${Biometrics.lockName} when you open Rift. It can run code on your ${Host.word}', style: const TextStyle(fontSize: 12)),
            value: _faceId,
            onChanged: (v) async {
              // Turning it on proves it works first, so nobody locks themselves out.
              if (v && !await Biometrics.authenticate()) return;
              await Prefs.setFaceIdLock(v);
              if (mounted) setState(() => _faceId = v);
            },
          ),
          ListTile(
            leading: const AppIcon(AppIcons.linkOff, color: RiftColors.error),
            title: Text('Unpair this $phoneWord', style: const TextStyle(color: RiftColors.error)),
            subtitle: Text(ref.watch(pairingProvider).value?.host ?? '', style: const TextStyle(fontSize: 12)),
            onTap: () async {
              if (!await confirm(context, 'Unpair?', 'You will need to scan a new QR code from the ${Host.word}. To also revoke it there run: rift revoke <id>.', ok: 'Unpair', destructive: true)) {
                return;
              }
              await ref.read(pairingProvider.notifier).unpair();
              if (context.mounted) context.go('/pair');
            },
          ),
          const SizedBox(height: 24),
          Center(
            // The installed build's version (pubspec `version`), not a hardcoded string.
            child: FutureBuilder<PackageInfo>(
              future: PackageInfo.fromPlatform(),
              builder: (context, snap) => Text('Rift app ${snap.data?.version ?? '…'} · agent ${client?.hello['agentVersion'] ?? '?'}', style: const TextStyle(fontSize: 12, color: RiftColors.textDim)),
            ),
          ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}
