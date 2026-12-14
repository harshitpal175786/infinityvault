import 'package:material_ui/material_ui.dart';

/// Semantic color extension aligned with `frontend/src/styles/tokens.css`.
@immutable
class VaultColors extends ThemeExtension<VaultColors> {
  const VaultColors({
    required this.success,
    required this.successContainer,
    required this.warning,
    required this.warningContainer,
    required this.danger,
    required this.dangerContainer,
    required this.surfaceMuted,
  });

  final Color success;
  final Color successContainer;
  final Color warning;
  final Color warningContainer;
  final Color danger;
  final Color dangerContainer;
  final Color surfaceMuted;

  static const light = VaultColors(
    success: Color(0xFF3F8F66),
    successContainer: Color(0xFFEEFAF3),
    warning: Color(0xFF97743F),
    warningContainer: Color(0xFFFDF7EC),
    danger: Color(0xFFB4453F),
    dangerContainer: Color(0xFFFDF2F2),
    surfaceMuted: Color(0xFFF1F3F6),
  );

  static const dark = VaultColors(
    success: Color(0xFF7FD3A3),
    successContainer: Color(0xFF14261C),
    warning: Color(0xFFE0B478),
    warningContainer: Color(0xFF2A2318),
    danger: Color(0xFFF08A84),
    dangerContainer: Color(0xFF2C1A19),
    surfaceMuted: Color(0xFF212121),
  );

  @override
  VaultColors copyWith({
    Color? success,
    Color? successContainer,
    Color? warning,
    Color? warningContainer,
    Color? danger,
    Color? dangerContainer,
    Color? surfaceMuted,
  }) {
    return VaultColors(
      success: success ?? this.success,
      successContainer: successContainer ?? this.successContainer,
      warning: warning ?? this.warning,
      warningContainer: warningContainer ?? this.warningContainer,
      danger: danger ?? this.danger,
      dangerContainer: dangerContainer ?? this.dangerContainer,
      surfaceMuted: surfaceMuted ?? this.surfaceMuted,
    );
  }

  @override
  VaultColors lerp(ThemeExtension<VaultColors>? other, double t) {
    if (other is! VaultColors) return this;
    return VaultColors(
      success: Color.lerp(success, other.success, t)!,
      successContainer: Color.lerp(
        successContainer,
        other.successContainer,
        t,
      )!,
      warning: Color.lerp(warning, other.warning, t)!,
      warningContainer: Color.lerp(
        warningContainer,
        other.warningContainer,
        t,
      )!,
      danger: Color.lerp(danger, other.danger, t)!,
      dangerContainer: Color.lerp(dangerContainer, other.dangerContainer, t)!,
      surfaceMuted: Color.lerp(surfaceMuted, other.surfaceMuted, t)!,
    );
  }
}

class AppTheme {
  static ThemeData light() {
    const scheme = ColorScheme(
      brightness: Brightness.light,
      primary: Color(0xFF4250AF),
      onPrimary: Color(0xFFFFFFFF),
      primaryContainer: Color(0xFFE9EDFD),
      onPrimaryContainer: Color(0xFF2C3A86),
      secondary: Color(0xFF566088),
      onSecondary: Color(0xFFFFFFFF),
      secondaryContainer: Color(0xFFE8EBF0),
      onSecondaryContainer: Color(0xFF1B1F27),
      error: Color(0xFFB4453F),
      onError: Color(0xFFFFFFFF),
      errorContainer: Color(0xFFFDF2F2),
      onErrorContainer: Color(0xFF7D2723),
      surface: Color(0xFFFFFFFF),
      onSurface: Color(0xFF1B1F27),
      surfaceContainerHighest: Color(0xFFE8EBF0),
      onSurfaceVariant: Color(0xFF6B7381),
      outline: Color(0xFFDDE1E8),
      outlineVariant: Color(0xFFC4CAD4),
    );

    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: const Color(0xFFF7F8FA),
      appBarTheme: const AppBarTheme(
        backgroundColor: Color(0xFFF7F8FA),
        foregroundColor: Color(0xFF1B1F27),
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      cardTheme: CardThemeData(
        color: scheme.surface,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: const BorderSide(color: Color(0xFFDDE1E8)),
        ),
      ),
      extensions: const [VaultColors.light],
    );
  }

  static ThemeData dark() {
    const scheme = ColorScheme(
      brightness: Brightness.dark,
      primary: Color(0xFFACCBFA),
      onPrimary: Color(0xFF0A0A0A),
      primaryContainer: Color(0xFF1E2A3F),
      onPrimaryContainer: Color(0xFFC5DCFF),
      secondary: Color(0xFF8FA6CC),
      onSecondary: Color(0xFF0A0A0A),
      secondaryContainer: Color(0xFF212121),
      onSecondaryContainer: Color(0xFFE5E7EB),
      error: Color(0xFFF08A84),
      onError: Color(0xFF0A0A0A),
      errorContainer: Color(0xFF2C1A19),
      onErrorContainer: Color(0xFFF9D1CE),
      surface: Color(0xFF161616),
      onSurface: Color(0xFFE5E7EB),
      surfaceContainerHighest: Color(0xFF2B2B2B),
      onSurfaceVariant: Color(0xFF9AA1AB),
      outline: Color(0xFF2E2E2E),
      outlineVariant: Color(0xFF3D3D3D),
    );

    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: const Color(0xFF0A0A0A),
      appBarTheme: const AppBarTheme(
        backgroundColor: Color(0xFF0A0A0A),
        foregroundColor: Color(0xFFE5E7EB),
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      cardTheme: CardThemeData(
        color: scheme.surface,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: const BorderSide(color: Color(0xFF2E2E2E)),
        ),
      ),
      extensions: const [VaultColors.dark],
    );
  }
}
