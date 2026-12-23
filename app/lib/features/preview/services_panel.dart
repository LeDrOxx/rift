import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../../core/models.dart';
import '../../core/rpc_client.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import '../../core/app_icons.dart';

typedef LogLine = ({String line, bool error});

/// Live service list and logs for one project, fed by `service.state` / `service.log` events.
class ServicesModel extends ChangeNotifier {
  ServicesModel(this.client, this.project);
  final RiftClient client;
  final String project;
  List<ServiceInfo> services = [];
  List<String> errors = [];
  final logs = <String, List<LogLine>>{};
  final unseenErrors = <String, int>{};

  Future<void> refresh() async {
    final r = await client.call('services.list', {'project': project}) as Map;
    services = [for (final s in (r['services'] as List?) ?? const []) ServiceInfo.fromJson(Map<String, dynamic>.from(s as Map))];
    errors = [for (final e in (r['errors'] as List?) ?? const []) e.toString()];
    notifyListeners();
  }

  void onEvent(RiftEvent e) {
    if (e.project != project) return;
    if (e.type == 'service.state') {
      final s = ServiceInfo.fromJson(e.map);
      final i = services.indexWhere((x) => x.name == s.name);
      if (i >= 0) {
        services[i] = s;
      } else {
        services = [...services, s];
      }
      notifyListeners();
    } else if (e.type == 'service.log') {
      final name = e.map['name'] as String? ?? '';
      final error = e.map['error'] == true;
      final list = logs.putIfAbsent(name, () => []);
      list.add((line: e.map['line'] as String? ?? '', error: error));
      if (list.length > 1000) list.removeRange(0, list.length - 1000);
      if (error) unseenErrors[name] = (unseenErrors[name] ?? 0) + 1;
      notifyListeners();
    }
  }

  /// Loads the agent's buffer (what was printed before this screen opened).
  Future<void> loadLogs(String name) async {
    final r = await client.call('services.logs', {'project': project, 'name': name, 'limit': 1000}) as List;
    logs[name] = [for (final l in r) (line: (l as Map)['line'] as String? ?? '', error: l['error'] == true)];
    notifyListeners();
  }

  Future<void> action(String name, String verb) async {
    await client.call('services.$verb', {'project': project, 'name': name}, const Duration(seconds: 30));
    await refresh();
  }
}

Color serviceColor(String state) => switch (state) {
      'running' => RiftColors.added,
      'starting' => RiftColors.warning,
      'crashed' => RiftColors.error,
      _ => RiftColors.textDim,
    };

/// Horizontal strip of service chips under the preview. Tap a chip for its log and controls.
class ServicesStrip extends StatelessWidget {
  const ServicesStrip({super.key, required this.model, required this.onOpenUrl});
  final ServicesModel model;
  final void Function(String url) onOpenUrl;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: model,
      builder: (context, _) {
        if (model.services.isEmpty) {
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Text(
              model.errors.isNotEmpty ? model.errors.first : 'No dev servers found. Add a "dev" script to package.json or a .rift/services.json.',
              style: TextStyle(fontSize: 12, color: model.errors.isNotEmpty ? RiftColors.error : RiftColors.textDim),
            ),
          );
        }
        return SizedBox(
          height: 44,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            children: [
              for (final s in model.services)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ActionChip(
                    avatar: Badge(
                      isLabelVisible: (model.unseenErrors[s.name] ?? 0) > 0 && s.state == 'crashed',
                      smallSize: 6,
                      child: AppIcon(AppIcons.dot, size: 10, color: serviceColor(s.state)),
                    ),
                    label: Text(s.shortUrl != null ? '${s.name} · ${s.shortUrl!.split(':').last}' : s.name, style: const TextStyle(fontSize: 12)),
                    visualDensity: VisualDensity.compact,
                    onPressed: () => showServiceSheet(context, model, s.name, onOpenUrl),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

Future<void> showServiceSheet(BuildContext context, ServicesModel model, String name, void Function(String url) onOpenUrl) {
  model.unseenErrors[name] = 0;
  model.loadLogs(name).catchError((_) {});
  var errorsOnly = false;
  var busy = false;
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: RiftColors.bg,
    builder: (sheet) => FractionallySizedBox(
      heightFactor: 0.8,
      child: StatefulBuilder(
        builder: (context, set) => ListenableBuilder(
          listenable: model,
          builder: (context, _) {
            final s = model.services.where((x) => x.name == name).firstOrNull;
            if (s == null) return const Center(child: Text('Service no longer exists'));
            final lines = (model.logs[name] ?? const <LogLine>[]).reversed.where((l) => !errorsOnly || l.error).toList();
            Future<void> act(String verb) async {
              set(() => busy = true);
              try {
                await model.action(name, verb);
              } catch (e) {
                if (context.mounted) showError(context, e);
              } finally {
                if (context.mounted) set(() => busy = false);
              }
            }

            return Column(children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 8, 0),
                child: Row(children: [
                  AppIcon(AppIcons.dot, size: 10, color: serviceColor(s.state)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(s.name, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
                      Text(
                        '${s.command.join(' ')}${s.cwd.isNotEmpty ? '  · ${s.cwd}' : ''}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontFamily: monoFont, fontSize: 11, color: RiftColors.textDim),
                      ),
                    ]),
                  ),
                ]),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 6, 8, 4),
                child: Wrap(spacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  if (!s.active)
                    TextButton.icon(onPressed: busy ? null : () => act('start'), icon: const AppIcon(AppIcons.play, color: RiftColors.added), label: const Text('Start')),
                  if (s.active) TextButton.icon(onPressed: busy ? null : () => act('stop'), icon: const AppIcon(AppIcons.stop, color: RiftColors.error), label: const Text('Stop')),
                  TextButton.icon(onPressed: busy ? null : () => act('restart'), icon: const AppIcon(AppIcons.rollback), label: const Text('Restart')),
                  if (s.url != null)
                    TextButton.icon(
                      onPressed: () {
                        Navigator.pop(sheet);
                        onOpenUrl(s.url!);
                      },
                      icon: const AppIcon(AppIcons.browser),
                      label: Text('Open ${s.shortUrl}'),
                    ),
                ]),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 8, 4),
                child: Row(children: [
                  FilterChip(label: const Text('Errors only'), selected: errorsOnly, showCheckmark: false, onSelected: (v) => set(() => errorsOnly = v)),
                  const Spacer(),
                  IconButton(
                    tooltip: 'Copy',
                    icon: const AppIcon(AppIcons.copy, size: 20),
                    onPressed: lines.isEmpty
                        ? null
                        : () {
                            Clipboard.setData(ClipboardData(text: lines.reversed.map((l) => l.line).join('\n')));
                            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(duration: Duration(seconds: 1), content: Text('Logs copied')));
                          },
                  ),
                ]),
              ),
              const Divider(height: 1),
              Expanded(
                child: lines.isEmpty
                    ? Center(child: Text(errorsOnly ? 'No errors' : 'No output yet. Start the service to see its logs.', style: const TextStyle(color: RiftColors.textDim)))
                    : ListView.builder(
                        reverse: true,
                        itemCount: lines.length,
                        itemBuilder: (_, i) => Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 1),
                          child: SelectableText(
                            lines[i].line,
                            style: TextStyle(fontFamily: monoFont, fontSize: 11.5, color: lines[i].error ? RiftColors.error : RiftColors.text),
                          ),
                        ),
                      ),
              ),
            ]);
          },
        ),
      ),
    ),
  );
}
