import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../../core/app_icons.dart';
import '../../core/biometrics.dart';
import '../../core/host.dart';
import '../../core/pip.dart';
import '../../core/providers.dart';
import '../../core/rpc_client.dart';
import '../../core/speech.dart';
import '../../core/storage.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import '../chat/chat_controller.dart' show modeLabel, permissionModes;
import '../chat/composer.dart' show modeDescription, modeIcon;
import '../onboarding/role_screen.dart';
import 'notifications_sheet.dart';
import 'pip_style_sheet.dart';
import 'plan_card.dart';
import 'settings_widgets.dart';
import 'voice_sheet.dart';

/// The agent's default for `maxTurns`.
const _defaultTurns = 200;

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});
  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  /// The installed build's version (pubspec `version`), not a hardcoded string.
  final _package = PackageInfo.fromPlatform();
  bool _faceId = false;

  /// Changes on their way to the computer, shown right away and dropped once it answers.
  final _pending = <String, dynamic>{};

  @override
  void initState() {
    super.initState();
    Prefs.faceIdLock().then((v) => mounted ? setState(() => _faceId = v == true) : null);
  }

  Future<void> _set(String key, Object value) async {
    setState(() => _pending[key] = value);
    try {
      await ref.read(settingsProvider.notifier).set({key: value});
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      // A newer change to the same setting is still on its way.
      if (mounted && _pending[key] == value) setState(() => _pending.remove(key));
    }
  }

  Future<void> _pick<T extends Object>(String key, {required String title, String? description, required T? current, required List<SheetOption<T>> options}) async {
    final v = await pickOption<T>(context, title: title, description: description, current: current, options: options);
    if (v != null && v != current && mounted) await _set(key, v);
  }

  Future<void> _setLock(bool v) async {
    // Turning it on proves it works first, so nobody locks themselves out.
    if (v && !await Biometrics.authenticate()) return;
    await Prefs.setFaceIdLock(v);
    if (mounted) setState(() => _faceId = v);
  }

  Future<void> _unpair() async {
    final ok = await confirm(
      context,
      'Unpair this $phoneWord?',
      'You will need to scan a new QR code from the ${Host.word}. To also revoke it there run: rift revoke <id>.',
      ok: 'Unpair',
      destructive: true,
    );
    if (!ok) return;
    await ref.read(pairingProvider.notifier).unpair();
    if (mounted) context.go('/pair');
  }

  @override
  Widget build(BuildContext context) {
    final s = {...ref.watch(settingsProvider), ..._pending};
    final conn = ref.watch(connStateProvider);
    final online = conn == ConnState.connected;
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: Column(children: [
        const ConnectionBanner(),
        Expanded(
          child: ListView(
            padding: EdgeInsets.only(bottom: 24 + MediaQuery.paddingOf(context).bottom),
            children: [
              const PlanCard(),
              _claude(s, online),
              _preview(s, online),
              _chat(),
              _notifications(s, online),
              SettingsGroup(title: 'Security', children: [
                SettingsSwitch(
                  icon: Platform.isIOS ? AppIcons.scanFace : AppIcons.lock,
                  title: Biometrics.settingLabel,
                  subtitle: 'Ask for ${Biometrics.lockName} when you open Rift. It can run code on your ${Host.word}.',
                  value: _faceId,
                  onChanged: _setLock,
                ),
              ]),
              _computer(conn),
              Padding(
                padding: const EdgeInsets.only(top: 24),
                child: FutureBuilder(
                  future: _package,
                  builder: (context, snap) => Text(
                    'Rift ${snap.data?.version ?? '…'} · agent ${ref.watch(clientProvider)?.hello['agentVersion'] ?? '?'}',
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 12, color: RiftColors.textDim),
                  ),
                ),
              ),
            ],
          ),
        ),
      ]),
    );
  }

  Widget _claude(Map<String, dynamic> s, bool online) {
    final mode = s['permissionMode'] as String? ?? 'default';
    final turns = s['maxTurns'];
    return SettingsGroup(title: 'Claude', note: 'These apply to new chats.', children: [
      SettingsRow(
        icon: modeIcon(mode),
        title: 'Permissions',
        value: modeLabel(mode),
        enabled: online,
        onTap: () => _pick<String>(
          'permissionMode',
          title: 'Permissions',
          description: 'What Claude may do without asking you first.',
          current: mode,
          options: [for (final m in permissionModes) (value: m, icon: modeIcon(m), title: modeLabel(m), subtitle: modeDescription(m))],
        ),
      ),
      if (turns is int)
        SettingsRow(
          icon: AppIcons.sync,
          title: 'Turn limit',
          value: '$turns',
          enabled: online,
          onTap: () => _pick<int>(
            'maxTurns',
            title: 'Turn limit',
            description: 'How many steps Claude may take on one prompt before it pauses and asks you to continue.',
            current: turns,
            options: [
              for (final n in {50, 100, _defaultTurns, 500, 1000, turns}.toList()..sort()) (value: n, icon: null, title: '$n', subtitle: n == _defaultTurns ? 'Default' : ''),
            ],
          ),
        ),
      SettingsSwitch(
        icon: AppIcons.multiAgent,
        title: 'Subagents',
        subtitle: 'Split work across helper agents. Uses more quota.',
        value: s['subagents'] == true,
        enabled: online,
        onChanged: (v) => _set('subagents', v),
      ),
    ]);
  }

  Widget _preview(Map<String, dynamic> s, bool online) {
    final picked = s['previewMode'];
    final mode = previewModes.where((m) => m.value == picked).firstOrNull ?? previewModes.first;
    return SettingsGroup(title: 'Preview', children: [
      if (s.containsKey('previewMode'))
        SettingsRow(
          icon: mode.icon,
          title: 'I build',
          value: mode.title,
          enabled: online,
          onTap: () => _pick<String>(
            'previewMode',
            title: 'What do you build?',
            description: 'Rift sets up the preview tab for it.',
            current: mode.value,
            options: [for (final m in previewModes) (value: m.value, icon: m.icon, title: m.title, subtitle: m.subtitle)],
          ),
        ),
      SettingsSwitch(
        icon: AppIcons.bolt,
        title: 'Auto hot reload',
        subtitle: 'Reload the running app after Claude edits Dart files. Uses no quota.',
        value: s['autoHotReload'] == true,
        enabled: online,
        onChanged: (v) => _set('autoHotReload', v),
      ),
    ]);
  }

  /// Kept on the phone, so these work offline too.
  Widget _chat() => ListenableBuilder(
        listenable: Listenable.merge([PipService.instance, SpeechService.instance]),
        builder: (context, _) {
          final pip = PipService.instance, sp = SpeechService.instance;
          return SettingsGroup(title: 'Chat', children: [
            if (pip.supported)
              SettingsSwitch(
                icon: AppIcons.message,
                title: 'Floating chat window',
                subtitle: 'Follow Claude in a small window when you leave Rift while it works.${_faceId ? ' It shows the chat without unlocking; opening Rift still asks.' : ''}',
                value: pip.enabled,
                onChanged: pip.setEnabled,
              ),
            if (pip.supported && pip.enabled)
              SettingsRow(
                icon: AppIcons.sliders,
                title: 'Window style',
                value: pip.minimal ? 'Minimal' : 'Detailed',
                onTap: () async {
                  final v = await pickPipStyle(context, minimal: pip.minimal);
                  if (v != null) await pip.setMinimal(v);
                },
              ),
            SettingsSwitch(
              icon: AppIcons.volume,
              title: 'Read replies aloud',
              subtitle: 'Skips code and commands. Uses the voice on your $phoneWord, no quota.',
              value: sp.enabled,
              onChanged: sp.setEnabled,
            ),
            if (sp.enabled) ...[
              SettingsRow(
                icon: AppIcons.sliders,
                title: 'Voice',
                value: sp.voice?['name'] ?? 'Phone voice',
                onTap: () => showModalBottomSheet<void>(context: context, isScrollControlled: true, useSafeArea: true, builder: (_) => const VoiceSheet()),
              ),
              _SpeedRow(sp),
            ],
          ]);
        },
      );

  Widget _notifications(Map<String, dynamic> s, bool online) {
    final on = s['notifications'] == true;
    final topic = s['ntfyTopic'] as String?;
    final server = s['ntfyServer'] as String? ?? 'https://ntfy.sh';
    return SettingsGroup(title: 'Notifications', children: [
      SettingsSwitch(
        icon: on ? AppIcons.bell : AppIcons.bellOff,
        title: 'Push notifications',
        subtitle: 'When Claude needs you, finishes, or runs low on quota.',
        value: on,
        enabled: online,
        onChanged: (v) => _set('notifications', v),
      ),
      if (on && topic != null)
        SettingsRow(
          icon: AppIcons.smartphone,
          title: 'Set up on this $phoneWord',
          subtitle: 'Get the ntfy app, subscribe and send a test',
          onTap: () => showModalBottomSheet<void>(
            context: context,
            isScrollControlled: true,
            useSafeArea: true,
            builder: (_) => NotificationsSheet(server: server, topic: topic),
          ),
        ),
    ]);
  }

  Widget _computer(ConnState conn) {
    final host = ref.watch(pairingProvider).value?.host ?? '';
    final (color, label) = switch (conn) {
      ConnState.connected => (RiftColors.added, 'Online'),
      ConnState.connecting => (RiftColors.warning, 'Connecting'),
      _ => (RiftColors.error, 'Offline'),
    };
    return SettingsGroup(title: 'Your ${Host.word}', children: [
      SettingsRow(
        icon: Host.os == 'darwin' || Host.os == 'win32' ? AppIcons.laptop : AppIcons.desktopComputer,
        title: Host.name.isNotEmpty ? Host.name : (host.isEmpty ? 'Paired ${Host.word}' : host.split('.').first),
        subtitle: host,
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          Container(width: 7, height: 7, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
          const SizedBox(width: 6),
          Text(label, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: color)),
        ]),
      ),
      SettingsRow(icon: AppIcons.linkOff, title: 'Unpair this $phoneWord', destructive: true, onTap: _unpair),
    ]);
  }
}

class _SpeedRow extends StatelessWidget {
  const _SpeedRow(this.sp);
  final SpeechService sp;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(color: RiftColors.accentText.withValues(alpha: 0.13), borderRadius: BorderRadius.circular(10)),
            child: const Center(child: AppIcon(AppIcons.gauge, size: 19, color: RiftColors.accentText)),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(children: [
                const Expanded(child: Text('Speed', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w500))),
                Text(_label(sp.rate), style: const TextStyle(fontSize: 14, color: RiftColors.textDim)),
              ]),
              Slider(
                value: sp.rate,
                min: SpeechService.minRate,
                max: SpeechService.maxRate,
                divisions: 8,
                padding: const EdgeInsets.symmetric(vertical: 12),
                semanticFormatterCallback: _label,
                onChanged: sp.setRate,
                onChangeEnd: (_) => unawaited(sampleVoice(sp)),
              ),
            ]),
          ),
        ]),
      );

  static String _label(double rate) {
    final d = rate - SpeechService.defaultRate;
    return d.abs() < 0.01 ? 'Normal' : d < 0 ? 'Slower' : 'Faster';
  }
}
