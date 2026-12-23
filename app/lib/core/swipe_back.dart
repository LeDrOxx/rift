import 'package:material_ui/material_ui.dart';

/// Turns off the iOS edge swipe-back while [disabled] (e.g. on a live preview,
/// where swipes from the edge belong to the device or page being controlled).
///
/// The back button and Android's back still leave: a vetoed pop is redone here.
class NoSwipeBack extends StatelessWidget {
  const NoSwipeBack({super.key, this.disabled = true, required this.child});
  final bool disabled;
  final Widget child;

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: !disabled,
        onPopInvokedWithResult: (didPop, result) {
          if (!didPop) Navigator.of(context).pop(result);
        },
        child: child,
      );
}
