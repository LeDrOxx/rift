import 'package:material_ui/material_ui.dart';

/// Rift palette: neutral dark surfaces, indigo accent (#6E72BD), lavender secondary (#E2D5EB).
/// Mirrored in `vscode/webview/style.css` so the app and the extension match.
class RiftColors {
  static const bg = Color(0xFF16161A);
  static const sidebar = Color(0xFF1D1D22); // raised surface: cards, bars
  static const panel = Color(0xFF25252B); // inputs, code
  static const border = Color(0xFF303038);
  static const text = Color(0xFFECEAF2);
  static const textDim = Color(0xFF9D9BA9);

  static const accent = Color(0xFF6E72BD); // fills: buttons, focus, active dots
  static const accentText = Color(0xFFA9ACE6); // accent as text/icon on dark (AA contrast)
  static const secondary = Color(0xFFE2D5EB); // highlights on dark surfaces
  static const accentSoft = Color(0x296E72BD); // tinted surface (16%)
  static const button = accent;

  static const added = Color(0xFF7FC89A);
  static const removed = Color(0xFFE5776B);
  static const modified = Color(0xFFE2C08D);
  static const untracked = Color(0xFF7FC89A);
  static const addedBg = Color(0x2648B06E);
  static const removedBg = Color(0x29D2564A);
  static const addedWord = Color(0x5548B06E);
  static const removedWord = Color(0x60D2564A);
  static const hunkBg = Color(0xFF23253A);
  static const warning = Color(0xFFE0B341);
  // The blob while a reply is on its way fades between these two.
  static const workingWarm = Color(0xFFFF8548);
  static const workingCool = Color(0xFF7E76E2);
  static const error = Color(0xFFEF6B6B);
}

const monoFont = 'Menlo';

ThemeData riftTheme() {
  final base = ThemeData.dark(useMaterial3: true);
  final radius = BorderRadius.circular(10);
  OutlineInputBorder outline(Color c, [double w = 1]) => OutlineInputBorder(borderRadius: radius, borderSide: BorderSide(color: c, width: w));
  return base.copyWith(
    scaffoldBackgroundColor: RiftColors.bg,
    canvasColor: RiftColors.bg,
    colorScheme: base.colorScheme.copyWith(
      primary: RiftColors.accent,
      onPrimary: Colors.white,
      primaryContainer: RiftColors.accentSoft,
      onPrimaryContainer: RiftColors.secondary,
      secondary: RiftColors.secondary,
      onSecondary: RiftColors.bg,
      surface: RiftColors.sidebar,
      onSurface: RiftColors.text,
      onSurfaceVariant: RiftColors.textDim,
      surfaceContainerHighest: RiftColors.panel,
      surfaceContainerHigh: RiftColors.panel,
      surfaceContainer: RiftColors.sidebar,
      outline: RiftColors.border,
      outlineVariant: RiftColors.border,
      error: RiftColors.error,
    ),
    textTheme: base.textTheme.apply(bodyColor: RiftColors.text, displayColor: RiftColors.text),
    iconTheme: const IconThemeData(color: RiftColors.textDim),
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: RiftColors.accentText,
      selectionColor: RiftColors.accent.withValues(alpha: 0.4),
      selectionHandleColor: RiftColors.accent,
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: RiftColors.bg,
      foregroundColor: RiftColors.text,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: RiftColors.text),
      shape: Border(bottom: BorderSide(color: RiftColors.border)),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: RiftColors.sidebar,
      indicatorColor: RiftColors.accentSoft,
      height: 62,
      iconTheme: WidgetStateProperty.resolveWith((s) => IconThemeData(size: 22, color: s.contains(WidgetState.selected) ? RiftColors.secondary : RiftColors.textDim)),
      labelTextStyle: WidgetStateProperty.resolveWith(
          (s) => TextStyle(fontSize: 11, fontWeight: s.contains(WidgetState.selected) ? FontWeight.w600 : FontWeight.w400, color: s.contains(WidgetState.selected) ? RiftColors.secondary : RiftColors.textDim)),
    ),
    tabBarTheme: const TabBarThemeData(
      labelColor: RiftColors.secondary,
      unselectedLabelColor: RiftColors.textDim,
      indicatorColor: RiftColors.accent,
      dividerColor: RiftColors.border,
    ),
    dividerTheme: const DividerThemeData(color: RiftColors.border, space: 1, thickness: 1),
    cardTheme: CardThemeData(
      color: RiftColors.sidebar,
      margin: EdgeInsets.zero,
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: radius, side: const BorderSide(color: RiftColors.border)),
    ),
    listTileTheme: const ListTileThemeData(iconColor: RiftColors.textDim, textColor: RiftColors.text),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: RiftColors.accent,
        foregroundColor: Colors.white,
        disabledBackgroundColor: RiftColors.panel,
        disabledForegroundColor: RiftColors.textDim,
        textStyle: const TextStyle(fontWeight: FontWeight.w600),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: RiftColors.text,
        side: const BorderSide(color: RiftColors.border),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
    ),
    textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(foregroundColor: RiftColors.accentText)),
    iconButtonTheme: IconButtonThemeData(style: IconButton.styleFrom(foregroundColor: RiftColors.textDim)),
    chipTheme: ChipThemeData(
      backgroundColor: RiftColors.panel,
      selectedColor: RiftColors.accentSoft,
      checkmarkColor: RiftColors.secondary,
      side: const BorderSide(color: RiftColors.border),
      labelStyle: const TextStyle(fontSize: 13, color: RiftColors.text),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
    ),
    progressIndicatorTheme: const ProgressIndicatorThemeData(color: RiftColors.accentText, linearTrackColor: RiftColors.panel),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? Colors.white : RiftColors.textDim),
      trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? RiftColors.accent : RiftColors.panel),
      trackOutlineColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? RiftColors.accent : RiftColors.border),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: RiftColors.panel,
      hintStyle: const TextStyle(color: RiftColors.textDim),
      border: outline(RiftColors.border),
      enabledBorder: outline(RiftColors.border),
      disabledBorder: outline(RiftColors.border),
      focusedBorder: outline(RiftColors.accent, 1.5),
      isDense: true,
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: RiftColors.sidebar,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: const BorderSide(color: RiftColors.border)),
    ),
    bottomSheetTheme: const BottomSheetThemeData(backgroundColor: RiftColors.sidebar, showDragHandle: true, dragHandleColor: RiftColors.border),
    popupMenuTheme: PopupMenuThemeData(color: RiftColors.panel, shape: RoundedRectangleBorder(borderRadius: radius, side: const BorderSide(color: RiftColors.border))),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: RiftColors.panel,
      contentTextStyle: const TextStyle(color: RiftColors.text),
      actionTextColor: RiftColors.accentText,
      shape: RoundedRectangleBorder(borderRadius: radius, side: const BorderSide(color: RiftColors.border)),
    ),
  );
}

Color statusColor(String status) => switch (status) {
      'A' || '?' => RiftColors.untracked,
      'D' => RiftColors.removed,
      'R' => RiftColors.accentText,
      _ => RiftColors.modified,
    };

/// Gives packages still built on `package:flutter/material.dart` (flutter_markdown_plus, xterm)
/// Rift's theme and localizations. Remove once they use `material_ui`.
class LegacyMaterialBridge extends StatelessWidget {
  const LegacyMaterialBridge({super.key, required this.child});
  final Widget child;

  @override
  // The bridge is deprecated only to mark it as temporary; it has no replacement.
  // ignore: deprecated_member_use
  Widget build(BuildContext context) => MaterialUiCompatibilityBridge(child: child);
}
