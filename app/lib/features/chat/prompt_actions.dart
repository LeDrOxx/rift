import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../../core/theme.dart';
import 'chat_controller.dart';
import 'rich_markdown.dart';
import '../../core/app_icons.dart';

enum ActionKind { primary, tonal, outlined, danger, dangerFilled, text }

/// A full-width, 48 px tall button used by the permission, plan and question cards.
class ActionButton extends StatelessWidget {
  const ActionButton({super.key, required this.label, required this.onTap, this.kind = ActionKind.outlined, this.subtitle, this.icon, this.busy = false});
  final String label;
  final String? subtitle;
  final AppIconData? icon;
  final ActionKind kind;
  final bool busy;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null && !busy;
    final (Color bg, Color fg, Color? line) = switch (kind) {
      ActionKind.primary => (RiftColors.accent, Colors.white, null),
      ActionKind.tonal => (RiftColors.accentSoft, RiftColors.secondary, null),
      ActionKind.outlined => (Colors.transparent, RiftColors.text, RiftColors.border),
      ActionKind.danger => (Colors.transparent, RiftColors.error, RiftColors.error.withValues(alpha: 0.5)),
      ActionKind.dangerFilled => (RiftColors.error, Colors.white, null),
      ActionKind.text => (Colors.transparent, RiftColors.textDim, null),
    };
    final color = enabled ? fg : fg.withValues(alpha: 0.4);
    return Material(
      color: enabled || kind == ActionKind.text || kind == ActionKind.outlined || kind == ActionKind.danger ? bg : bg.withValues(alpha: 0.4),
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: enabled
            ? () {
                HapticFeedback.selectionClick();
                onTap!();
              }
            : null,
        child: Container(
          constraints: const BoxConstraints(minHeight: 48),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: line == null ? null : BoxDecoration(borderRadius: BorderRadius.circular(10), border: Border.all(color: line)),
          child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            if (busy)
              Padding(padding: const EdgeInsets.only(right: 10), child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: fg)))
            else if (icon != null)
              Padding(padding: const EdgeInsets.only(right: 8), child: AppIcon(icon, size: 18, color: color)),
            Flexible(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Text(label, textAlign: TextAlign.center, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: color)),
                if (subtitle != null) Text(subtitle!, textAlign: TextAlign.center, style: TextStyle(fontSize: 11.5, color: color.withValues(alpha: 0.75))),
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}

/// Decides a pending permission or plan: `allow|always|deny`, an optional message, and (plans)
/// the permission mode Claude continues in.
typedef Decide = Future<void> Function(String decision, {String? message, String? mode});

/// What the user picked, shown on the card once it's decided.
String outcomeLabel(String decision, {String? mode, bool plan = false, bool feedback = false}) {
  if (decision == 'deny') return plan ? (feedback ? 'Feedback sent' : 'Rejected') : 'Denied';
  if (plan) return 'Approved${mode != null ? ' · ${modeLabel(mode)}' : ''}';
  return decision == 'always' ? "Allowed · won't ask again" : 'Allowed';
}

/// The plan's buttons: approve (into the user's usual mode or "ask before edits"), revise with
/// feedback, or reject. Used on the chat card and at the bottom of the full-screen plan.
class PlanActions extends StatefulWidget {
  const PlanActions({super.key, required this.onDecide, required this.defaultMode});
  final Decide onDecide;
  /// The mode a plain "Approve" continues in (the user's default, never `plan`).
  final String defaultMode;
  @override
  State<PlanActions> createState() => _PlanActionsState();
}

enum _PlanStep { choose, revise, reject }

class _PlanActionsState extends State<PlanActions> {
  final _feedback = TextEditingController();
  _PlanStep _step = _PlanStep.choose;
  String? _busy;

  @override
  void initState() {
    super.initState();
    _feedback.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _feedback.dispose();
    super.dispose();
  }

  Future<void> _go(String key, String decision, {String? message, String? mode}) async {
    if (_busy != null) return;
    setState(() => _busy = key);
    HapticFeedback.mediumImpact();
    try {
      await widget.onDecide(decision, message: message, mode: mode);
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    const gap = SizedBox(height: 8);
    switch (_step) {
      case _PlanStep.revise:
        final text = _feedback.text.trim();
        return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          TextField(
            controller: _feedback,
            autofocus: true,
            minLines: 2,
            maxLines: 6,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(hintText: 'What should change in the plan?'),
          ),
          gap,
          Row(children: [
            Expanded(child: ActionButton(label: 'Cancel', kind: ActionKind.text, onTap: _busy != null ? null : () => setState(() => _step = _PlanStep.choose))),
            const SizedBox(width: 8),
            Expanded(
              flex: 2,
              child: ActionButton(
                label: 'Send feedback',
                icon: AppIcons.send,
                kind: ActionKind.primary,
                busy: _busy == 'revise',
                onTap: text.isEmpty ? null : () => _go('revise', 'deny', message: text),
              ),
            ),
          ]),
        ]);
      case _PlanStep.reject:
        return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Text('Stop and discard this plan?', style: TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 2),
          const Text('Claude stops and waits for new instructions.', style: TextStyle(fontSize: 12.5, color: RiftColors.textDim)),
          gap,
          Row(children: [
            Expanded(child: ActionButton(label: 'Keep it', kind: ActionKind.outlined, onTap: _busy != null ? null : () => setState(() => _step = _PlanStep.choose))),
            const SizedBox(width: 8),
            Expanded(
              child: ActionButton(
                label: 'Reject plan',
                kind: ActionKind.dangerFilled,
                busy: _busy == 'reject',
                onTap: () => _go('reject', 'deny', message: 'The user rejected the plan. Stop and wait for new instructions.'),
              ),
            ),
          ]),
        ]);
      case _PlanStep.choose:
        final def = widget.defaultMode;
        // The second approve offers the other common choice to the default.
        final alt = def == 'default' ? 'acceptEdits' : 'default';
        return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          ActionButton(
            label: 'Approve',
            subtitle: 'then: ${modeLabel(def)}',
            icon: AppIcons.check,
            kind: ActionKind.primary,
            busy: _busy == 'approve',
            onTap: () => _go('approve', 'allow', mode: def),
          ),
          gap,
          ActionButton(
            label: alt == 'default' ? 'Approve, ask before each edit' : 'Approve, edit automatically',
            kind: ActionKind.tonal,
            busy: _busy == 'approve-alt',
            onTap: () => _go('approve-alt', 'allow', mode: alt),
          ),
          gap,
          Row(children: [
            Expanded(child: ActionButton(label: 'Revise…', icon: AppIcons.edit, kind: ActionKind.outlined, onTap: _busy != null ? null : () => setState(() => _step = _PlanStep.revise))),
            const SizedBox(width: 8),
            Expanded(child: ActionButton(label: 'Reject', icon: AppIcons.close, kind: ActionKind.danger, onTap: _busy != null ? null : () => setState(() => _step = _PlanStep.reject))),
          ]),
        ]);
    }
  }
}

/// The plan on its own screen, easier to read than inside a chat card, with the same buttons.
class PlanReviewScreen extends StatefulWidget {
  const PlanReviewScreen({super.key, required this.plan, required this.chat, required this.item, this.onDecide, required this.defaultMode});
  final String plan;
  final ChatController chat;
  final ChatItem item;
  /// Null once the plan is decided: the screen is then read-only.
  final Decide? onDecide;
  final String defaultMode;

  static Future<void> open(BuildContext context, {required String plan, required ChatController chat, required ChatItem item, Decide? onDecide, required String defaultMode}) =>
      Navigator.of(context).push(MaterialPageRoute(fullscreenDialog: true, builder: (_) => PlanReviewScreen(plan: plan, chat: chat, item: item, onDecide: onDecide, defaultMode: defaultMode)));

  @override
  State<PlanReviewScreen> createState() => _PlanReviewScreenState();
}

class _PlanReviewScreenState extends State<PlanReviewScreen> {
  bool _closing = false;

  @override
  void initState() {
    super.initState();
    widget.chat.addListener(_onChat);
  }

  @override
  void dispose() {
    widget.chat.removeListener(_onChat);
    super.dispose();
  }

  /// Decided elsewhere (another screen, the computer): nothing left to do here.
  void _onChat() {
    if (widget.onDecide != null && widget.item.resolution != null) _close();
  }

  void _close() {
    if (_closing || !mounted) return;
    _closing = true;
    Navigator.of(context).maybePop();
  }

  @override
  Widget build(BuildContext context) {
    final decide = widget.onDecide;
    return Scaffold(
      appBar: AppBar(title: const Text('Plan')),
      body: SelectionArea(
        child: ListView(padding: const EdgeInsets.fromLTRB(18, 8, 18, 24), children: [RichMarkdown(text: widget.plan, chat: widget.chat, ownSelection: false)]),
      ),
      bottomNavigationBar: decide == null || widget.item.resolution != null
          ? null
          : SafeArea(
              child: Container(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                decoration: const BoxDecoration(color: RiftColors.sidebar, border: Border(top: BorderSide(color: RiftColors.border))),
                child: PlanActions(
                  defaultMode: widget.defaultMode,
                  onDecide: (d, {message, mode}) async {
                    await decide(d, message: message, mode: mode);
                    _close();
                  },
                ),
              ),
            ),
    );
  }
}
