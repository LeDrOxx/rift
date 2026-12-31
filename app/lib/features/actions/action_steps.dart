import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/app_icons.dart';
import '../../core/errors.dart';
import '../../core/host.dart';
import '../../core/providers.dart';
import '../../core/theme.dart';
import '../home/start_actions.dart' show pickFolder;
import 'action_form.dart';
import 'actions_model.dart';
import 'actions_row.dart';

/// The questions behind an action, one per screen (the same words as Rift Desktop,
/// desktop/src/renderer/actions.tsx). New actions go through all of them; editing opens just one.
class StepScroll extends StatelessWidget {
  const StepScroll({super.key, required this.title, this.subtitle, required this.slivers});
  final String title;
  final String? subtitle;
  final List<Widget> slivers;

  @override
  Widget build(BuildContext context) => CustomScrollView(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
            sliver: SliverToBoxAdapter(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Semantics(header: true, child: Text(title, style: const TextStyle(fontSize: 26, height: 1.2, fontWeight: FontWeight.w700, letterSpacing: -0.4))),
                if (subtitle != null) Padding(padding: const EdgeInsets.only(top: 6), child: Text(subtitle!, style: const TextStyle(fontSize: 14.5, height: 1.35, color: RiftColors.textDim))),
              ]),
            ),
          ),
          for (final s in slivers) SliverPadding(padding: const EdgeInsets.symmetric(horizontal: 20), sliver: s),
          SliverToBoxAdapter(child: SizedBox(height: 24 + MediaQuery.paddingOf(context).bottom)),
        ],
      );
}

/// A tappable surface with the look of a choice.
class _Choice extends StatelessWidget {
  const _Choice({required this.onTap, required this.child, this.selected = false, this.padding = const EdgeInsets.all(16)});
  final VoidCallback onTap;
  final Widget child;
  final bool selected;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        selected: selected,
        child: Material(
          color: selected ? RiftColors.accentSoft : RiftColors.sidebar,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: BorderSide(color: selected ? RiftColors.accent : RiftColors.border, width: selected ? 1.5 : 1)),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () {
              HapticFeedback.selectionClick();
              onTap();
            },
            child: Padding(padding: padding, child: child),
          ),
        ),
      );
}

/// 1. What should the computer do?
class GoalStep extends ConsumerWidget {
  const GoalStep({super.key, required this.form, required this.onDone});
  final ActionForm form;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(actionsProvider);
    final has = s.controls.contains;
    final goals = [
      if (controlGroups.values.any((g) => g.any(has))) (ActionGoal.control, AppIcons.sliders, 'Control my ${Host.word}', 'Lock, mute, change the volume…'),
      if (has('openApp')) (ActionGoal.open, AppIcons.externalLink, 'Open an app or website', 'Your music, a dashboard…')
      else if (has('openUrl')) (ActionGoal.open, AppIcons.globe, 'Open a website', 'A dashboard, a playlist…'),
      (ActionGoal.script, AppIcons.terminal, 'Run a script', 'Back up a folder, clean up Docker…'),
      if (s.shortcuts) (ActionGoal.shortcut, AppIcons.layers, 'Run an Apple Shortcut', 'Made in the Shortcuts app'),
    ];
    return StepScroll(title: 'What should your ${Host.word} do?', subtitle: 'You start it with a button on your phone.', slivers: [
      SliverList.separated(
        itemCount: goals.length + 1,
        separatorBuilder: (_, _) => const SizedBox(height: 10),
        itemBuilder: (_, i) {
          if (i == goals.length) {
            return const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text('You can also ask Claude in a chat: "make me an action that…"', style: TextStyle(fontSize: 13, color: RiftColors.textDim)),
            );
          }
          final (goal, icon, title, hint) = goals[i];
          return _Choice(
            selected: form.goal == goal,
            onTap: () {
              form.pickGoal(goal, s.controls);
              onDone();
            },
            child: Row(children: [
              Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(color: RiftColors.accentSoft, borderRadius: BorderRadius.circular(13)),
                child: Center(child: AppIcon(icon, size: 24, color: RiftColors.accentText)),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 2),
                  Text(hint, style: const TextStyle(fontSize: 13, color: RiftColors.textDim)),
                ]),
              ),
              const SizedBox(width: 8),
              const AppIcon(AppIcons.chevronRight, size: 18, color: RiftColors.textDim),
            ]),
          );
        },
      ),
    ]);
  }
}

/// 2. What exactly? Depends on the first answer. [onDone] is called when a tap settles it.
class TargetStep extends ConsumerWidget {
  const TargetStep({super.key, required this.form, required this.onDone});
  final ActionForm form;
  final VoidCallback onDone;

  /// Whether this needs a button to go on, because there is something to type or set.
  static bool needsButton(ActionForm f) => f.goal == ActionGoal.script || f.control == 'volume' || f.control == 'openUrl';

  @override
  Widget build(BuildContext context, WidgetRef ref) => switch (form.goal) {
        ActionGoal.open => _open(ref),
        ActionGoal.script => _script(ref),
        ActionGoal.shortcut => StepScroll(title: 'Which shortcut?', subtitle: 'From the Shortcuts app on your ${Host.word}.', slivers: [
            _SearchList(
              form: form,
              hint: 'Search shortcuts',
              empty: 'No shortcuts yet. Make one in the Shortcuts app first.',
              load: form.shortcuts,
              selected: form.shortcut,
              onPick: (x) {
                form.pickShortcut(x);
                onDone();
              },
            ),
          ]),
        _ => _control(ref),
      };

  Widget _control(WidgetRef ref) {
    // Keep showing the one being edited, even if this computer no longer offers it.
    final available = {...ref.watch(actionsProvider).controls, ?form.action?.control};
    return StepScroll(title: 'Which control?', slivers: [
      for (final MapEntry(key: group, value: all) in controlGroups.entries)
        if (all.where(available.contains).toList() case final controls when controls.isNotEmpty) ...[
          SliverToBoxAdapter(child: Padding(padding: const EdgeInsets.only(bottom: 8), child: _Caption(group))),
          SliverToBoxAdapter(
            child: _Grid(columns: 3, children: [
              for (final c in controls)
                _Choice(
                  padding: const EdgeInsets.fromLTRB(6, 16, 6, 12),
                  selected: form.control == c,
                  onTap: () {
                    form.pickControl(c);
                    if (c != 'volume') onDone();
                  },
                  child: Column(children: [
                    AppIcon(actionIcon(controlInfo(c).icon), size: 26, color: RiftColors.accentText),
                    const SizedBox(height: 8),
                    Text(controlInfo(c).label, textAlign: TextAlign.center, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, height: 1.2, fontWeight: FontWeight.w500)),
                  ]),
                ),
            ]),
          ),
          if (controls.contains('volume') && form.control == 'volume')
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.only(top: 10),
                child: OptionCard(children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
                    child: Row(children: [
                      const AppIcon(AppIcons.volume, size: 20, color: RiftColors.accentText),
                      Expanded(child: Slider(value: form.volume, max: 100, divisions: 20, label: '${form.volume.round()}%', onChanged: (v) => form.update(() => form.volume = v))),
                      SizedBox(width: 44, child: Text('${form.volume.round()}%', textAlign: TextAlign.end, style: const TextStyle(fontWeight: FontWeight.w600))),
                    ]),
                  ),
                ]),
              ),
            ),
          const SliverToBoxAdapter(child: SizedBox(height: 20)),
        ],
    ]);
  }

  Widget _open(WidgetRef ref) {
    final available = {...ref.watch(actionsProvider).controls, ?form.action?.control};
    final web = form.control == 'openUrl';
    return StepScroll(title: 'What should it open?', slivers: [
      if (available.contains('openApp') && available.contains('openUrl'))
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: SegmentedButton<String>(
              showSelectedIcon: false,
              segments: const [ButtonSegment(value: 'openApp', label: Text('App')), ButtonSegment(value: 'openUrl', label: Text('Website'))],
              selected: {form.control!},
              onSelectionChanged: (v) => form.pickOpens(v.first),
            ),
          ),
        ),
      if (web)
        SliverToBoxAdapter(
          child: TextField(
            controller: form.url,
            autofocus: form.url.text.isEmpty,
            keyboardType: TextInputType.url,
            textInputAction: TextInputAction.next,
            autocorrect: false,
            onChanged: (_) => form.urlTyped(),
            onSubmitted: (_) => form.targetOk ? onDone() : null,
            decoration: const InputDecoration(labelText: 'Web address', hintText: 'example.com', helperText: 'Opens in the browser you use on that computer.'),
          ),
        )
      else
        _SearchList(
          form: form,
          hint: 'Search apps',
          empty: 'No apps found',
          load: form.apps,
          selected: form.app,
          onPick: (x) {
            form.pickApp(x);
            onDone();
          },
        ),
    ]);
  }

  Widget _script(WidgetRef ref) {
    final shell = ref.watch(actionsProvider).shell;
    final windows = shell == 'powershell';
    return StepScroll(
      title: form.file != null ? 'Your script' : 'What should it run?',
      subtitle: form.file != null ? null : 'Commands for ${windows ? 'PowerShell' : shell}, as you would type them in a terminal.',
      slivers: [
        SliverToBoxAdapter(
          child: form.file != null
              ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  FilePreview(id: form.action!.id!, path: form.file!),
                  const SizedBox(height: 8),
                  TextButton(onPressed: () => form.update(() => form.file = null), child: const Text('Write it here instead')),
                ])
              : TextField(
                  controller: form.script,
                  autofocus: form.script.text.isEmpty,
                  minLines: 9,
                  maxLines: null,
                  autocorrect: false,
                  enableSuggestions: false,
                  smartDashesType: SmartDashesType.disabled,
                  smartQuotesType: SmartQuotesType.disabled,
                  keyboardType: TextInputType.multiline,
                  style: const TextStyle(fontFamily: monoFont, fontSize: 13, height: 1.45),
                  decoration: InputDecoration(
                    contentPadding: const EdgeInsets.all(14),
                    hintText: windows ? 'Start-Process notepad\nWrite-Output "Done"' : 'open -a Music\necho "Done"',
                    helperText: 'Already have a script file? Link it in Rift on your ${Host.word}.',
                    helperMaxLines: 2,
                  ),
                ),
        ),
      ],
    );
  }
}

/// 3. How should it look?
class LookStep extends StatelessWidget {
  const LookStep({super.key, required this.form, this.onDone});
  final ActionForm form;
  final VoidCallback? onDone;

  @override
  Widget build(BuildContext context) => StepScroll(title: 'How should it look?', slivers: [
        SliverToBoxAdapter(child: TilePreview(form: form)),
        const SliverToBoxAdapter(child: SizedBox(height: 20)),
        SliverToBoxAdapter(
          child: TextField(
            controller: form.name,
            autofocus: form.name.text.isEmpty,
            maxLength: 60,
            textCapitalization: TextCapitalization.sentences,
            textInputAction: TextInputAction.done,
            onChanged: (_) => form.renamed(),
            onSubmitted: (_) => form.nameOk ? onDone?.call() : null,
            decoration: const InputDecoration(labelText: 'Name', hintText: 'Back up photos', counterText: ''),
          ),
        ),
        const SliverToBoxAdapter(child: Padding(padding: EdgeInsets.only(top: 20, bottom: 8), child: _Caption('Icon'))),
        SliverToBoxAdapter(
          child: _Grid(columns: 4, spacing: 6, children: [
            for (final e in actionIcons.entries)
              Semantics(
                selected: e.key == form.icon,
                button: true,
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () {
                    HapticFeedback.selectionClick();
                    form.pickIcon(e.key);
                  },
                  child: Ink(
                    padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(12),
                      color: e.key == form.icon ? RiftColors.accentSoft : null,
                      border: Border.all(color: e.key == form.icon ? RiftColors.accent : Colors.transparent),
                    ),
                    child: Column(children: [
                      AppIcon(e.value, size: 24, color: RiftColors.accentText),
                      const SizedBox(height: 6),
                      Text(actionIconNames[e.key] ?? '', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, color: RiftColors.textDim)),
                    ]),
                  ),
                ),
              ),
          ]),
        ),
      ]);
}

/// 4. Where it shows up and how it runs.
class OptionsStep extends StatelessWidget {
  const OptionsStep({super.key, required this.form});
  final ActionForm form;

  @override
  Widget build(BuildContext context) => StepScroll(title: 'Last touches', subtitle: 'You can change any of this later.', slivers: [
        SliverToBoxAdapter(child: TilePreview(form: form)),
        const SliverToBoxAdapter(child: SizedBox(height: 20)),
        SliverToBoxAdapter(child: ActionOptions(form: form)),
      ]);
}

class ActionOptions extends ConsumerWidget {
  const ActionOptions({super.key, required this.form});
  final ActionForm form;

  static String _limit(int sec) => switch (sec) {
        < 60 => 'After $sec seconds',
        < 120 => 'After 1 minute',
        3600 => 'After 1 hour',
        _ when sec % 3600 == 0 => 'After ${sec ~/ 3600} hours',
        _ => 'After ${sec ~/ 60} minutes',
      };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final f = form;
    final actions = ref.watch(actionsProvider);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const _Caption('Where it shows up'),
      const SizedBox(height: 8),
      OptionCard(children: [
        _switch('Home', 'In Rift, under “Run on your ${Host.word}”', f.pinned, (v) => f.pinned = v),
        _switch('Home screen widget', f.widget && (f.confirm || f.asks) ? 'It opens Rift, because this action asks first' : 'Runs without opening Rift', f.widget, (v) => f.widget = v),
      ]),
      const SizedBox(height: 20),
      const _Caption('When you tap it'),
      const SizedBox(height: 8),
      OptionCard(children: [
        _switch('Ask before running', f.asks ? 'Always on: Rift loses your ${Host.word} after this' : 'Good for anything you can\'t undo', f.confirm || f.asks, f.asks ? null : (v) => f.confirm = v),
        if (f.goal == ActionGoal.script) ...[
          if (actions.window)
            ListTile(
              title: const Text('Where it runs'),
              subtitle: Text(f.window ? 'You can watch it and answer it' : "It can't ask you anything", style: _hint),
              trailing: DropdownButton<bool>(
                value: f.window,
                underline: const SizedBox.shrink(),
                items: [
                  DropdownMenuItem(value: true, child: Text('$terminalWord window')),
                  const DropdownMenuItem(value: false, child: Text('Background')),
                ],
                onChanged: (v) async {
                  if (v == null || v == f.window) return;
                  if (v || await _confirmBackground(context) && context.mounted) f.update(() => f.window = v);
                },
              ),
            ),
          ListTile(
            title: const Text('Folder'),
            subtitle: Text(f.cwd == null ? (f.file != null ? "The script's folder" : 'The home folder') : baseName(f.cwd!), maxLines: 1, overflow: TextOverflow.ellipsis, style: _hint),
            trailing: f.cwd != null
                ? IconButton(tooltip: f.file != null ? "Use the script's folder" : 'Use the home folder', icon: const AppIcon(AppIcons.close, size: 18), onPressed: () => f.update(() => f.cwd = null))
                : const Padding(padding: EdgeInsets.only(right: 8), child: AppIcon(AppIcons.chevronRight, size: 18, color: RiftColors.textDim)),
            onTap: () async {
              final p = await pickFolder(context, ref, forParent: true);
              if (p != null && context.mounted) f.update(() => f.cwd = p);
            },
          ),
          ListTile(
            title: const Text('Stop it if it runs too long'),
            trailing: DropdownButton<int?>(
              value: f.timeoutSec,
              underline: const SizedBox.shrink(),
              items: [
                const DropdownMenuItem(value: null, child: Text('Never')),
                for (final t in {60, 600, 3600, 6 * 3600, ?f.timeoutSec}.toList()..sort()) DropdownMenuItem(value: t, child: Text(_limit(t))),
              ],
              onChanged: (v) => f.update(() => f.timeoutSec = v),
            ),
          ),
        ],
      ]),
    ]);
  }

  static Future<bool> _confirmBackground(BuildContext context) async =>
      await showModalBottomSheet<bool>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (c) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 24, 20, 12),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              const Text('Run it in the background?', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w600)),
              const SizedBox(height: 8),
              const Text(
                "If the script needs your input, such as a name, a yes or no, or a password, it won't work: there is nowhere to type the answer.",
                style: TextStyle(fontSize: 14.5, height: 1.4, color: RiftColors.textDim),
              ),
              const SizedBox(height: 20),
              FilledButton(onPressed: () => Navigator.pop(c, false), child: Text('Keep $terminalWord window')),
              const SizedBox(height: 4),
              TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Run in background')),
            ]),
          ),
        ),
      ) ??
      false;

  static const _hint = TextStyle(fontSize: 12.5, color: RiftColors.textDim);

  Widget _switch(String title, String hint, bool value, void Function(bool)? set) =>
      SwitchListTile(title: Text(title), subtitle: Text(hint, style: _hint), value: value, onChanged: set == null ? null : (v) => form.update(() => set(v)));
}

/// Rows grouped on one surface.
class OptionCard extends StatelessWidget {
  const OptionCard({super.key, required this.children});
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => Material(
        color: RiftColors.sidebar,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: const BorderSide(color: RiftColors.border)),
        clipBehavior: Clip.antiAlias,
        child: Column(children: [
          for (final (i, c) in children.indexed) ...[if (i > 0) const Divider(), c],
        ]),
      );
}

/// The tile as it will be on Home.
class TilePreview extends StatelessWidget {
  const TilePreview({super.key, required this.form});
  final ActionForm form;
  @override
  Widget build(BuildContext context) => ExcludeSemantics(
        child: IgnorePointer(
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(vertical: 20),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(20),
              gradient: const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [Color(0x406E72BD), Color(0x146E72BD)]),
            ),
            child: Center(
              child: SizedBox(
                height: ActionTileView.height(context) * 1.25,
                child: FittedBox(
                  child: SizedBox(
                    height: ActionTileView.height(context),
                    child: ActionTileView(icon: actionIcon(form.icon), label: form.nameOk ? form.name.text.trim() : 'Name', onTap: () {}, margin: EdgeInsets.zero),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
}

/// The user's own script file, as it is on the computer now. Edited there, not here.
class FilePreview extends ConsumerStatefulWidget {
  const FilePreview({super.key, required this.id, required this.path});
  final String id;
  final String path;
  @override
  ConsumerState<FilePreview> createState() => _FilePreviewState();
}

class _FilePreviewState extends ConsumerState<FilePreview> {
  late final Future<String> _content = _load();

  Future<String> _load() async {
    final r = await ref.read(clientProvider)!.call('actions.file', {'id': widget.id}) as Map;
    return '${r['content']}${r['truncated'] == true ? '\n…' : ''}';
  }

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const AppIcon(AppIcons.fileCode, size: 18, color: RiftColors.accentText),
          const SizedBox(width: 8),
          Expanded(child: Text(baseName(widget.path), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600))),
        ]),
        const SizedBox(height: 8),
        FutureBuilder(
          future: _content,
          builder: (_, snap) => snap.hasError
              ? Text(friendlyError(snap.error!), style: const TextStyle(fontSize: 13, color: RiftColors.error))
              : CodePreview(snap.data ?? 'Loading…'),
        ),
        const SizedBox(height: 8),
        Text('Preview only. Rift runs this file on your ${Host.word}, so changes made to it there apply right away.', style: const TextStyle(fontSize: 12.5, color: RiftColors.textDim)),
      ]);
}

class CodePreview extends StatelessWidget {
  const CodePreview(this.text, {super.key, this.maxHeight = 260});
  final String text;
  final double maxHeight;
  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        constraints: BoxConstraints(maxHeight: maxHeight),
        decoration: BoxDecoration(color: RiftColors.panel, borderRadius: BorderRadius.circular(12), border: Border.all(color: RiftColors.border)),
        child: SingleChildScrollView(padding: const EdgeInsets.all(12), child: Text(text, style: const TextStyle(fontFamily: monoFont, fontSize: 12.5, height: 1.45))),
      );
}

class _Caption extends StatelessWidget {
  const _Caption(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Text(text, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: RiftColors.textDim));
}

/// Equal columns whose rows are as tall as they need to be, also with large text.
class _Grid extends StatelessWidget {
  const _Grid({required this.columns, required this.children, this.spacing = 10});
  final int columns;
  final double spacing;
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => Column(children: [
        for (var r = 0; r < children.length; r += columns)
          Padding(
            padding: EdgeInsets.only(top: r == 0 ? 0 : spacing),
            child: IntrinsicHeight(
              child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                for (var c = 0; c < columns; c++) ...[
                  if (c > 0) SizedBox(width: spacing),
                  Expanded(child: r + c < children.length ? children[r + c] : const SizedBox.shrink()),
                ],
              ]),
            ),
          ),
      ]);
}

/// Apps or shortcuts with a search field; a sliver.
class _SearchList extends ConsumerStatefulWidget {
  const _SearchList({required this.form, required this.hint, required this.empty, required this.load, required this.selected, required this.onPick});
  final ActionForm form;
  final String hint;
  final String empty;
  final Future<List<PickItem>> Function(WidgetRef) load;
  final String? selected;
  final ValueChanged<PickItem> onPick;
  @override
  ConsumerState<_SearchList> createState() => _SearchListState();
}

class _SearchListState extends ConsumerState<_SearchList> {
  String _q = '';

  static Widget _note(String text, {Widget? action}) => SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 32),
          child: Column(children: [Text(text, textAlign: TextAlign.center, style: const TextStyle(color: RiftColors.textDim)), ?action]),
        ),
      );

  @override
  Widget build(BuildContext context) => FutureBuilder(
        future: widget.load(ref),
        builder: (context, snap) {
          if (snap.hasError) return _note("Couldn't load the list", action: TextButton(onPressed: widget.form.forgetLists, child: const Text('Try again')));
          if (!snap.hasData) return const SliverToBoxAdapter(child: Padding(padding: EdgeInsets.symmetric(vertical: 40), child: Center(child: CircularProgressIndicator())));
          final all = snap.data!;
          if (all.isEmpty) return _note(widget.empty);
          final shown = all.where((x) => x.name.toLowerCase().contains(_q)).toList();
          return SliverMainAxisGroup(slivers: [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: TextField(
                  autocorrect: false,
                  decoration: InputDecoration(prefixIcon: const Padding(padding: EdgeInsets.all(12), child: AppIcon(AppIcons.search, size: 18)), hintText: widget.hint),
                  onChanged: (v) => setState(() => _q = v.trim().toLowerCase()),
                ),
              ),
            ),
            if (shown.isEmpty)
              _note('Nothing found')
            else
              SliverList.builder(
                itemCount: shown.length,
                itemBuilder: (_, i) => ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                  title: Text(shown[i].name, maxLines: 1, overflow: TextOverflow.ellipsis),
                  selected: shown[i].id == widget.selected,
                  selectedColor: RiftColors.accentText,
                  trailing: AppIcon(shown[i].id == widget.selected ? AppIcons.check : AppIcons.chevronRight, size: 16, color: shown[i].id == widget.selected ? RiftColors.accentText : RiftColors.border),
                  onTap: () {
                    HapticFeedback.selectionClick();
                    widget.onPick(shown[i]);
                  },
                ),
              ),
          ]);
        },
      );
}
