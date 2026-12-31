import 'package:ai_chat/theme/app_theme_context.dart';
import 'package:ai_chat/theme/app_typography.dart';
import 'package:flutter/material.dart';

/// Semantic UI text roles converged across pages, panels, rows, and badges.
///
/// Long-form Markdown answers keep their own reading scale in
/// `FlutterMarkdownReaderTokens`.
enum AppTextRole {
  /// Primary top-level page and drawer titles.
  pageTitle(22, 1.25, FontWeight.w600),

  /// Focal entity or identity names on detail / overview headers.
  heroTitle(19, 1.25, FontWeight.w600),

  /// Bottom sheet and modal dialog titles.
  sheetTitle(17, 1.30, FontWeight.w600),

  /// Group/section headings and composer body input.
  sectionTitle(16, 1.35, FontWeight.w600),

  /// Settings rows, menu items, and directory titles.
  rowTitle(15, 1.40, FontWeight.w500),

  /// Standard UI body copy, form values, and button labels.
  body(14, 1.40, FontWeight.w400),

  /// Supporting descriptions, inline summaries, and helper text.
  caption(13, 1.40, FontWeight.w400),

  /// Compact badges, top bar model name, timestamps, and metadata chips.
  micro(12, 1.35, FontWeight.w500);

  const AppTextRole(this.fontSize, this.height, this.defaultWeight);

  final double fontSize;
  final double height;
  final FontWeight defaultWeight;
}

/// Cross-feature typography and interaction defaults derived from the active theme.
extension AppControlStyle on BuildContext {
  /// Respect system motion preferences for custom transitions.
  Duration motionDuration(Duration duration) =>
      MediaQuery.disableAnimationsOf(this) ? Duration.zero : duration;

  /// Semantic UI text style with tabular numerals for stable alignment.
  TextStyle uiText(
    AppTextRole role, {
    Color? color,
    FontWeight? weight,
    double? height,
  }) =>
      AppTypography.uiStyle(
        context: this,
        color: color ?? appThemeSpec.primaryText,
        fontSize: role.fontSize,
        height: height ?? role.height,
        fontWeight: weight ?? role.defaultWeight,
      ).copyWith(fontFeatures: const [FontFeature.tabularFigures()]);

  /// Numeric helper aligned to the semantic UI scale.
  /// Prefer [uiText] with an [AppTextRole] for new call sites.
  TextStyle uiType(double size,
          {Color? color, FontWeight weight = FontWeight.w400}) =>
      AppTypography.uiStyle(
        context: this,
        color: color ?? appThemeSpec.primaryText,
        fontSize: size,
        height: size >= 19 ? 1.25 : 1.4,
        fontWeight: weight,
      ).copyWith(fontFeatures: const [FontFeature.tabularFigures()]);

  /// Section heading for controls, menus and grouped content.
  TextStyle get sectionTitle => uiText(AppTextRole.sectionTitle);

  /// Supporting labels, axis ticks and captions.
  TextStyle get captionStyle => uiText(
        AppTextRole.caption,
        color: appThemeSpec.semantic.text.tertiary,
      );
}
