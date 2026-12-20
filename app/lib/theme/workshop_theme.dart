import 'dart:ui' show FontFeature;

import 'package:flutter/material.dart';

/// Technical monospace typography helper enforcing tabular numerals
/// (`FontFeature.tabularFigures()`) so high-frequency PID values, CAN IDs,
/// DTC codes, and voltage readouts never jitter horizontally.
TextStyle monoStyle({
  double fontSize = 13,
  FontWeight fontWeight = FontWeight.w500,
  Color? color,
  double? height,
  double? letterSpacing,
}) {
  return TextStyle(
    fontFamily: 'JetBrains Mono',
    fontFamilyFallback: const [
      'Fira Code',
      'SF Mono',
      'Cascadia Code',
      'Consolas',
      'monospace',
    ],
    fontSize: fontSize,
    fontWeight: fontWeight,
    color: color,
    height: height,
    letterSpacing: letterSpacing,
    fontFeatures: const [FontFeature.tabularFigures()],
  );
}

/// Semantic workshop color palette supporting both Garage Dark (default)
/// and Daylight High-Contrast (WCAG AAA outdoor sunlight mode).
@immutable
class WorkshopColors extends ThemeExtension<WorkshopColors> {
  final Color surfaceBase;
  final Color surfaceCard;
  final Color surfaceElevated;
  final Color surfaceInset;
  final Color borderSubtle;
  final Color borderActive;
  final Color textPrimary;
  final Color textSecondary;
  final Color accentCobalt;
  final Color statusOk;
  final Color statusOkBg;
  final Color statusWarn;
  final Color statusWarnBg;
  final Color statusFault;
  final Color statusFaultBg;
  final Color statusBus;
  final Color statusBusBg;
  final Color statusCaution;
  final Color statusCautionBg;
  final Color statusMuted;
  final Color statusMutedBg;

  const WorkshopColors({
    required this.surfaceBase,
    required this.surfaceCard,
    required this.surfaceElevated,
    required this.surfaceInset,
    required this.borderSubtle,
    required this.borderActive,
    required this.textPrimary,
    required this.textSecondary,
    required this.accentCobalt,
    required this.statusOk,
    required this.statusOkBg,
    required this.statusWarn,
    required this.statusWarnBg,
    required this.statusFault,
    required this.statusFaultBg,
    required this.statusBus,
    required this.statusBusBg,
    required this.statusCaution,
    required this.statusCautionBg,
    required this.statusMuted,
    required this.statusMutedBg,
  });

  /// Garage Dark palette — restrained neutral obsidian surfaces, single cobalt accent.
  static const WorkshopColors dark = WorkshopColors(
    surfaceBase: Color(0xFF0E1013),
    surfaceCard: Color(0xFF15181D),
    surfaceElevated: Color(0xFF1C2027),
    surfaceInset: Color(0xFF1C2027),
    borderSubtle: Color(0xFF242933),
    borderActive: Color(0xFF343B48),
    textPrimary: Color(0xFFF3F4F6),
    textSecondary: Color(0xFF9CA3AF),
    accentCobalt: Color(0xFF3B82F6),
    statusOk: Color(0xFF22C55E),
    statusOkBg: Color(0xFF14221B),
    statusWarn: Color(0xFFEAB308),
    statusWarnBg: Color(0xFF231F13),
    statusFault: Color(0xFFEF4444),
    statusFaultBg: Color(0xFF251517),
    statusBus: Color(0xFF3B82F6),
    statusBusBg: Color(0xFF141D2B),
    statusCaution: Color(0xFFEAB308),
    statusCautionBg: Color(0xFF231F13),
    statusMuted: Color(0xFF6B7280),
    statusMutedBg: Color(0xFF1C2027),
  );

  /// Daylight High-Contrast palette — crisp neutral paper surfaces for direct sunlight.
  static const WorkshopColors light = WorkshopColors(
    surfaceBase: Color(0xFFF7F8FA),
    surfaceCard: Color(0xFFFFFFFF),
    surfaceElevated: Color(0xFFF1F3F6),
    surfaceInset: Color(0xFFF1F3F6),
    borderSubtle: Color(0xFFE2E6EC),
    borderActive: Color(0xFFC5CCD6),
    textPrimary: Color(0xFF111827),
    textSecondary: Color(0xFF4B5563),
    accentCobalt: Color(0xFF2563EB),
    statusOk: Color(0xFF16A34A),
    statusOkBg: Color(0xFFEDF7F0),
    statusWarn: Color(0xFFCA8A04),
    statusWarnBg: Color(0xFFFCF7E8),
    statusFault: Color(0xFFDC2626),
    statusFaultBg: Color(0xFFFBEEEE),
    statusBus: Color(0xFF2563EB),
    statusBusBg: Color(0xFFEFF4FF),
    statusCaution: Color(0xFFD97706),
    statusCautionBg: Color(0xFFFCF5EA),
    statusMuted: Color(0xFF6B7280),
    statusMutedBg: Color(0xFFF1F3F6),
  );

  @override
  WorkshopColors copyWith({
    Color? surfaceBase,
    Color? surfaceCard,
    Color? surfaceElevated,
    Color? surfaceInset,
    Color? borderSubtle,
    Color? borderActive,
    Color? textPrimary,
    Color? textSecondary,
    Color? accentCobalt,
    Color? statusOk,
    Color? statusOkBg,
    Color? statusWarn,
    Color? statusWarnBg,
    Color? statusFault,
    Color? statusFaultBg,
    Color? statusBus,
    Color? statusBusBg,
    Color? statusCaution,
    Color? statusCautionBg,
    Color? statusMuted,
    Color? statusMutedBg,
  }) {
    return WorkshopColors(
      surfaceBase: surfaceBase ?? this.surfaceBase,
      surfaceCard: surfaceCard ?? this.surfaceCard,
      surfaceElevated: surfaceElevated ?? this.surfaceElevated,
      surfaceInset: surfaceInset ?? this.surfaceInset,
      borderSubtle: borderSubtle ?? this.borderSubtle,
      borderActive: borderActive ?? this.borderActive,
      textPrimary: textPrimary ?? this.textPrimary,
      textSecondary: textSecondary ?? this.textSecondary,
      accentCobalt: accentCobalt ?? this.accentCobalt,
      statusOk: statusOk ?? this.statusOk,
      statusOkBg: statusOkBg ?? this.statusOkBg,
      statusWarn: statusWarn ?? this.statusWarn,
      statusWarnBg: statusWarnBg ?? this.statusWarnBg,
      statusFault: statusFault ?? this.statusFault,
      statusFaultBg: statusFaultBg ?? this.statusFaultBg,
      statusBus: statusBus ?? this.statusBus,
      statusBusBg: statusBusBg ?? this.statusBusBg,
      statusCaution: statusCaution ?? this.statusCaution,
      statusCautionBg: statusCautionBg ?? this.statusCautionBg,
      statusMuted: statusMuted ?? this.statusMuted,
      statusMutedBg: statusMutedBg ?? this.statusMutedBg,
    );
  }

  @override
  WorkshopColors lerp(ThemeExtension<WorkshopColors>? other, double t) {
    if (other is! WorkshopColors) return this;
    return WorkshopColors(
      surfaceBase: Color.lerp(surfaceBase, other.surfaceBase, t)!,
      surfaceCard: Color.lerp(surfaceCard, other.surfaceCard, t)!,
      surfaceElevated: Color.lerp(surfaceElevated, other.surfaceElevated, t)!,
      surfaceInset: Color.lerp(surfaceInset, other.surfaceInset, t)!,
      borderSubtle: Color.lerp(borderSubtle, other.borderSubtle, t)!,
      borderActive: Color.lerp(borderActive, other.borderActive, t)!,
      textPrimary: Color.lerp(textPrimary, other.textPrimary, t)!,
      textSecondary: Color.lerp(textSecondary, other.textSecondary, t)!,
      accentCobalt: Color.lerp(accentCobalt, other.accentCobalt, t)!,
      statusOk: Color.lerp(statusOk, other.statusOk, t)!,
      statusOkBg: Color.lerp(statusOkBg, other.statusOkBg, t)!,
      statusWarn: Color.lerp(statusWarn, other.statusWarn, t)!,
      statusWarnBg: Color.lerp(statusWarnBg, other.statusWarnBg, t)!,
      statusFault: Color.lerp(statusFault, other.statusFault, t)!,
      statusFaultBg: Color.lerp(statusFaultBg, other.statusFaultBg, t)!,
      statusBus: Color.lerp(statusBus, other.statusBus, t)!,
      statusBusBg: Color.lerp(statusBusBg, other.statusBusBg, t)!,
      statusCaution: Color.lerp(statusCaution, other.statusCaution, t)!,
      statusCautionBg: Color.lerp(statusCautionBg, other.statusCautionBg, t)!,
      statusMuted: Color.lerp(statusMuted, other.statusMuted, t)!,
      statusMutedBg: Color.lerp(statusMutedBg, other.statusMutedBg, t)!,
    );
  }
}

/// Convenience accessor for [WorkshopColors] on any [BuildContext].
extension WorkshopThemeContext on BuildContext {
  WorkshopColors get workshopColors =>
      Theme.of(this).extension<WorkshopColors>() ?? WorkshopColors.dark;
}

/// Factory for the dual PP2000 workshop themes.
class WorkshopTheme {
  WorkshopTheme._();

  static ThemeData garageDark() => _buildTheme(
        brightness: Brightness.dark,
        colors: WorkshopColors.dark,
      );

  static ThemeData daylightHighContrast() => _buildTheme(
        brightness: Brightness.light,
        colors: WorkshopColors.light,
      );

  static ThemeData _buildTheme({
    required Brightness brightness,
    required WorkshopColors colors,
  }) {
    final isDark = brightness == Brightness.dark;
    final colorScheme = ColorScheme(
      brightness: brightness,
      primary: colors.accentCobalt,
      onPrimary: Colors.white,
      primaryContainer: isDark ? const Color(0xFF172554) : const Color(0xFFDBEAFE),
      onPrimaryContainer: isDark ? const Color(0xFFBFDBFE) : const Color(0xFF1E3A8A),
      secondary: colors.accentCobalt,
      onSecondary: Colors.white,
      secondaryContainer: colors.surfaceInset,
      onSecondaryContainer: colors.textPrimary,
      tertiary: colors.statusWarn,
      onTertiary: Colors.white,
      tertiaryContainer: colors.statusWarnBg,
      onTertiaryContainer: colors.statusWarn,
      error: colors.statusFault,
      onError: Colors.white,
      errorContainer: colors.statusFaultBg,
      onErrorContainer: colors.statusFault,
      surface: colors.surfaceCard,
      onSurface: colors.textPrimary,
      surfaceContainerHighest: colors.surfaceElevated,
      onSurfaceVariant: colors.textSecondary,
      outline: colors.borderSubtle,
      outlineVariant: colors.borderActive,
      shadow: Colors.black,
      scrim: Colors.black,
      inverseSurface: isDark ? const Color(0xFFF3F4F6) : const Color(0xFF111827),
      onInverseSurface: isDark ? const Color(0xFF111827) : const Color(0xFFF3F4F6),
      inversePrimary: colors.accentCobalt,
    );

    final baseTextTheme = isDark
        ? ThemeData.dark(useMaterial3: true).textTheme
        : ThemeData.light(useMaterial3: true).textTheme;

    final textTheme = baseTextTheme
        .apply(
          fontFamily: 'Inter',
          bodyColor: colors.textPrimary,
          displayColor: colors.textPrimary,
        )
        .copyWith(
          headlineSmall: TextStyle(
            fontFamily: 'Inter',
            fontSize: 19,
            fontWeight: FontWeight.w600,
            letterSpacing: -0.2,
            height: 1.25,
            color: colors.textPrimary,
          ),
          titleMedium: TextStyle(
            fontFamily: 'Inter',
            fontSize: 14.5,
            fontWeight: FontWeight.w600,
            height: 1.3,
            color: colors.textPrimary,
          ),
          bodyMedium: TextStyle(
            fontFamily: 'Inter',
            fontSize: 13.5,
            fontWeight: FontWeight.w400,
            height: 1.45,
            color: colors.textPrimary,
          ),
          bodySmall: TextStyle(
            fontFamily: 'Inter',
            fontSize: 12.5,
            fontWeight: FontWeight.w400,
            height: 1.35,
            color: colors.textSecondary,
          ),
          labelSmall: TextStyle(
            fontFamily: 'Inter',
            fontSize: 11,
            fontWeight: FontWeight.w600,
            height: 1.1,
            letterSpacing: 0.4,
            color: colors.statusMuted,
          ),
        );

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: colors.surfaceBase,
      canvasColor: colors.surfaceCard,
      dividerColor: colors.borderSubtle,
      textTheme: textTheme,
      extensions: [colors],
      appBarTheme: AppBarTheme(
        backgroundColor: colors.surfaceCard,
        foregroundColor: colors.textPrimary,
        elevation: 0,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
      ),
      dividerTheme: DividerThemeData(
        color: colors.borderSubtle,
        thickness: 1,
        space: 1,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: colors.surfaceCard,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: colors.borderSubtle),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: colors.accentCobalt,
          foregroundColor: Colors.white,
          minimumSize: const Size(44, 38),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          textStyle: const TextStyle(
            fontFamily: 'Inter',
            fontSize: 13,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(44, 38),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          side: BorderSide(color: colors.borderSubtle),
          foregroundColor: colors.textPrimary,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          textStyle: const TextStyle(
            fontFamily: 'Inter',
            fontSize: 13,
            fontWeight: FontWeight.w500,
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          minimumSize: const Size(40, 36),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          foregroundColor: colors.textSecondary,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          textStyle: const TextStyle(
            fontFamily: 'Inter',
            fontSize: 13,
            fontWeight: FontWeight.w500,
          ),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: colors.surfaceInset,
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(color: colors.borderSubtle),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(color: colors.borderSubtle),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(color: colors.accentCobalt, width: 1.2),
        ),
        hintStyle: TextStyle(color: colors.statusMuted, fontSize: 13),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: colors.surfaceInset,
        selectedColor: colors.accentCobalt.withAlpha(isDark ? 36 : 24),
        side: BorderSide(color: colors.borderSubtle),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        labelStyle: TextStyle(
          fontFamily: 'Inter',
          fontSize: 12,
          fontWeight: FontWeight.w500,
          color: colors.textPrimary,
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: colors.surfaceCard,
        indicatorColor: colors.surfaceInset,
        surfaceTintColor: Colors.transparent,
        height: 62,
        iconTheme: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return IconThemeData(
            size: 20,
            color: selected ? colors.textPrimary : colors.textSecondary,
          );
        }),
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return TextStyle(
            fontFamily: 'Inter',
            fontSize: 11,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
            color: selected ? colors.textPrimary : colors.textSecondary,
          );
        }),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: colors.surfaceCard,
        contentTextStyle: TextStyle(color: colors.textPrimary, fontSize: 13),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: BorderSide(color: colors.borderSubtle),
        ),
      ),
    );
  }
}
