import 'package:flutter/material.dart';

import 'app_motion.dart';
import 'app_radius.dart';
import 'app_spacing.dart';
import 'app_typography.dart';

/// Single source of truth for an app theme family.
@immutable
class AppThemeSpec extends ThemeExtension<AppThemeSpec> {
  final String id;
  final String displayName;
  final Brightness brightness;
  final AppCoreTokens core;
  final AppSemanticTokens semantic;
  final MarkdownTokens markdown;

  const AppThemeSpec({
    required this.id,
    required this.displayName,
    required this.brightness,
    required this.core,
    required this.semantic,
    required this.markdown,
  });

  factory AppThemeSpec.light() => AppThemeSpec.claude();

  factory AppThemeSpec.dark() => AppThemeSpec.olivePaper();

  factory AppThemeSpec.claude() {
    // Warm neutral canvas, lifted paper, and a restrained terracotta accent.
    const surfaces = AppSurfaceSemanticTokens(
      pageBackground: Color(0xFFFCFBF9),
      panelBackground: Color(0xFFFFFFFF),
      readingSurface: Color(0xFFFCFBF9),
      userBubbleSurface: Color(0xFFF0EFEB),
      toolInlineSurface: Color(0xFFF1EFEA),
      toolResultSurface: Color(0xFFEAE8E2),
      dangerSurface: Color(0xFFFCF0ED),
      structuralSurface: Color(0xFFF1F0EB),
    );
    const text = AppTextSemanticTokens(
      primary: Color(0xFF22221F),
      secondary: Color(0xFF585752),
      tertiary: Color(0xFF6C6A64),
      inverse: Colors.white,
    );
    const state = AppStateSemanticTokens(
      running: Color(0xFFB75132),
      success: Color(0xFF397053),
      warning: Color(0xFF875715),
      error: Color(0xFFB3322C),
      info: Color(0xFF426789),
    );
    const chart = AppChartSemanticTokens(
      series1: Color(0xFFC76340),
      series2: Color(0xFF287369),
      series3: Color(0xFF6086B0),
      series4: Color(0xFFBD883C),
      series5: Color(0xFF8676A6),
      grid: Color(0xFFE8E7E2),
      axis: Color(0xFF6C6A64),
      highlight: Color(0xFF22221F),
    );
    const interactions = AppInteractionSemanticTokens(
      actionInk: Color(0xFF22221F),
      border: Color(0xFFDAD8D1),
      focus: Color(0xFFAC4C30),
      subtleBorder: Color(0xFFEAE8E2),
    );

    return AppThemeSpec(
      id: 'claude',
      displayName: 'Claude',
      brightness: Brightness.light,
      core: AppCoreTokens(
        typography: const AppTypographyTokens(
          uiFontFamily: 'AnthropicSans',
          documentFontFamily: AppTypography.uiFontFamily,
          codeFontFamily: 'JetBrainsMono',
          documentPackagedCjkFamily: AppTypography.documentPackagedCjkFamily,
          documentFontFallback: AppTypography.documentFontFallback,
        ),
        spacing: AppSpacing.base(),
        radius: AppRadius.base(),
        motion: AppMotion.base(),
        elevation: const AppElevationTokens(
          shadowColor: Color(0x1F000000),
        ),
        stroke: const AppStrokeTokens(
          thin: 1,
          medium: 1.2,
          strong: 1.5,
        ),
      ),
      semantic: const AppSemanticTokens(
        surfaces: surfaces,
        text: text,
        state: state,
        chart: chart,
        interaction: interactions,
      ),
      markdown: const MarkdownTokens(
        codeBlockBackground: Color(0xFFEEEDE8),
        codePanelBackground: Color(0xFFF4F3EF),
        codeForeground: Color(0xFF313633),
        copySuccessAccent: Color(0xFF397053),
      ),
    );
  }

  factory AppThemeSpec.olivePaper() {
    const surfaces = AppSurfaceSemanticTokens(
      pageBackground: Color(0xFFF5F7F4),
      panelBackground: Color(0xFFFEFFFD),
      readingSurface: Color(0xFFF5F7F4),
      userBubbleSurface: Color(0xFFE5ECE6),
      toolInlineSurface: Color(0xFFEAF0EA),
      toolResultSurface: Color(0xFFE1EAE2),
      dangerSurface: Color(0xFFFCF0ED),
      structuralSurface: Color(0xFFECF1EC),
    );
    const text = AppTextSemanticTokens(
      primary: Color(0xFF1E2924),
      secondary: Color(0xFF4C5B54),
      tertiary: Color(0xFF606E65),
      inverse: Colors.white,
    );
    const state = AppStateSemanticTokens(
      running: Color(0xFF30614E),
      success: Color(0xFF346949),
      warning: Color(0xFF835714),
      error: Color(0xFFB3342A),
      info: Color(0xFF3E6283),
    );
    const chart = AppChartSemanticTokens(
      series1: Color(0xFF387660),
      series2: Color(0xFF426B93),
      series3: Color(0xFFBB774E),
      series4: Color(0xFF8A779D),
      series5: Color(0xFFA78B3F),
      grid: Color(0xFFDDE5DE),
      axis: Color(0xFF606E65),
      highlight: Color(0xFF1E2924),
    );
    const interactions = AppInteractionSemanticTokens(
      actionInk: Color(0xFF326750),
      border: Color(0xFFCED9D0),
      focus: Color(0xFF326750),
      subtleBorder: Color(0xFFE2E8E2),
    );

    return AppThemeSpec(
      id: 'olive-paper',
      displayName: 'Olive Paper',
      brightness: Brightness.light,
      core: AppCoreTokens(
        typography: const AppTypographyTokens(
          uiFontFamily: 'AnthropicSans',
          documentFontFamily: AppTypography.uiFontFamily,
          codeFontFamily: 'JetBrainsMono',
          documentPackagedCjkFamily: AppTypography.documentPackagedCjkFamily,
          documentFontFallback: AppTypography.documentFontFallback,
        ),
        spacing: AppSpacing.base(),
        radius: AppRadius.base(),
        motion: AppMotion.base(),
        elevation: const AppElevationTokens(
          shadowColor: Color(0x1F000000),
        ),
        stroke: const AppStrokeTokens(
          thin: 1,
          medium: 1.2,
          strong: 1.5,
        ),
      ),
      semantic: const AppSemanticTokens(
        surfaces: surfaces,
        text: text,
        state: state,
        chart: chart,
        interaction: interactions,
      ),
      markdown: const MarkdownTokens(
        codeBlockBackground: Color(0xFFE7EDE7),
        codePanelBackground: Color(0xFFF1F4F0),
        codeForeground: Color(0xFF25342C),
        copySuccessAccent: Color(0xFF346949),
      ),
    );
  }

  static List<AppThemeSpec> builtInThemes() {
    return <AppThemeSpec>[
      AppThemeSpec.claude(),
      AppThemeSpec.olivePaper(),
    ];
  }

  static AppThemeSpec? resolveById(String id) {
    for (final theme in builtInThemes()) {
      if (theme.id == id) {
        return theme;
      }
    }
    return null;
  }

  static AppThemeSpec of(BuildContext context) {
    final theme = Theme.of(context);
    final spec = theme.extension<AppThemeSpec>();
    assert(spec != null, 'AppThemeSpec is missing from ThemeData.extensions');
    return spec!;
  }

  /// Elevated forms, menus, sheets and grouped content.
  Color get paper => semantic.surfaces.panelBackground;

  /// Ink buttons intentionally have stronger contrast than accent graphics.
  Color get actionInk => semantic.interaction.actionInk;

  Color get chatBackground => semantic.surfaces.pageBackground;
  Color get settingsPanelBackground => semantic.surfaces.panelBackground;
  Color get assistantSurface => semantic.surfaces.readingSurface;
  Color get userBubbleSurface => semantic.surfaces.userBubbleSurface;
  Color get toolWorkflowSurface => semantic.surfaces.toolInlineSurface;
  Color get structuredSurface => semantic.surfaces.structuralSurface;
  Color get toolOutcomeSurface => semantic.surfaces.toolResultSurface;
  Color get toolExceptionSurface => semantic.surfaces.dangerSurface;
  Color get primaryText => semantic.text.primary;
  Color get secondaryText => semantic.text.secondary;
  Color get divider => semantic.interaction.subtleBorder;
  Color get workflowRunning => semantic.state.running;
  Color get workflowSuccess => semantic.state.success;
  Color get workflowWarning => semantic.state.warning;

  @override
  ThemeExtension<AppThemeSpec> copyWith({
    String? id,
    String? displayName,
    Brightness? brightness,
    AppCoreTokens? core,
    AppSemanticTokens? semantic,
    MarkdownTokens? markdown,
  }) {
    return AppThemeSpec(
      id: id ?? this.id,
      displayName: displayName ?? this.displayName,
      brightness: brightness ?? this.brightness,
      core: core ?? this.core,
      semantic: semantic ?? this.semantic,
      markdown: markdown ?? this.markdown,
    );
  }

  AppThemeSpec withUiFontFamily(String uiFontFamily) {
    if (core.typography.uiFontFamily == uiFontFamily &&
        core.typography.documentFontFamily == uiFontFamily) {
      return this;
    }
    return AppThemeSpec(
      id: id,
      displayName: displayName,
      brightness: brightness,
      core: core.copyWith(
        typography: core.typography.copyWith(
          uiFontFamily: uiFontFamily,
          documentFontFamily: uiFontFamily,
        ),
      ),
      semantic: semantic,
      markdown: markdown,
    );
  }

  @override
  ThemeExtension<AppThemeSpec> lerp(
    covariant ThemeExtension<AppThemeSpec>? other,
    double t,
  ) {
    if (other is! AppThemeSpec) {
      return this;
    }
    return AppThemeSpec(
      id: t < 0.5 ? id : other.id,
      displayName: t < 0.5 ? displayName : other.displayName,
      brightness: t < 0.5 ? brightness : other.brightness,
      core: t < 0.5 ? core : other.core,
      semantic: semantic.lerp(other.semantic, t),
      markdown: markdown,
    );
  }
}

@immutable
class AppCoreTokens {
  final AppTypographyTokens typography;
  final AppSpacing spacing;
  final AppRadius radius;
  final AppMotion motion;
  final AppElevationTokens elevation;
  final AppStrokeTokens stroke;

  const AppCoreTokens({
    required this.typography,
    required this.spacing,
    required this.radius,
    required this.motion,
    required this.elevation,
    required this.stroke,
  });

  AppCoreTokens copyWith({
    AppTypographyTokens? typography,
    AppSpacing? spacing,
    AppRadius? radius,
    AppMotion? motion,
    AppElevationTokens? elevation,
    AppStrokeTokens? stroke,
  }) {
    return AppCoreTokens(
      typography: typography ?? this.typography,
      spacing: spacing ?? this.spacing,
      radius: radius ?? this.radius,
      motion: motion ?? this.motion,
      elevation: elevation ?? this.elevation,
      stroke: stroke ?? this.stroke,
    );
  }
}

@immutable
class AppTypographyTokens {
  final String uiFontFamily;
  final String documentFontFamily;
  final String codeFontFamily;
  final String documentPackagedCjkFamily;
  final List<String> documentFontFallback;

  const AppTypographyTokens({
    required this.uiFontFamily,
    required this.documentFontFamily,
    required this.codeFontFamily,
    required this.documentPackagedCjkFamily,
    required this.documentFontFallback,
  });

  AppTypographyTokens copyWith({
    String? uiFontFamily,
    String? documentFontFamily,
    String? codeFontFamily,
    String? documentPackagedCjkFamily,
    List<String>? documentFontFallback,
  }) {
    return AppTypographyTokens(
      uiFontFamily: uiFontFamily ?? this.uiFontFamily,
      documentFontFamily: documentFontFamily ?? this.documentFontFamily,
      codeFontFamily: codeFontFamily ?? this.codeFontFamily,
      documentPackagedCjkFamily:
          documentPackagedCjkFamily ?? this.documentPackagedCjkFamily,
      documentFontFallback: documentFontFallback ?? this.documentFontFallback,
    );
  }
}

@immutable
class AppElevationTokens {
  final Color shadowColor;

  const AppElevationTokens({required this.shadowColor});
}

@immutable
class AppStrokeTokens {
  final double thin;
  final double medium;
  final double strong;

  const AppStrokeTokens({
    required this.thin,
    required this.medium,
    required this.strong,
  });
}

@immutable
class AppSemanticTokens {
  final AppSurfaceSemanticTokens surfaces;
  final AppTextSemanticTokens text;
  final AppStateSemanticTokens state;
  final AppChartSemanticTokens chart;
  final AppInteractionSemanticTokens interaction;

  const AppSemanticTokens({
    required this.surfaces,
    required this.text,
    required this.state,
    required this.chart,
    required this.interaction,
  });

  AppSemanticTokens lerp(AppSemanticTokens other, double t) {
    return AppSemanticTokens(
      surfaces: surfaces.lerp(other.surfaces, t),
      text: text.lerp(other.text, t),
      state: state.lerp(other.state, t),
      chart: chart.lerp(other.chart, t),
      interaction: interaction.lerp(other.interaction, t),
    );
  }
}

@immutable
class AppSurfaceSemanticTokens {
  final Color pageBackground;
  final Color panelBackground;
  final Color readingSurface;
  final Color userBubbleSurface;
  final Color toolInlineSurface;
  final Color toolResultSurface;
  final Color dangerSurface;
  final Color structuralSurface;

  const AppSurfaceSemanticTokens({
    required this.pageBackground,
    required this.panelBackground,
    required this.readingSurface,
    required this.userBubbleSurface,
    required this.toolInlineSurface,
    required this.toolResultSurface,
    required this.dangerSurface,
    required this.structuralSurface,
  });

  AppSurfaceSemanticTokens lerp(AppSurfaceSemanticTokens other, double t) {
    return AppSurfaceSemanticTokens(
      pageBackground: Color.lerp(pageBackground, other.pageBackground, t)!,
      panelBackground: Color.lerp(panelBackground, other.panelBackground, t)!,
      readingSurface: Color.lerp(readingSurface, other.readingSurface, t)!,
      userBubbleSurface:
          Color.lerp(userBubbleSurface, other.userBubbleSurface, t)!,
      toolInlineSurface:
          Color.lerp(toolInlineSurface, other.toolInlineSurface, t)!,
      toolResultSurface:
          Color.lerp(toolResultSurface, other.toolResultSurface, t)!,
      dangerSurface: Color.lerp(dangerSurface, other.dangerSurface, t)!,
      structuralSurface:
          Color.lerp(structuralSurface, other.structuralSurface, t)!,
    );
  }
}

@immutable
class AppTextSemanticTokens {
  final Color primary;
  final Color secondary;
  final Color tertiary;
  final Color inverse;

  const AppTextSemanticTokens({
    required this.primary,
    required this.secondary,
    required this.tertiary,
    required this.inverse,
  });

  AppTextSemanticTokens lerp(AppTextSemanticTokens other, double t) {
    return AppTextSemanticTokens(
      primary: Color.lerp(primary, other.primary, t)!,
      secondary: Color.lerp(secondary, other.secondary, t)!,
      tertiary: Color.lerp(tertiary, other.tertiary, t)!,
      inverse: Color.lerp(inverse, other.inverse, t)!,
    );
  }
}

@immutable
class AppStateSemanticTokens {
  final Color running;
  final Color success;
  final Color warning;
  final Color error;
  final Color info;

  const AppStateSemanticTokens({
    required this.running,
    required this.success,
    required this.warning,
    required this.error,
    required this.info,
  });

  AppStateSemanticTokens lerp(AppStateSemanticTokens other, double t) {
    return AppStateSemanticTokens(
      running: Color.lerp(running, other.running, t)!,
      success: Color.lerp(success, other.success, t)!,
      warning: Color.lerp(warning, other.warning, t)!,
      error: Color.lerp(error, other.error, t)!,
      info: Color.lerp(info, other.info, t)!,
    );
  }
}

@immutable
class AppChartSemanticTokens {
  final Color series1;
  final Color series2;
  final Color series3;
  final Color series4;
  final Color series5;
  final Color grid;
  final Color axis;
  final Color highlight;

  const AppChartSemanticTokens({
    required this.series1,
    required this.series2,
    required this.series3,
    required this.series4,
    required this.series5,
    required this.grid,
    required this.axis,
    required this.highlight,
  });

  AppChartSemanticTokens lerp(AppChartSemanticTokens other, double t) {
    return AppChartSemanticTokens(
      series1: Color.lerp(series1, other.series1, t)!,
      series2: Color.lerp(series2, other.series2, t)!,
      series3: Color.lerp(series3, other.series3, t)!,
      series4: Color.lerp(series4, other.series4, t)!,
      series5: Color.lerp(series5, other.series5, t)!,
      grid: Color.lerp(grid, other.grid, t)!,
      axis: Color.lerp(axis, other.axis, t)!,
      highlight: Color.lerp(highlight, other.highlight, t)!,
    );
  }
}

@immutable
class AppInteractionSemanticTokens {
  /// High contrast ink for primary controls, independent of chart colors.
  final Color actionInk;
  final Color border;
  final Color focus;
  final Color subtleBorder;

  const AppInteractionSemanticTokens({
    required this.actionInk,
    required this.border,
    required this.focus,
    required this.subtleBorder,
  });

  AppInteractionSemanticTokens lerp(
    AppInteractionSemanticTokens other,
    double t,
  ) {
    return AppInteractionSemanticTokens(
      actionInk: Color.lerp(actionInk, other.actionInk, t)!,
      border: Color.lerp(border, other.border, t)!,
      focus: Color.lerp(focus, other.focus, t)!,
      subtleBorder: Color.lerp(subtleBorder, other.subtleBorder, t)!,
    );
  }
}

/// Markdown 阅读视图组件级 token。
///
/// 长答案 / 代码块表面色与主题强相关，集中收口在这里，避免阅读组件
/// 自行用 `Color(0x...)` 硬编码而无法跟随主题切换。
@immutable
class MarkdownTokens {
  /// 围栏代码块（fenced code block）内层文本所在的"纸面"色。
  final Color codeBlockBackground;

  /// 围栏代码块外层容器底色，用来在阅读流中形成一个轻微的卡片浮起感。
  final Color codePanelBackground;

  /// 代码块默认前景色（即 fenced code block 文字色）。
  final Color codeForeground;

  /// "已复制"等内联成功提示用的强调色（小图标 / 高亮文字）。
  final Color copySuccessAccent;

  const MarkdownTokens({
    required this.codeBlockBackground,
    required this.codePanelBackground,
    required this.codeForeground,
    required this.copySuccessAccent,
  });
}
