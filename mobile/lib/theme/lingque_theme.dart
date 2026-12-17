import 'package:flutter/material.dart';

/// 灵雀设计令牌（深色主视觉，v2）
/// 与 docs/DESIGN-TOKENS.md、docs/prototype/index-v2.html 保持一致。
class LqColors {
  static const bg = Color(0xFF08090C);
  static const surface = Color(0xFF15171E);
  static const surfaceAlt = Color(0xFF111319);
  static const surfaceHigh = Color(0xFF1D2130);
  static const line = Color(0xFF242835);
  static const fg = Color(0xFFE9ECF3);
  static const dim = Color(0xFF8790A4);
  static const dim2 = Color(0xFF6B7385);
  static const accent = Color(0xFF4F7CFF);
  static const accent2 = Color(0xFF7C5CFF);
  static const success = Color(0xFF35C07A);
  static const warning = Color(0xFFD99A2B);
  static const danger = Color(0xFFE5544B);
  static const dangerBg = Color(0xFF2A1715);
  static const warningBg = Color(0xFF241C0E);
  static const infoBg = Color(0xFF16213D);

  static const brandGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [accent, accent2],
  );

  static const avatarGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [accent, accent2],
  );
}

ThemeData buildLingqueTheme() {
  const scheme = ColorScheme.dark(
    primary: LqColors.accent,
    onPrimary: Colors.white,
    secondary: LqColors.accent2,
    onSecondary: Colors.white,
    surface: LqColors.surface,
    onSurface: LqColors.fg,
    error: LqColors.danger,
    onError: Colors.white,
    outline: LqColors.line,
  );
  return ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    colorScheme: scheme,
    scaffoldBackgroundColor: LqColors.bg,
    canvasColor: LqColors.bg,
    appBarTheme: const AppBarTheme(
      backgroundColor: LqColors.bg,
      foregroundColor: LqColors.fg,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(
        fontSize: 18,
        fontWeight: FontWeight.w600,
        color: LqColors.fg,
      ),
      iconTheme: IconThemeData(color: LqColors.fg),
    ),
    cardTheme: CardThemeData(
      color: LqColors.surface,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: LqColors.line),
      ),
    ),
    dividerTheme: const DividerThemeData(color: LqColors.line, thickness: 1),
    listTileTheme: const ListTileThemeData(
      textColor: LqColors.fg,
      iconColor: LqColors.dim,
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: LqColors.surface,
      modalBackgroundColor: LqColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: LqColors.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      titleTextStyle: const TextStyle(
        fontSize: 17,
        fontWeight: FontWeight.w600,
        color: LqColors.fg,
      ),
      contentTextStyle: const TextStyle(fontSize: 14, color: LqColors.fg),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: LqColors.surface,
      hintStyle: const TextStyle(color: LqColors.dim2),
      labelStyle: const TextStyle(color: LqColors.dim),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: LqColors.line),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: LqColors.line),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: LqColors.accent, width: 1.2),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: LqColors.accent,
        foregroundColor: Colors.white,
        disabledBackgroundColor: const Color(0xFF3A4054),
        disabledForegroundColor: Colors.white54,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(foregroundColor: LqColors.accent),
    ),
    snackBarTheme: const SnackBarThemeData(
      backgroundColor: LqColors.surfaceHigh,
      contentTextStyle: TextStyle(color: LqColors.fg),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: LqColors.surface,
      indicatorColor: LqColors.accent.withAlpha(46),
      labelTextStyle: WidgetStateProperty.resolveWith((states) {
        final selected = states.contains(WidgetState.selected);
        return TextStyle(
          fontSize: 11,
          fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
          color: selected ? LqColors.accent : LqColors.dim,
        );
      }),
      iconTheme: WidgetStateProperty.resolveWith((states) {
        final selected = states.contains(WidgetState.selected);
        return IconThemeData(
          size: 22,
          color: selected ? LqColors.accent : LqColors.dim,
        );
      }),
    ),
  );
}
