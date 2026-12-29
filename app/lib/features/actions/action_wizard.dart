import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/app_icons.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import 'action_editor.dart';
import 'action_form.dart';
import 'action_steps.dart';

/// Adds an action by asking one question at a time.
class ActionWizard extends ConsumerStatefulWidget {
  const ActionWizard({super.key});
  @override
  ConsumerState<ActionWizard> createState() => _ActionWizardState();
}

class _ActionWizardState extends ConsumerState<ActionWizard> {
  static const _steps = 4;
  static const _slide = Duration(milliseconds: 260);
  final _form = ActionForm();
  int _step = 0;
  bool _forward = true;
  bool _saving = false;

  /// While steps slide, a second tap must not answer the next question.
  Timer? _moving;

  @override
  void dispose() {
    _moving?.cancel();
    _form.dispose();
    super.dispose();
  }

  void _go(int step) {
    if (step < 0 || step >= _steps || _moving != null) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _forward = step > _step;
      _step = step;
      _moving = Timer(_slide, () => setState(() => _moving = null));
    });
  }

  void _next() => _go(_step + 1);

  Future<void> _close() async {
    // Only what took typing is worth a question.
    final typed = _form.script.text.trim().isNotEmpty;
    if (typed && !await confirm(context, 'Discard this action?', "What you wrote isn't saved.", ok: 'Discard', destructive: true)) return;
    if (mounted) Navigator.pop(context);
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    final ok = await saveActionForm(context, ref, _form);
    if (!mounted) return;
    setState(() => _saving = false);
    if (!ok) return;
    unawaited(HapticFeedback.mediumImpact());
    final name = _form.name.text.trim();
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(duration: const Duration(seconds: 2), content: Text('"$name" is ready')));
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: false,
        onPopInvokedWithResult: (done, _) {
          if (!done) _step > 0 ? _go(_step - 1) : _close();
        },
        child: ListenableBuilder(
          listenable: _form,
          builder: (context, _) => Scaffold(
            body: SafeArea(
              bottom: false,
              child: Column(children: [
                _Progress(step: _step, of: _steps, onBack: _step > 0 ? () => _go(_step - 1) : null, onClose: _close),
                Expanded(
                  child: IgnorePointer(
                    ignoring: _moving != null,
                    child: AnimatedSwitcher(
                      duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : _slide,
                      transitionBuilder: (child, a) {
                        final from = (child.key == ValueKey(_step)) == _forward ? 0.25 : -0.25;
                        return FadeTransition(
                          opacity: a,
                          child: SlideTransition(position: Tween(begin: Offset(from, 0), end: Offset.zero).animate(CurvedAnimation(parent: a, curve: Curves.easeOutCubic)), child: child),
                        );
                      },
                      child: KeyedSubtree(
                        key: ValueKey(_step),
                        child: switch (_step) {
                          0 => GoalStep(form: _form, onDone: _next),
                          1 => TargetStep(form: _form, onDone: _next),
                          2 => LookStep(form: _form, onDone: _next),
                          _ => OptionsStep(form: _form),
                        },
                      ),
                    ),
                  ),
                ),
                if (_step > 1 || (_step == 1 && TargetStep.needsButton(_form)))
                  BottomAction(
                    label: _step == _steps - 1 ? 'Add action' : 'Continue',
                    busy: _saving,
                    onPressed: switch (_step) { 1 => _form.targetOk, 2 => _form.nameOk, _ => true } ? (_step == _steps - 1 ? _save : _next) : null,
                  ),
              ]),
            ),
          ),
        ),
      );
}

class _Progress extends StatelessWidget {
  const _Progress({required this.step, required this.of, required this.onBack, required this.onClose});
  final int step;
  final int of;
  final VoidCallback? onBack;
  final VoidCallback onClose;
  @override
  Widget build(BuildContext context) => SizedBox(
        height: 56,
        child: Row(children: [
          SizedBox(width: 56, child: onBack == null ? null : IconButton(tooltip: 'Back', icon: const AppIcon(AppIcons.arrowLeft, size: 22), onPressed: onBack)),
          Expanded(
            child: Semantics(
              label: 'Step ${step + 1} of $of',
              child: Row(children: [
                for (var i = 0; i < of; i++)
                  Expanded(
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 260),
                      height: 4,
                      margin: const EdgeInsets.symmetric(horizontal: 3),
                      decoration: BoxDecoration(borderRadius: BorderRadius.circular(2), color: i <= step ? RiftColors.accent : RiftColors.border),
                    ),
                  ),
              ]),
            ),
          ),
          SizedBox(width: 56, child: IconButton(tooltip: 'Close', icon: const AppIcon(AppIcons.close, size: 22), onPressed: onClose)),
        ]),
      );
}

/// The one button that moves things on, above the keyboard.
class BottomAction extends StatelessWidget {
  const BottomAction({super.key, required this.label, required this.onPressed, this.busy = false});
  final String label;
  final VoidCallback? onPressed;
  final bool busy;
  @override
  Widget build(BuildContext context) => Container(
        decoration: const BoxDecoration(color: RiftColors.bg, border: Border(top: BorderSide(color: RiftColors.border))),
        padding: EdgeInsets.fromLTRB(20, 12, 20, 12 + MediaQuery.paddingOf(context).bottom),
        child: SizedBox(
          width: double.infinity,
          child: FilledButton(
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50), textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14))),
            onPressed: busy ? null : onPressed,
            child: busy ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)) : Text(label),
          ),
        ),
      );
}
