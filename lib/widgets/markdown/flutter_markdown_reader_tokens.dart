import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/theme/app_typography.dart';
import 'package:flutter/material.dart';

/// Design tokens for the `flutter_markdown` Hybrid Reader surface.
///
/// These values intentionally serve only the `FlutterMarkdownImpl` path. They
/// keep long-form assistant answers readable while preserving the compact chat
/// density expected on phones.
class FlutterMarkdownReaderTokens {
  /// Builds the document-first styles used by completed assistant answers.
  static MarkdownReaderStyles build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.extension<AppThemeSpec>()!;
    final bodyColor = theme.colorScheme.onSurface;
    final secondaryColor = bodyColor.withValues(alpha: 0.82);
    final quoteBorderColor = colors.workflowRunning.withValues(alpha: 0.18);
    final quoteBackgroundColor = colors.assistantSurface.withValues(
      alpha: theme.brightness == Brightness.dark ? 0.28 : 0.18,
    );
    final markdownTokens = colors.markdown;
    final codeBlockBackgroundColor = markdownTokens.codeBlockBackground;
    final codePanelBackgroundColor = markdownTokens.codePanelBackground;

    return MarkdownReaderStyles(
      body: AppTypography.documentStyle(
        context: context,
        color: bodyColor,
        fontSize: 15,
        height: 1.52,
      ),
      secondaryBody: AppTypography.documentStyle(
        context: context,
        color: secondaryColor,
        fontSize: 13,
        height: 1.5,
      ),
      h1: AppTypography.documentStyle(
        context: context,
        color: bodyColor,
        fontSize: 21,
        height: 1.18,
        fontWeight: FontWeight.w500,
      ),
      h2: AppTypography.documentStyle(
        context: context,
        color: bodyColor,
        fontSize: 18,
        height: 1.2,
        fontWeight: FontWeight.w500,
      ),
      h3: AppTypography.documentStyle(
        context: context,
        color: bodyColor,
        fontSize: 16,
        height: 1.22,
        fontWeight: FontWeight.w500,
      ),
      quoteBackgroundColor: quoteBackgroundColor,
      quoteBorderColor: quoteBorderColor,
      codeBlockBackgroundColor: codeBlockBackgroundColor,
      codePanelBackgroundColor: codePanelBackgroundColor,
    );
  }
}

/// Typography and tone values consumed by `FlutterMarkdownImpl`.
class MarkdownReaderStyles {
  /// Default paragraph style for completed assistant Markdown answers.
  final TextStyle body;

  /// Secondary body style used by list markers and quiet side-note text.
  final TextStyle secondaryBody;

  /// Highest-level heading style used rarely in chat answers.
  final TextStyle h1;

  /// Primary section heading style for long-form answers.
  final TextStyle h2;

  /// Subsection heading style for local answer structure.
  final TextStyle h3;

  /// Background tone for quiet blockquote side notes.
  final Color quoteBackgroundColor;

  /// Left border tone for quiet blockquote side notes.
  final Color quoteBorderColor;

  /// Inner monospace canvas for fenced code blocks.
  final Color codeBlockBackgroundColor;

  /// Outer container background for fenced code blocks.
  final Color codePanelBackgroundColor;

  const MarkdownReaderStyles({
    required this.body,
    required this.secondaryBody,
    required this.h1,
    required this.h2,
    required this.h3,
    required this.quoteBackgroundColor,
    required this.quoteBorderColor,
    required this.codeBlockBackgroundColor,
    required this.codePanelBackgroundColor,
  });
}
