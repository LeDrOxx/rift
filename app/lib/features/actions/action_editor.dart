import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/app_icons.dart';
import '../../core/errors.dart';
import '../../core/host.dart';
import '../../core/providers.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import '../home/start_actions.dart' show pickFolder;
import 'actions_model.dart';

Future<void> openActionEditor(BuildContext context, {RiftAction? action}) =>
    Navigator.of(context, rootNavigator: true).push(MaterialPageRoute<void>(fullscreenDialog: action == null, builder: (_) => ActionEditor(action: action)));

/// Creates or changes an action. Saving a draft by Claude is what approves it.
class ActionEditor extends ConsumerStatefulWidget {
  const ActionEditor({super.key, this.action});
  final RiftAction? action;
  @override
  ConsumerState<ActionEditor> createState() => _ActionEditorState();
}

class _ActionEditorState extends ConsumerState<ActionEditor> {
  late final _name = TextEditingController(text: widget.action?.name);
  late final _script = TextEditingController(text: widget.action?.script);
  late final _url = TextEditingController(text: widget.action?.control == 'openUrl' ? widget.action?.arg : null);
  late String _kind = widget.action?.kind ?? 'script';
  late String? _control = widget.action?.control;
  late String? _app = widget.action?.control == 'openApp' ? widget.action?.arg : null;
  late double _volume = widget.action?.control == 'volume' ? double.tryParse(widget.action?.arg ?? '') ?? 30 : 30;
  late String? _shortcut = widget.action?.shortcut;
  late String? _cwd = widget.action?.cwd;
  late String? _file = widget.action?.file;
  late String _icon = widget.action?.icon ?? 'terminal';
  /// Seconds; null for no limit.
  late int? _timeout = widget.action?.timeoutSec;
  late bool _confirm = widget.action?.confirm ?? false;
  late bool _pinned = widget.action == null || widget.action!.draft || widget.action!.pinned;
  late bool _widget = widget.action?.widget ?? false;

  /// A name or icon the user chose isn't replaced when they pick another control.
  late bool _named = widget.action != null;
  late bool _iconPicked = widget.action != null;
  bool _saving = false;

  bool get _draft => widget.action?.draft ?? false;

  @override
  void dispose() {
    _name.dispose();
    _script.dispose();
    _url.dispose();
    super.dispose();
  }

  void _suggest(String name, String icon) {
    if (!_named) _name.text = name;
    if (!_iconPicked) _icon = icon;
  }

  void _pickKind(String kind) => setState(() {
        _kind = kind;
        if (!_iconPicked) _icon = kind == 'script' ? 'terminal' : 'bolt';
        if (!_named) _name.clear();
        if (kind == 'control' && _control != null) _suggest(controlInfo(_control).label, controlInfo(_control).icon);
      });

  Future<void> _pickFrom(String title, Future<List<({String id, String name})>> items, void Function(({String id, String name})) onPick) async {
    final r = await showModalBottomSheet<({String id, String name})>(
      context: context,
      isScrollControlled: true,
      backgroundColor: RiftColors.sidebar,
      builder: (_) => FractionallySizedBox(heightFactor: 0.8, child: _SearchList(title: title, items: items)),
    );
    if (r != null && mounted) setState(() => onPick(r));
  }

  Future<List<({String id, String name})>> _apps() async {
    final r = await ref.read(clientProvider)!.call('actions.apps') as List;
    return [for (final a in r) (id: (a as Map)['id'] as String, name: a['name'] as String)];
  }

  Future<List<({String id, String name})>> _shortcuts() async {
    final r = await ref.read(clientProvider)!.call('actions.shortcuts') as List;
    return [for (final s in r) (id: '$s', name: '$s')];
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    final arg = switch (_control) { 'volume' => '${_volume.round()}', 'openApp' => _app, 'openUrl' => _normalUrl(_url.text), _ => null };
    try {
      await ref.read(actionsProvider.notifier).save({
        'id': ?widget.action?.id,
        'name': _name.text,
        'icon': _icon,
        'kind': _kind,
        if (_kind == 'control') ...{'control': _control, 'arg': arg},
        if (_kind == 'script') ...{'script': _script.text, 'file': _file, 'cwd': _cwd, 'timeoutSec': _timeout},
        if (_kind == 'shortcut') 'shortcut': _shortcut,
        'confirm': _confirm,
        'pinned': _pinned,
        'widget': _widget,
        'draft': false,
      });
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  static String _limitLabel(int sec) => switch (sec) {
        < 60 => 'After $sec seconds',
        < 120 => 'After 1 minute',
        3600 => 'After 1 hour',
        _ when sec % 3600 == 0 => 'After ${sec ~/ 3600} hours',
        _ => 'After ${sec ~/ 60} minutes',
      };

  /// "example.com" is what people type.
  static String _normalUrl(String s) => s.trim().contains('://') || s.trim().isEmpty ? s.trim() : 'https://${s.trim()}';

  Future<void> _delete() async {
    final a = widget.action!;
    if (!await confirm(context, _draft ? 'Discard this draft?' : 'Delete "${a.name}"?', 'It is removed from your ${Host.word} and every phone.', ok: _draft ? 'Discard' : 'Delete', destructive: true)) return;
    try {
      await ref.read(actionsProvider.notifier).delete(a.id!);
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(actionsProvider);
    final asks = _kind == 'control' && cutsConnection(_control);
    // Keep showing the control being edited even if this computer no longer offers it.
    final controls = {...s.controls, ?widget.action?.control};
    return Scaffold(
      appBar: AppBar(
        title: Text(_draft ? 'Review action' : widget.action == null ? 'New action' : 'Edit action'),
        actions: [
          if (widget.action != null) IconButton(tooltip: _draft ? 'Discard' : 'Delete', icon: const AppIcon(AppIcons.trash, size: 20), onPressed: _delete),
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: TextButton(onPressed: _saving ? null : _save, child: Text(_draft ? 'Approve' : 'Save')),
          ),
        ],
      ),
      body: ListView(padding: EdgeInsets.fromLTRB(16, 12, 16, 40 + MediaQuery.paddingOf(context).bottom), children: [
        if (_draft)
          Container(
            margin: const EdgeInsets.only(bottom: 16),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: RiftColors.warning.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(12)),
            child: Text('Claude wrote this. Read the script: once approved, it runs on your ${Host.word} with one tap.', style: const TextStyle(fontSize: 13)),
          ),
        if (widget.action == null) ...[
          SegmentedButton<String>(
            showSelectedIcon: false,
            segments: [
              const ButtonSegment(value: 'script', label: Text('Script')),
              const ButtonSegment(value: 'control', label: Text('Control')),
              if (s.shortcuts) const ButtonSegment(value: 'shortcut', label: Text('Shortcut')),
            ],
            selected: {_kind},
            onSelectionChanged: (v) => _pickKind(v.first),
          ),
          const SizedBox(height: 16),
        ],
        if (_kind == 'control') ...[
          Wrap(spacing: 8, runSpacing: 4, children: [
            for (final c in controls)
              ChoiceChip(
                avatar: AppIcon(actionIcon(controlInfo(c).icon), size: 16),
                label: Text(controlInfo(c).label),
                showCheckmark: false,
                selected: _control == c,
                onSelected: (_) => setState(() {
                  _control = c;
                  _suggest(controlInfo(c).label, controlInfo(c).icon);
                }),
              ),
          ]),
          if (_control == 'volume')
            Row(children: [
              Expanded(child: Slider(value: _volume, max: 100, divisions: 20, onChanged: (v) => setState(() => _volume = v))),
              SizedBox(width: 44, child: Text('${_volume.round()}%')),
            ]),
          if (_control == 'openApp')
            _PickRow(
              icon: AppIcons.externalLink,
              label: _app == null ? 'Choose an app' : (_named && widget.action != null ? _app! : _name.text),
              onTap: () => _pickFrom('Apps', _apps(), (a) {
                _app = a.id;
                _suggest(a.name, 'external-link');
              }),
            ),
          if (_control == 'openUrl')
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: TextField(controller: _url, keyboardType: TextInputType.url, autocorrect: false, decoration: const InputDecoration(labelText: 'Web address', hintText: 'https://…')),
            ),
          const SizedBox(height: 16),
        ],
        if (_kind == 'shortcut') ...[
          _PickRow(
            icon: AppIcons.layers,
            label: _shortcut ?? 'Choose a shortcut',
            onTap: () => _pickFrom('Shortcuts on your ${Host.word}', _shortcuts(), (x) {
              _shortcut = x.id;
              _suggest(x.name, 'bolt');
            }),
          ),
          const SizedBox(height: 16),
        ],
        Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          _IconButton(icon: _icon, onPick: (i) => setState(() {
                _icon = i;
                _iconPicked = true;
              })),
          const SizedBox(width: 12),
          Expanded(
            child: TextField(
              controller: _name,
              maxLength: 60,
              textCapitalization: TextCapitalization.sentences,
              onChanged: (v) => _named = v.trim().isNotEmpty,
              decoration: const InputDecoration(labelText: 'Name', counterText: ''),
            ),
          ),
        ]),
        if (_kind == 'script') ...[
          const SizedBox(height: 16),
          if (_file != null) _FilePreview(id: widget.action!.id!, path: _file!, onUnlink: () => setState(() => _file = null)) else TextField(
            controller: _script,
            minLines: 6,
            maxLines: 18,
            autocorrect: false,
            enableSuggestions: false,
            smartDashesType: SmartDashesType.disabled,
            smartQuotesType: SmartQuotesType.disabled,
            keyboardType: TextInputType.multiline,
            style: const TextStyle(fontFamily: monoFont, fontSize: 13),
            decoration: InputDecoration(labelText: switch (s.shell) { 'powershell' => 'PowerShell script', _ => 'Shell script (${s.shell})' }, alignLabelWithHint: true, helperText: 'To run a script file you already have, link it in Rift on your ${Host.word}.', helperMaxLines: 2),
          ),
          _PickRow(
            icon: AppIcons.folder,
            label: _cwd == null ? (_file != null ? "Runs in the script's folder" : 'Runs in the home folder') : 'Runs in ${baseName(_cwd!)}',
            onTap: () async {
              final p = await pickFolder(context, ref, forParent: true);
              if (p != null && mounted) setState(() => _cwd = p);
            },
            onClear: _cwd == null ? null : () => setState(() => _cwd = null),
          ),
          Row(children: [
            const Expanded(child: Text('Stop it if it runs too long')),
            DropdownButton<int?>(
              value: _timeout,
              underline: const SizedBox.shrink(),
              items: [
                const DropdownMenuItem(value: null, child: Text('Never')),
                for (final t in {60, 600, 3600, 6 * 3600, ?_timeout}.toList()..sort()) DropdownMenuItem(value: t, child: Text(_limitLabel(t))),
              ],
              onChanged: (v) => setState(() => _timeout = v),
            ),
          ]),
        ],
        const SizedBox(height: 8),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Ask before running'),
          subtitle: asks ? Text('Always on: Rift loses your ${Host.word} after this', style: const TextStyle(fontSize: 12.5)) : null,
          value: _confirm || asks,
          onChanged: asks ? null : (v) => setState(() => _confirm = v),
        ),
        SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Show on Home'), value: _pinned, onChanged: (v) => setState(() => _pinned = v)),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Show in the home screen widget'),
          subtitle: _widget && (_confirm || asks) ? const Text('It opens Rift, because this action asks first', style: TextStyle(fontSize: 12.5)) : null,
          value: _widget,
          onChanged: (v) => setState(() => _widget = v),
        ),
      ]),
    );
  }
}

/// The user's own script file, as it is on the computer now. Edited there, not here.
class _FilePreview extends ConsumerStatefulWidget {
  const _FilePreview({required this.id, required this.path, required this.onUnlink});
  final String id;
  final String path;
  final VoidCallback onUnlink;
  @override
  ConsumerState<_FilePreview> createState() => _FilePreviewState();
}

class _FilePreviewState extends ConsumerState<_FilePreview> {
  late final Future<String> _content = _load();

  Future<String> _load() async {
    final r = await ref.read(clientProvider)!.call('actions.file', {'id': widget.id}) as Map;
    return '${r['content']}${r['truncated'] == true ? '\n…' : ''}';
  }

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text(baseName(widget.path), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600))),
          TextButton(onPressed: widget.onUnlink, child: const Text('Write it here instead')),
        ]),
        Container(
          width: double.infinity,
          constraints: const BoxConstraints(maxHeight: 260),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(12), border: Border.all(color: RiftColors.border)),
          child: SingleChildScrollView(
            child: FutureBuilder(
              future: _content,
              builder: (_, snap) => snap.hasError
                  ? Text(friendlyError(snap.error!), style: const TextStyle(fontSize: 13, color: RiftColors.error))
                  : Text(snap.data ?? 'Loading…', style: const TextStyle(fontFamily: monoFont, fontSize: 12.5, color: RiftColors.textDim)),
            ),
          ),
        ),
        const SizedBox(height: 6),
        Text('Preview only. Rift runs this file on your ${Host.word}, so changes made to it there apply right away.', style: const TextStyle(fontSize: 12.5, color: RiftColors.textDim)),
      ]);
}

class _PickRow extends StatelessWidget {
  const _PickRow({required this.icon, required this.label, required this.onTap, this.onClear});
  final AppIconData icon;
  final String label;
  final VoidCallback onTap;
  final VoidCallback? onClear;
  @override
  Widget build(BuildContext context) => ListTile(
        contentPadding: EdgeInsets.zero,
        leading: AppIcon(icon, size: 20, color: RiftColors.textDim),
        title: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
        trailing: onClear != null
            ? IconButton(tooltip: 'Use the home folder', icon: const AppIcon(AppIcons.close, size: 18), onPressed: onClear)
            : const Padding(padding: EdgeInsets.only(right: 12), child: AppIcon(AppIcons.chevronRight, size: 18, color: RiftColors.textDim)),
        onTap: onTap,
      );
}

class _IconButton extends StatelessWidget {
  const _IconButton({required this.icon, required this.onPick});
  final String icon;
  final ValueChanged<String> onPick;
  @override
  Widget build(BuildContext context) => IconButton.filledTonal(
        tooltip: 'Change icon',
        iconSize: 24,
        padding: const EdgeInsets.all(12),
        icon: AppIcon(actionIcon(icon), color: RiftColors.accentText),
        onPressed: () async {
          final r = await showModalBottomSheet<String>(
            context: context,
            isScrollControlled: true,
            backgroundColor: RiftColors.sidebar,
            builder: (c) => SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: SingleChildScrollView(
                  child: LayoutBuilder(
                    builder: (_, box) => Wrap(children: [
                      for (final e in actionIcons.entries)
                        SizedBox(
                          width: box.maxWidth / 4,
                          child: Semantics(
                            selected: e.key == icon,
                            button: true,
                            child: InkWell(
                              borderRadius: BorderRadius.circular(12),
                              onTap: () => Navigator.pop(c, e.key),
                              child: Container(
                                padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
                                decoration: BoxDecoration(borderRadius: BorderRadius.circular(12), color: e.key == icon ? RiftColors.accentSoft : null),
                                child: Column(children: [
                                  AppIcon(e.value, size: 24, color: RiftColors.accentText),
                                  const SizedBox(height: 6),
                                  Text(actionIconNames[e.key] ?? '', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
                                ]),
                              ),
                            ),
                          ),
                        ),
                    ]),
                  ),
                ),
              ),
            ),
          );
          if (r != null) onPick(r);
        },
      );
}

/// A list with a search field, for apps and shortcuts.
class _SearchList extends StatefulWidget {
  const _SearchList({required this.title, required this.items});
  final String title;
  final Future<List<({String id, String name})>> items;
  @override
  State<_SearchList> createState() => _SearchListState();
}

class _SearchListState extends State<_SearchList> {
  String _q = '';
  @override
  Widget build(BuildContext context) => Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: TextField(decoration: InputDecoration(isDense: true, prefixIcon: const AppIcon(AppIcons.search, size: 20), hintText: widget.title), onChanged: (v) => setState(() => _q = v.trim().toLowerCase())),
        ),
        Expanded(
          child: FutureBuilder(
            future: widget.items,
            builder: (context, snap) {
              if (snap.hasError) return Center(child: Text("Couldn't load the list", style: const TextStyle(color: RiftColors.textDim)));
              if (!snap.hasData) return const Center(child: CircularProgressIndicator());
              final shown = snap.data!.where((x) => x.name.toLowerCase().contains(_q)).toList();
              if (shown.isEmpty) return const Center(child: Text('Nothing found', style: TextStyle(color: RiftColors.textDim)));
              return ListView.builder(itemCount: shown.length, itemBuilder: (_, i) => ListTile(title: Text(shown[i].name), onTap: () => Navigator.pop(context, shown[i])));
            },
          ),
        ),
      ]);
}
