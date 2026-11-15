import 'package:flutter/material.dart';

/// VS Code Dark+ inspired palette.
class RiftColors {
  static const bg = Color(0xFF1E1E1E);
  static const sidebar = Color(0xFF252526);
  static const panel = Color(0xFF2D2D30);
  static const border = Color(0xFF3C3C3C);
  static const text = Color(0xFFCCCCCC);
  static const textDim = Color(0xFF8B8B8B);
  static const accent = Color(0xFF3794FF);
  static const button = Color(0xFF0E639C);
  static const added = Color(0xFF81B88B);
  static const removed = Color(0xFFC74E39);
  static const modified = Color(0xFFE2C08D);
  static const untracked = Color(0xFF73C991);
  static const addedBg = Color(0x2B4B8B3B);
  static const removedBg = Color(0x33B5332D);
  static const hunkBg = Color(0xFF253545);
  static const warning = Color(0xFFCCA700);
  static const error = Color(0xFFF14C4C);
  static const claude = Color(0xFFD97757);
}

const monoFont = 'Menlo';

ThemeData riftTheme() {
  final base = ThemeData.dark(useMaterial3: true);
  return base.copyWith(
    scaffoldBackgroundColor: RiftColors.bg,
    colorScheme: base.colorScheme.copyWith(
      primary: RiftColors.accent,
      secondary: RiftColors.claude,
      surface: RiftColors.sidebar,
      error: RiftColors.error,
    ),
    appBarTheme: const AppBarTheme(backgroundColor: RiftColors.sidebar, elevation: 0, scrolledUnderElevation: 0, centerTitle: false),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: RiftColors.sidebar,
      indicatorColor: RiftColors.button.withValues(alpha: 0.5),
      height: 62,
      labelTextStyle: WidgetStateProperty.all(const TextStyle(fontSize: 11)),
    ),
    dividerTheme: const DividerThemeData(color: RiftColors.border, space: 1, thickness: 1),
    cardTheme: const CardThemeData(color: RiftColors.sidebar, margin: EdgeInsets.zero),
    filledButtonTheme: FilledButtonThemeData(style: FilledButton.styleFrom(backgroundColor: RiftColors.button, foregroundColor: Colors.white)),
    inputDecorationTheme: const InputDecorationTheme(
      filled: true,
      fillColor: RiftColors.panel,
      border: OutlineInputBorder(borderSide: BorderSide(color: RiftColors.border)),
      enabledBorder: OutlineInputBorder(borderSide: BorderSide(color: RiftColors.border)),
      focusedBorder: OutlineInputBorder(borderSide: BorderSide(color: RiftColors.accent)),
      isDense: true,
    ),
    snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
  );
}

Color statusColor(String status) => switch (status) {
      'A' || '?' => RiftColors.untracked,
      'D' => RiftColors.removed,
      'R' => RiftColors.accent,
      _ => RiftColors.modified,
    };
