import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';

import '../contract/answer_ui_core_types.dart';

/// Semantic theme tokens for `packages/answer_ui`.
///
/// Ships with a warm Claude/shadcn-inspired light default and a matching dark
/// fallback so the package works standalone; host apps inject their own
/// [AnswerUiThemeData] via [AnswerUiTheme] to match app themes 1:1.
@immutable
class AnswerUiThemeData {
  const AnswerUiThemeData({
    required this.brightness,
    required this.paper,
    required this.surfaceSubtle,
    required this.surfaceMuted,
    required this.textPrimary,
    required this.textSecondary,
    required this.textTertiary,
    required this.textInverse,
    required this.border,
    required this.subtleBorder,
    required this.accent,
    required this.positive,
    required this.warning,
    required this.danger,
    required this.info,
    required this.chartPalette,
    required this.chartGrid,
    required this.chartAxis,
    this.spacingXs = 4,
    this.spacingSm = 8,
    this.spacingMd = 12,
    this.spacingLg = 16,
    this.spacingXl = 20,
    this.radiusSm = 8,
    this.radiusMd = 10,
    this.radiusLg = 14,
    this.motionInstant = const Duration(milliseconds: 90),
    this.motionQuick = const Duration(milliseconds: 160),
    this.motionStandard = const Duration(milliseconds: 240),
    this.uiFontFamily,
    this.documentFontFamily,
    this.codeFontFamily,
    this.fontFallback = const <String>[],
    this.strings = const AnswerUiStrings.zh(),
  });

  /// Default warm neutral light palette (Claude + shadcn/ui benchmark).
  factory AnswerUiThemeData.light() => const AnswerUiThemeData(
        brightness: Brightness.light,
        paper: Color(0xFFFFFFFF),
        surfaceSubtle: Color(0xFFF4F3EE),
        surfaceMuted: Color(0xFFEBE9E2),
        textPrimary: Color(0xFF22221F),
        textSecondary: Color(0xFF585752),
        textTertiary: Color(0xFF6C6A64),
        textInverse: Color(0xFFFFFFFF),
        border: Color(0xFFDAD8D1),
        subtleBorder: Color(0xFFEAE8E2),
        accent: Color(0xFFB5502E),
        positive: Color(0xFF397053),
        warning: Color(0xFF875715),
        danger: Color(0xFFB3322C),
        info: Color(0xFF426789),
        chartPalette: [
          Color(0xFFC76340),
          Color(0xFF287369),
          Color(0xFF6086B0),
          Color(0xFFBD883C),
          Color(0xFF8676A6),
          Color(0xFF5D7A4F),
        ],
        chartGrid: Color(0xFFE8E7E2),
        chartAxis: Color(0xFF6C6A64),
      );

  /// Matching dark fallback for standalone or dark-mode hosts.
  factory AnswerUiThemeData.dark() => const AnswerUiThemeData(
        brightness: Brightness.dark,
        paper: Color(0xFF1F1F1D),
        surfaceSubtle: Color(0xFF272724),
        surfaceMuted: Color(0xFF31312D),
        textPrimary: Color(0xFFF2F1EC),
        textSecondary: Color(0xFFB8B6AE),
        textTertiary: Color(0xFF93918A),
        textInverse: Color(0xFF181816),
        border: Color(0xFF3D3C37),
        subtleBorder: Color(0xFF2F2F2B),
        accent: Color(0xFFE07D5A),
        positive: Color(0xFF5EA880),
        warning: Color(0xFFD49A48),
        danger: Color(0xFFEB7A74),
        info: Color(0xFF7CA4C9),
        chartPalette: [
          Color(0xFFE07D5A),
          Color(0xFF4BA69A),
          Color(0xFF7CA4C9),
          Color(0xFFD49A48),
          Color(0xFFA796C9),
          Color(0xFF7FA36E),
        ],
        chartGrid: Color(0xFF32322E),
        chartAxis: Color(0xFF93918A),
      );

  final Brightness brightness;
  final Color paper;
  final Color surfaceSubtle;
  final Color surfaceMuted;
  final Color textPrimary;
  final Color textSecondary;
  final Color textTertiary;
  final Color textInverse;
  final Color border;
  final Color subtleBorder;
  final Color accent;
  final Color positive;
  final Color warning;
  final Color danger;
  final Color info;
  final List<Color> chartPalette;
  final Color chartGrid;
  final Color chartAxis;

  final double spacingXs;
  final double spacingSm;
  final double spacingMd;
  final double spacingLg;
  final double spacingXl;

  final double radiusSm;
  final double radiusMd;
  final double radiusLg;

  final Duration motionInstant;
  final Duration motionQuick;
  final Duration motionStandard;

  final String? uiFontFamily;
  final String? documentFontFamily;
  final String? codeFontFamily;
  final List<String> fontFallback;
  final AnswerUiStrings strings;

  double spacing(String? token) => switch (token) {
        'none' => 0,
        'xs' => spacingXs,
        'sm' => spacingSm,
        'lg' => spacingLg,
        'xl' => spacingXl,
        _ => spacingMd,
      };

  double radius(String? token) => switch (token) {
        'none' => 0,
        'sm' => radiusSm,
        'lg' => radiusLg,
        _ => radiusMd,
      };

  Color toneInk(String? tone) => switch (tone) {
        'muted' => textSecondary,
        'accent' => accent,
        'positive' => positive,
        'warning' => warning,
        'danger' => danger,
        'tip' => info,
        _ => textPrimary,
      };

  Color toneTintSurface(String? tone) {
    final base = switch (tone) {
      'accent' => accent,
      'positive' => positive,
      'warning' => warning,
      'danger' => danger,
      'tip' => info,
      _ => null,
    };
    if (base == null) return surfaceSubtle;
    return Color.alphaBlend(
      base.withValues(alpha: brightness == Brightness.dark ? 0.16 : 0.08),
      paper,
    );
  }

  Color toneBorder(String? tone) {
    final base = switch (tone) {
      'accent' => accent,
      'positive' => positive,
      'warning' => warning,
      'danger' => danger,
      'tip' => info,
      _ => null,
    };
    if (base == null) return subtleBorder;
    return base.withValues(alpha: brightness == Brightness.dark ? 0.36 : 0.24);
  }

  TextStyle uiStyle(
    double size, {
    Color? color,
    FontWeight weight = FontWeight.w400,
    bool tabular = false,
    double? height,
  }) =>
      TextStyle(
        fontFamily: uiFontFamily,
        fontFamilyFallback: fontFallback,
        fontSize: size,
        fontWeight: weight,
        height: height ?? (size >= 20 ? 1.24 : 1.42),
        color: color ?? textPrimary,
        fontFeatures: tabular ? const [FontFeature.tabularFigures()] : null,
      );

  TextStyle documentStyle(
    double size, {
    Color? color,
    FontWeight weight = FontWeight.w400,
  }) =>
      TextStyle(
        fontFamily: documentFontFamily ?? uiFontFamily,
        fontFamilyFallback: fontFallback,
        fontSize: size,
        fontWeight: weight,
        height: 1.5,
        color: color ?? textPrimary,
      );

  TextStyle codeStyle(double size, {Color? color}) => TextStyle(
        fontFamily: codeFontFamily,
        fontFamilyFallback: fontFallback,
        fontSize: size,
        height: 1.4,
        color: color ?? textPrimary,
        fontFeatures: const [FontFeature.tabularFigures()],
      );

  Duration motion(BuildContext context, Duration duration) =>
      MediaQuery.disableAnimationsOf(context) ? Duration.zero : duration;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is AnswerUiThemeData &&
        other.brightness == brightness &&
        other.paper == paper &&
        other.surfaceSubtle == surfaceSubtle &&
        other.surfaceMuted == surfaceMuted &&
        other.textPrimary == textPrimary &&
        other.textSecondary == textSecondary &&
        other.textTertiary == textTertiary &&
        other.textInverse == textInverse &&
        other.border == border &&
        other.subtleBorder == subtleBorder &&
        other.accent == accent &&
        other.positive == positive &&
        other.warning == warning &&
        other.danger == danger &&
        other.info == info &&
        listEquals(other.chartPalette, chartPalette) &&
        other.chartGrid == chartGrid &&
        other.chartAxis == chartAxis &&
        other.spacingXs == spacingXs &&
        other.spacingSm == spacingSm &&
        other.spacingMd == spacingMd &&
        other.spacingLg == spacingLg &&
        other.spacingXl == spacingXl &&
        other.radiusSm == radiusSm &&
        other.radiusMd == radiusMd &&
        other.radiusLg == radiusLg &&
        other.motionInstant == motionInstant &&
        other.motionQuick == motionQuick &&
        other.motionStandard == motionStandard &&
        other.uiFontFamily == uiFontFamily &&
        other.documentFontFamily == documentFontFamily &&
        other.codeFontFamily == codeFontFamily &&
        listEquals(other.fontFallback, fontFallback) &&
        other.strings == strings;
  }

  @override
  int get hashCode => Object.hashAll([
        brightness,
        paper,
        surfaceSubtle,
        surfaceMuted,
        textPrimary,
        textSecondary,
        textTertiary,
        textInverse,
        border,
        subtleBorder,
        accent,
        positive,
        warning,
        danger,
        info,
        Object.hashAll(chartPalette),
        chartGrid,
        chartAxis,
        spacingXs,
        spacingSm,
        spacingMd,
        spacingLg,
        spacingXl,
        radiusSm,
        radiusMd,
        radiusLg,
        motionInstant,
        motionQuick,
        motionStandard,
        uiFontFamily,
        documentFontFamily,
        codeFontFamily,
        Object.hashAll(fontFallback),
        strings,
      ]);
}

/// Scopes [AnswerUiThemeData] to an Answer UI subtree.
class AnswerUiTheme extends InheritedWidget {
  const AnswerUiTheme({
    super.key,
    required this.data,
    required super.child,
  });

  final AnswerUiThemeData data;

  static AnswerUiThemeData of(BuildContext context) {
    final inherited =
        context.dependOnInheritedWidgetOfExactType<AnswerUiTheme>();
    if (inherited != null) return inherited.data;
    final brightness = Theme.of(context).brightness;
    return brightness == Brightness.dark
        ? AnswerUiThemeData.dark()
        : AnswerUiThemeData.light();
  }

  @override
  bool updateShouldNotify(AnswerUiTheme oldWidget) => data != oldWidget.data;
}
