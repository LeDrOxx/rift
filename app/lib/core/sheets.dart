import 'package:material_ui/material_ui.dart';

import 'app_icons.dart';
import 'theme.dart';

/// Every question Rift asks comes up from the bottom as one of these sheets, never as a dialog:
/// - [confirm]: go ahead or not
/// - [chooseAction]: a few ways to go on, as buttons
/// - [pickOption]: one of several settings or modes, each with a line explaining it
/// - [askText]: something to type
/// Anything else that asks builds on [showRiftSheet] with a [SheetHeader] and [SheetButtons].

/// The frame they share: above the keyboard, scrolling when it doesn't fit (large text, small phones).
Future<T?> showRiftSheet<T>(BuildContext context, {required WidgetBuilder builder}) => showModalBottomSheet<T>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
        child: SafeArea(
          top: false,
          child: SingleChildScrollView(padding: const EdgeInsets.fromLTRB(12, 0, 12, 12), child: builder(ctx)),
        ),
      ),
    );

enum SheetActionStyle { primary, destructive, secondary }

typedef SheetAction = ({String label, VoidCallback? onPressed, SheetActionStyle style});

/// Full-width buttons, the main one first, closing with Cancel.
class SheetButtons extends StatelessWidget {
  const SheetButtons(this.actions, {super.key, this.cancel = true, this.cancelLabel = 'Cancel'});
  final List<SheetAction> actions;
  final bool cancel;
  final String cancelLabel;

  static const _size = Size.fromHeight(48);
  static final _shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(12));
  static const _label = TextStyle(fontSize: 15, fontWeight: FontWeight.w600);

  Widget _button(SheetAction a) => switch (a.style) {
        SheetActionStyle.primary => FilledButton(
            style: FilledButton.styleFrom(minimumSize: _size, shape: _shape, textStyle: _label),
            onPressed: a.onPressed,
            child: Text(a.label, textAlign: TextAlign.center),
          ),
        // Dark text: white isn't readable enough on this red.
        SheetActionStyle.destructive => FilledButton(
            style: FilledButton.styleFrom(minimumSize: _size, shape: _shape, textStyle: _label, backgroundColor: RiftColors.error, foregroundColor: RiftColors.bg),
            onPressed: a.onPressed,
            child: Text(a.label, textAlign: TextAlign.center),
          ),
        SheetActionStyle.secondary => OutlinedButton(
            style: OutlinedButton.styleFrom(minimumSize: _size, shape: _shape, textStyle: _label),
            onPressed: a.onPressed,
            child: Text(a.label, textAlign: TextAlign.center),
          ),
      };

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          for (final a in actions) Padding(padding: const EdgeInsets.only(bottom: 8), child: _button(a)),
          if (cancel)
            TextButton(
              style: TextButton.styleFrom(minimumSize: _size, shape: _shape, textStyle: _label, foregroundColor: RiftColors.textDim),
              onPressed: () => Navigator.pop(context),
              child: Text(cancelLabel),
            ),
        ]),
      );
}

/// Asks before doing something; false when cancelled or swiped away. [ok] says what will happen.
Future<bool> confirm(BuildContext context, String title, String body, {required String ok, bool destructive = false}) async =>
    await chooseAction<bool>(context, title: title, body: body, actions: [
      (label: ok, value: true, style: destructive ? SheetActionStyle.destructive : SheetActionStyle.primary),
    ]) ??
    false;

/// Offers a few ways to go on; null when cancelled or swiped away.
Future<T?> chooseAction<T>(BuildContext context, {required String title, String? body, required List<({String label, T value, SheetActionStyle style})> actions, bool cancel = true}) =>
    showRiftSheet<T>(
      context,
      builder: (ctx) => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SheetHeader(title: title, description: body),
        SheetButtons([for (final a in actions) (label: a.label, onPressed: () => Navigator.pop(ctx, a.value), style: a.style)], cancel: cancel),
      ]),
    );

typedef SheetOption<T> = ({T value, AppIconData? icon, String title, String subtitle});

/// Asks for one of [options]; null when closed without picking. [destructive] shows in red.
Future<T?> pickOption<T>(BuildContext context, {required String title, String? description, required T? current, T? destructive, required List<SheetOption<T>> options}) =>
    showRiftSheet<T>(
      context,
      builder: (ctx) => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SheetHeader(title: title, description: description),
        for (final o in options)
          OptionTile(
            icon: o.icon,
            title: o.title,
            subtitle: o.subtitle,
            selected: o.value == current,
            destructive: destructive != null && o.value == destructive,
            onTap: () => Navigator.pop(ctx, o.value),
          ),
      ]),
    );

/// Asks for text, optionally with a checkbox (on at first). Null when cancelled, or when left empty
/// without [allowEmpty].
Future<({String text, bool checked})?> askText(
  BuildContext context, {
  required String title,
  String? description,
  required String ok,
  String initial = '',
  String? hint,
  int maxLines = 1,
  String? check,
  bool allowEmpty = false,
  TextInputType? keyboardType,
}) =>
    showRiftSheet(
      context,
      builder: (_) => _TextSheet(
        title: title,
        description: description,
        ok: ok,
        initial: initial,
        hint: hint,
        maxLines: maxLines,
        check: check,
        allowEmpty: allowEmpty,
        keyboardType: keyboardType,
      ),
    );

class _TextSheet extends StatefulWidget {
  const _TextSheet({required this.title, this.description, required this.ok, required this.initial, this.hint, required this.maxLines, this.check, required this.allowEmpty, this.keyboardType});
  final String title;
  final String? description;
  final String ok;
  final String initial;
  final String? hint;
  final int maxLines;
  final String? check;
  final bool allowEmpty;
  final TextInputType? keyboardType;
  @override
  State<_TextSheet> createState() => _TextSheetState();
}

class _TextSheetState extends State<_TextSheet> {
  late final _text = TextEditingController(text: widget.initial);
  bool _checked = true;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _done() {
    final text = _text.text.trim();
    if (text.isEmpty && !widget.allowEmpty) return;
    Navigator.pop(context, (text: text, checked: _checked));
  }

  @override
  Widget build(BuildContext context) => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SheetHeader(title: widget.title, description: widget.description),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
          child: TextField(
            controller: _text,
            autofocus: true,
            autocorrect: widget.maxLines > 1,
            maxLines: widget.maxLines,
            minLines: 1,
            keyboardType: widget.keyboardType,
            decoration: InputDecoration(hintText: widget.hint),
            // Enter with nothing typed keeps the keyboard up.
            onEditingComplete: widget.maxLines == 1 ? _done : null,
          ),
        ),
        if (widget.check != null)
          CheckboxListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 12),
            value: _checked,
            title: Text(widget.check!),
            onChanged: (v) => setState(() => _checked = v ?? false),
          ),
        ListenableBuilder(
          listenable: _text,
          builder: (_, _) => SheetButtons([
            (label: widget.ok, onPressed: widget.allowEmpty || _text.text.trim().isNotEmpty ? _done : null, style: SheetActionStyle.primary),
          ]),
        ),
      ]);
}

class SheetHeader extends StatelessWidget {
  const SheetHeader({super.key, required this.title, this.description});
  final String title;
  final String? description;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Semantics(header: true, child: Text(title, style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700))),
          if (description != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(description!, style: const TextStyle(fontSize: 14, height: 1.4, color: RiftColors.textDim)),
            ),
        ]),
      );
}

class OptionTile extends StatelessWidget {
  const OptionTile({super.key, this.icon, required this.title, this.subtitle = '', this.selected = false, this.destructive = false, required this.onTap});
  final AppIconData? icon;
  final String title;
  final String subtitle;
  final bool selected;
  final bool destructive;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
        selected: selected,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Material(
            color: selected ? RiftColors.accentSoft : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: onTap,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  child: Row(children: [
                    if (icon != null) ...[AppIcon(icon, size: 22, color: destructive ? RiftColors.error : selected ? RiftColors.secondary : RiftColors.textDim), const SizedBox(width: 14)],
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(title, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: destructive ? RiftColors.error : selected ? RiftColors.secondary : RiftColors.text)),
                        if (subtitle.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Text(subtitle, style: const TextStyle(fontSize: 12.5, height: 1.35, color: RiftColors.textDim)),
                          ),
                      ]),
                    ),
                    const SizedBox(width: 10),
                    AppIcon(selected ? AppIcons.check : null, size: 20, color: RiftColors.accentText),
                  ]),
                ),
              ),
            ),
          ),
        ),
      );
}
