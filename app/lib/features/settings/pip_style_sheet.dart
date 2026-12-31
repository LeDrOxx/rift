import 'package:material_ui/material_ui.dart';

import '../../core/app_icons.dart';
import '../../core/pip.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import '../chat/pip_view.dart';

/// Asks how the floating window looks, showing each style as it really draws; null when closed
/// without picking.
Future<bool?> pickPipStyle(BuildContext context, {required bool minimal}) => showRiftSheet<bool>(context, builder: (_) => PipStyleSheet(minimal: minimal));

class PipStyleSheet extends StatefulWidget {
  const PipStyleSheet({super.key, required this.minimal});
  final bool minimal;
  @override
  State<PipStyleSheet> createState() => _PipStyleSheetState();
}

class _PipStyleSheetState extends State<PipStyleSheet> {
  static const _said = 'The total skipped the discount. I fixed it and I\'m running the tests to make sure.';
  final _since = DateTime.now().subtract(const Duration(seconds: 42));

  late final _detailed = PipSnapshot(
    title: 'shop', status: 'Running tests', tone: PipTone.working, since: _since, latest: 2, message: 1,
    rows: [
      pipRow(PipRowKind.user, 'The cart total is wrong', label: 'You'),
      pipRow(PipRowKind.tool, '', files: 'cart.dart', label: 'Read'),
      pipRow(PipRowKind.message, _said),
      pipRow(PipRowKind.tool, '', files: 'cart.dart', label: 'Edit', added: 12, removed: 3),
      pipRow(PipRowKind.step, '\$ flutter test', label: 'Run the tests', mono: true),
    ],
    changes: (label: '2 files', files: 'cart.dart\nprices.dart', added: 18, removed: 5),
  );
  late final _minimal = PipSnapshot(
    title: 'shop', status: 'Running tests', tone: PipTone.working, since: _since, latest: 1, message: 1, minimal: true,
    rows: [pipRow(PipRowKind.message, 'I\'ll check how the cart adds up.'), pipRow(PipRowKind.message, _said)],
  );

  @override
  Widget build(BuildContext context) => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const SheetHeader(title: 'Window style', description: 'What the floating chat window shows.'),
        _style(false, 'Detailed', 'Messages, each step, changed files and images.', _detailed),
        _style(true, 'Minimal', 'A smaller window with just the status and Claude\'s latest messages.', _minimal),
      ]);

  Widget _style(bool value, String title, String subtitle, PipSnapshot sample) {
    final selected = value == widget.minimal;
    final size = PipPainter.sizeOf(sample);
    return Semantics(
      selected: selected,
      button: true,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Material(
          color: selected ? RiftColors.accentSoft : Colors.transparent,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: BorderSide(color: selected ? RiftColors.accentText : RiftColors.border)),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => Navigator.pop(context, value),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 250),
                    child: DecoratedBox(
                      position: DecorationPosition.foreground,
                      decoration: BoxDecoration(borderRadius: BorderRadius.circular(12), border: Border.all(color: RiftColors.border)),
                      child: ClipRRect(borderRadius: BorderRadius.circular(12), child: AspectRatio(aspectRatio: size.aspectRatio, child: PipView(snapshot: sample))),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Row(children: [
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(title, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: selected ? RiftColors.secondary : RiftColors.text)),
                      const SizedBox(height: 2),
                      Text(subtitle, style: const TextStyle(fontSize: 12.5, height: 1.35, color: RiftColors.textDim)),
                    ]),
                  ),
                  const SizedBox(width: 10),
                  AppIcon(selected ? AppIcons.check : null, size: 20, color: RiftColors.accentText),
                ]),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}
