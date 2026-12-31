import 'package:flutter/material.dart';

import '../widgets/shared/app_icon.dart';
import 'app_component_theme.dart';
import 'app_theme_spec.dart';

/// Central app theme entry point.
class AppTheme {
  static ThemeData light() {
    return fromSpec(AppThemeSpec.light());
  }

  static ThemeData dark() {
    return fromSpec(AppThemeSpec.dark());
  }

  static ThemeData fromSpec(AppThemeSpec spec) {
    final colorScheme = (spec.brightness == Brightness.dark
            ? const ColorScheme.dark()
            : const ColorScheme.light())
        .copyWith(
      primary: spec.actionInk,
      error: spec.semantic.state.error,
      onError: spec.semantic.text.inverse,
      surfaceContainerLowest: spec.paper,
      surfaceContainerLow: spec.chatBackground,
      surfaceContainer: spec.structuredSurface,
      surfaceContainerHigh: spec.userBubbleSurface,
      surfaceContainerHighest: spec.toolOutcomeSurface,
      onSurfaceVariant: spec.secondaryText,
      outline: spec.semantic.interaction.border,
      primaryContainer: spec.structuredSurface,
      onPrimaryContainer: spec.primaryText,
      secondaryContainer: spec.userBubbleSurface,
      onSecondaryContainer: spec.primaryText,
      surfaceTint: Colors.transparent,
      secondary: spec.workflowSuccess,
      surface: spec.assistantSurface,
      onSurface: spec.primaryText,
      onPrimary: Colors.white,
      onSecondary: Colors.white,
      outlineVariant: spec.divider,
    );

    final base = ThemeData(
      useMaterial3: true,
      fontFamily: spec.core.typography.uiFontFamily,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: spec.chatBackground,
      textTheme: (spec.brightness == Brightness.dark
              ? Typography.whiteMountainView
              : Typography.blackMountainView)
          .apply(
        bodyColor: spec.primaryText,
        displayColor: spec.primaryText,
      ),
      canvasColor: spec.settingsPanelBackground,
      splashFactory: NoSplash.splashFactory,
      // Fallback for native ink. Shared controls draw press feedback with
      // AppPressFeedback at the same strength from pointer down.
      highlightColor: spec.primaryText.withValues(alpha: .12),
      hoverColor: spec.primaryText.withValues(alpha: .04),
      focusColor: spec.semantic.interaction.focus.withValues(alpha: .1),
      dividerColor: spec.divider,
      iconTheme: IconThemeData(color: spec.primaryText, size: AppIconSize.md),
      appBarTheme: AppBarTheme(
        backgroundColor: Colors.transparent,
        foregroundColor: spec.primaryText,
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      extensions: <ThemeExtension<dynamic>>[
        spec,
        spec.core.spacing,
        spec.core.radius,
        spec.core.motion,
      ],
    );
    return AppComponentTheme.apply(base, spec);
  }
}
