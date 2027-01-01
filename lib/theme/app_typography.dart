import 'package:flutter/material.dart';

import 'app_theme_spec.dart';
import 'document_font_preview_scope.dart';

/// Centralized typography roles for the chat experience.
///
/// We keep the product chrome on Anthropic Sans, while the document reader
/// layer uses a CJK-oriented fallback chain that can be tuned independently.
class AppTypography {
  static const String uiFontFamily = 'AnthropicSans';
  static const String codeFontFamily = 'JetBrainsMono';
  static const String _welcomeFontFamily = 'AIChatWelcomeSerif';

  /// Project-safe packaged CJK family used as the durable production fallback.
  static const String documentPackagedCjkFamily = 'NotoSansCJKSC';

  static const List<String> documentFontFallback = <String>[
    documentPackagedCjkFamily,
    'Noto Sans SC',
    'PingFang SC',
    'HarmonyOS Sans SC',
    'Hiragino Sans GB',
    'Microsoft YaHei',
    'Noto Sans CJK SC',
    'sans-serif',
  ];

  static List<FontVariation>? _variableWeightFor(
    String fontFamily,
    FontWeight? fontWeight,
  ) {
    if (fontFamily != uiFontFamily || fontWeight == null) {
      return null;
    }
    return <FontVariation>[FontVariation('wght', fontWeight.value.toDouble())];
  }

  static String resolveUiFontFamily(BuildContext context) {
    return DocumentFontPreviewScope.maybeOf(context)?.uiFontFamily ??
        Theme.of(context)
            .extension<AppThemeSpec>()
            ?.core
            .typography
            .uiFontFamily ??
        uiFontFamily;
  }

  static String resolveDocumentFontFamily(BuildContext context) {
    return DocumentFontPreviewScope.maybeOf(context)?.documentFontFamily ??
        Theme.of(context)
            .extension<AppThemeSpec>()
            ?.core
            .typography
            .documentFontFamily ??
        uiFontFamily;
  }

  static List<String> resolveDocumentFontFallback(BuildContext context) {
    return DocumentFontPreviewScope.maybeOf(context)?.documentFontFallback ??
        documentFontFallback;
  }

  /// Display face for the new-conversation greeting.
  ///
  /// The bundled serif includes the current greeting. Missing characters use
  /// the standard UI families so revised copy remains readable.
  static TextStyle welcomeStyle(BuildContext context, {required Color color}) {
    return TextStyle(
      fontFamily: _welcomeFontFamily,
      fontFamilyFallback: [
        resolveUiFontFamily(context),
        ...resolveDocumentFontFallback(context),
      ],
      color: color,
      fontSize: 30,
      fontWeight: FontWeight.w600,
      height: 1.3,
    );
  }

  static TextStyle documentStyle({
    BuildContext? context,
    required Color color,
    required double fontSize,
    required double height,
    FontWeight fontWeight = FontWeight.w400,
    FontStyle fontStyle = FontStyle.normal,
  }) {
    final fontFamily =
        context == null ? uiFontFamily : resolveDocumentFontFamily(context);
    return TextStyle(
      fontFamily: fontFamily,
      fontFamilyFallback: context == null
          ? documentFontFallback
          : resolveDocumentFontFallback(context),
      color: color,
      fontSize: fontSize,
      height: height,
      fontWeight: fontWeight,
      fontStyle: fontStyle,
      fontVariations: _variableWeightFor(fontFamily, fontWeight),
    );
  }

  static TextStyle uiStyle({
    BuildContext? context,
    required Color color,
    required double fontSize,
    required double height,
    FontWeight fontWeight = FontWeight.w400,
    FontStyle fontStyle = FontStyle.normal,
    double? letterSpacing,
  }) {
    final fontFamily =
        context == null ? uiFontFamily : resolveUiFontFamily(context);
    return TextStyle(
      fontFamily: fontFamily,
      fontFamilyFallback: context == null
          ? documentFontFallback
          : resolveDocumentFontFallback(context),
      color: color,
      fontSize: fontSize,
      height: height,
      fontWeight: fontWeight,
      fontStyle: fontStyle,
      fontVariations: _variableWeightFor(fontFamily, fontWeight),
      letterSpacing: letterSpacing,
    );
  }

  static TextStyle codeStyle({
    required Color color,
    required double fontSize,
    required double height,
    FontWeight fontWeight = FontWeight.w400,
  }) {
    return TextStyle(
      fontFamily: codeFontFamily,
      color: color,
      fontSize: fontSize,
      height: height,
      fontWeight: fontWeight,
    );
  }
}
