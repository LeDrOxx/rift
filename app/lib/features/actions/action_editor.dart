import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/app_icons.dart';
import '../../core/host.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import 'action_form.dart';
import 'action_steps.dart';
import 'action_wizard.dart';
import 'actions_model.dart';

/// A new action is asked for step by step; an existing one opens as a summary to change parts of.
Future<void> openActionEditor(BuildContext context, {RiftAction? action}) => Navigator.of(context, rootNavigator: true)
    .push(MaterialPageRoute<void>(fullscreenDialog: action == null, builder: (_) => action == null ? const ActionWizard() : ActionEditor(action: action)));

/// Saves the form; false (with a message) if the computer refused.
Future<bool> saveActionForm(BuildContext context, WidgetRef ref, ActionForm form) async {
  try {
    await ref.read(actionsProvider.notifier).save(form.toFields());
    return true;
  } catch (e) {
    if (context.mounted) showError(context, e);
    return false;
  }
}

/// Everything about one action on a page. Saving a draft by Claude is what approves it.
class ActionEditor extends ConsumerStatefulWidget {
  const ActionEditor({super.key, required this.action});
  final RiftAction action;
  @override
  ConsumerState<ActionEditor> createState() => _ActionEditorState();
}

class _ActionEditorState extends ConsumerState<ActionEditor> {
  late final _form = ActionForm(action: widget.action);
  bool _saving = false;

  @override
  void dispose() {
    _form.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    final ok = await saveActionForm(context, ref, _form);
    if (!mounted) return;
    setState(() => _saving = false);
    if (ok) Navigator.pop(context);
  }

  Future<void> _delete() async {
    final a = widget.action;
    if (!await confirm(context, a.draft ? 'Discard this draft?' : 'Delete "${a.name}"?', 'It is removed from your ${Host.word} and every phone.', ok: a.draft ? 'Discard' : 'Delete', destructive: true)) return;
    try {
      await ref.read(actionsProvider.notifier).delete(a.id!);
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  /// One of the steps on a page of its own. Its answers land in the form; Save here keeps them.
  void _change(Widget Function(VoidCallback done) step, {bool Function()? button}) => Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (c) => ListenableBuilder(
          listenable: _form,
          builder: (c, _) => Scaffold(
            appBar: AppBar(shape: const Border()),
            body: Column(children: [
              Expanded(child: step(() => Navigator.pop(c))),
              if (button?.call() ?? true) BottomAction(label: 'Done', onPressed: _form.targetOk && _form.nameOk ? () => Navigator.pop(c) : null),
            ]),
          ),
        ),
      ));

  void _changeTarget() => _change((done) => TargetStep(form: _form, onDone: done), button: () => TargetStep.needsButton(_form));

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: _form,
        builder: (context, _) {
          final f = _form;
          final script = f.goal == ActionGoal.script;
          return PopScope(
            canPop: !f.changed,
            onPopInvokedWithResult: (done, _) async {
              if (done || !await confirm(context, 'Discard your changes?', "They aren't saved yet.", ok: 'Discard', destructive: true)) return;
              if (context.mounted) Navigator.pop(context);
            },
            child: Scaffold(
              appBar: AppBar(
                title: Text(f.draft ? 'Review action' : 'Edit action'),
                actions: [IconButton(tooltip: f.draft ? 'Discard' : 'Delete', icon: const AppIcon(AppIcons.trash, size: 20), onPressed: _delete)],
              ),
              body: Column(children: [
                Expanded(
                  child: ListView(padding: const EdgeInsets.fromLTRB(20, 16, 20, 24), children: [
                    if (f.draft)
                      Container(
                        margin: const EdgeInsets.only(bottom: 16),
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(color: RiftColors.warning.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(14)),
                        child: Text('Claude wrote this. Read the script: once approved, it runs on your ${Host.word} with one tap.', style: const TextStyle(fontSize: 13.5, height: 1.35)),
                      )
                    else ...[
                      TilePreview(form: f),
                      const SizedBox(height: 16),
                    ],
                    // All of a draft is in view: this is where the user decides whether it may run.
                    if (script) ...[
                      if (f.file != null) FilePreview(id: widget.action.id!, path: f.file!) else CodePreview(f.script.text, maxHeight: f.draft ? double.infinity : 180),
                      const SizedBox(height: 12),
                    ],
                    OptionCard(children: [
                      _Part(label: script ? (f.file != null ? 'Script file' : 'Script') : 'What it does', value: script && f.file == null ? 'Edit the script' : f.target, icon: AppIcons.edit, onTap: _changeTarget),
                      _Part(label: 'Name and icon', value: f.name.text, icon: actionIcon(f.icon), onTap: () => _change((done) => LookStep(form: f, onDone: done))),
                    ]),
                    const SizedBox(height: 20),
                    ActionOptions(form: f),
                  ]),
                ),
                BottomAction(label: f.draft ? 'Approve' : 'Save', busy: _saving, onPressed: f.targetOk && f.nameOk && (f.draft || f.changed) ? _save : null),
              ]),
            ),
          );
        },
      );
}

class _Part extends StatelessWidget {
  const _Part({required this.label, required this.value, required this.icon, required this.onTap});
  final String label;
  final String value;
  final AppIconData icon;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => ListTile(
        leading: AppIcon(icon, size: 22, color: RiftColors.accentText),
        title: Text(value, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text(label, style: const TextStyle(fontSize: 12.5, color: RiftColors.textDim)),
        trailing: const AppIcon(AppIcons.chevronRight, size: 18, color: RiftColors.textDim),
        onTap: onTap,
      );
}
