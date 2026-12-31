import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/app_icons.dart';
import '../../core/errors.dart';
import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/rpc_client.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';

/// Simulators and emulators running on the computer: asked for on connect, then kept current by
/// `devices.changed`. Empty while offline.
class RunningDevicesNotifier extends Notifier<List<DeviceInfo>> {
  @override
  List<DeviceInfo> build() {
    final c = ref.watch(clientProvider);
    if (c == null || ref.watch(connStateProvider) != ConnState.connected) return const [];
    var pushed = false; // an update that beat the first reply is newer than it
    final sub = c.events.where((e) => e.type == 'devices.changed').listen((e) {
      pushed = true;
      state = _running(e.data);
    });
    ref.onDispose(sub.cancel);
    unawaited(() async {
      try {
        final list = await c.call('devices.list');
        if (ref.mounted && !pushed) state = _running(list);
      } catch (_) {} // the next update fills it in
    }());
    return const [];
  }

  // The list also carries each platform's usual device when none runs.
  static List<DeviceInfo> _running(dynamic raw) => [
        for (final d in (raw as List?) ?? const [])
          if (DeviceInfo.fromJson(Map<String, dynamic>.from(d as Map)) case final info when info.booted) info,
      ];
}

final runningDevicesProvider = NotifierProvider<RunningDevicesNotifier, List<DeviceInfo>>(RunningDevicesNotifier.new);

/// The running devices in the computer's card; nothing at all when none runs.
class RunningDevicesRow extends ConsumerWidget {
  const RunningDevicesRow({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final devices = ref.watch(runningDevicesProvider);
    if (devices.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Semantics(
        button: true,
        child: Material(
          color: Colors.black.withValues(alpha: 0.18),
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => showRiftSheet<void>(context, builder: (_) => const _RunningDevicesSheet()),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                child: Row(children: [
                  const AppIcon(AppIcons.smartphone, size: 16, color: RiftColors.added),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(devices.map((d) => d.name).join(', '), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                      Text(devices.length == 1 ? 'Device running' : '${devices.length} devices running', style: const TextStyle(fontSize: 10.5, color: RiftColors.textDim)),
                    ]),
                  ),
                  const SizedBox(width: 8),
                  const AppIcon(AppIcons.chevronRight, size: 16, color: RiftColors.textDim),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Lists the running devices with a way to close them; goes away with the last one.
class _RunningDevicesSheet extends ConsumerStatefulWidget {
  const _RunningDevicesSheet();
  @override
  ConsumerState<_RunningDevicesSheet> createState() => _RunningDevicesSheetState();
}

class _RunningDevicesSheetState extends ConsumerState<_RunningDevicesSheet> {
  /// Asked to close and still listed.
  final _closing = <String>{};
  String? _error;

  Future<void> _close(List<DeviceInfo> devices) async {
    final c = ref.read(clientProvider);
    if (c == null) return;
    setState(() {
      _error = null;
      _closing.addAll(devices.map((d) => d.id));
    });
    await Future.wait(devices.map((d) async {
      try {
        await c.call('devices.shutdown', {'id': d.id});
        // An emulator takes a few seconds to quit; its row goes when the computer says it's gone.
        await Future<void>.delayed(const Duration(seconds: 15));
      } catch (e) {
        if (mounted) setState(() => _error = "Couldn't close ${d.name}. ${friendlyError(e)}");
      }
      if (mounted) setState(() => _closing.remove(d.id));
    }));
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(runningDevicesProvider, (_, next) {
      if (next.isEmpty && (ModalRoute.of(context)?.isCurrent ?? false)) Navigator.pop(context);
    });
    final devices = ref.watch(runningDevicesProvider);
    final open = devices.where((d) => !_closing.contains(d.id)).toList();
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const SheetHeader(title: 'Running devices'),
      for (final d in devices)
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
          child: Row(children: [
            const AppIcon(AppIcons.smartphone, size: 22, color: RiftColors.textDim),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(d.name, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                Text(d.platform == 'ios' ? ['Simulator', ?d.os].join(' · ') : 'Android emulator', style: const TextStyle(fontSize: 12.5, color: RiftColors.textDim)),
              ]),
            ),
            const SizedBox(width: 10),
            Semantics(
              label: _closing.contains(d.id) ? null : 'Close ${d.name}',
              excludeSemantics: !_closing.contains(d.id),
              button: true,
              onTap: _closing.contains(d.id) ? null : () => _close([d]),
              child: OutlinedButton(
                style: OutlinedButton.styleFrom(minimumSize: const Size(0, 44), foregroundColor: RiftColors.error),
                onPressed: _closing.contains(d.id) ? null : () => _close([d]),
                child: Text(_closing.contains(d.id) ? 'Closing…' : 'Close'),
              ),
            ),
          ]),
        ),
      if (_error != null)
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
          child: Text(_error!, style: const TextStyle(fontSize: 13, color: RiftColors.error)),
        ),
      const SizedBox(height: 8),
      SheetButtons([
        if (devices.length > 1) (label: 'Close all', onPressed: open.isEmpty ? null : () => _close(open), style: SheetActionStyle.destructive),
      ], cancelLabel: 'Done'),
    ]);
  }
}
