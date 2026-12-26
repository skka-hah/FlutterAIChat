import 'package:ai_chat/theme/app_theme_context.dart';
import 'package:ai_chat/theme/app_typography.dart';
import 'package:flutter/material.dart';

/// Cross-feature typography and interaction defaults derived from the active theme.
extension AppControlStyle on BuildContext {
  /// Respect system motion preferences for custom transitions.
  Duration motionDuration(Duration duration) =>
      MediaQuery.disableAnimationsOf(this) ? Duration.zero : duration;

  /// Stable digit widths prevent horizontal jitter during a drag.
  TextStyle uiType(double size,
          {Color? color, FontWeight weight = FontWeight.w400}) =>
      AppTypography.uiStyle(
        context: this,
        color: color ?? appThemeSpec.primaryText,
        fontSize: size,
        height: size >= 20 ? 1.22 : 1.4,
        fontWeight: weight,
      ).copyWith(fontFeatures: const [FontFeature.tabularFigures()]);

  /// Section heading for controls, menus and grouped content.
  TextStyle get sectionTitle => uiType(16, weight: FontWeight.w600);

  /// Supporting labels, axis ticks and captions.
  TextStyle get captionStyle =>
      uiType(13, color: appThemeSpec.semantic.text.tertiary);
}
