import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../theme/app_control_style.dart';
import '../theme/app_theme_context.dart';
import '../theme/app_typography.dart';
import 'shared/app_toolbar_button.dart';

/// Shared surface used by code, command, and file-preview content blocks.
class TechnicalContentSurface extends StatelessWidget {
  final Widget child;
  final Widget? header;
  final EdgeInsetsGeometry? contentPadding;
  final Color? backgroundColor;
  final Color? headerBackgroundColor;

  const TechnicalContentSurface({
    super.key,
    required this.child,
    this.header,
    this.contentPadding,
    this.backgroundColor,
    this.headerBackgroundColor,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.appThemeSpec;
    final radius = colors.core.radius;
    final spacing = colors.core.spacing;

    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color:
            backgroundColor ?? colors.assistantSurface.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(radius.md),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (header != null)
            Container(
              width: double.infinity,
              padding: EdgeInsets.fromLTRB(
                spacing.sm,
                spacing.xxs + 1,
                spacing.sm,
                spacing.xxs + 1,
              ),
              decoration: BoxDecoration(
                color: headerBackgroundColor ??
                    colors.toolWorkflowSurface.withValues(alpha: 0.32),
                border: Border(
                  bottom: BorderSide(
                    color: colors.divider.withValues(alpha: 0.08),
                    width: 0.8,
                  ),
                ),
              ),
              child: header,
            ),
          Padding(
            padding: contentPadding ?? EdgeInsets.all(spacing.sm),
            child: child,
          ),
        ],
      ),
    );
  }
}

/// Lightweight technical-content label used in shared headers.
class TechnicalContentLabel extends StatelessWidget {
  final String text;

  const TechnicalContentLabel({
    super.key,
    required this.text,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.appThemeSpec;

    return Text(
      text,
      style: AppTypography.uiStyle(
        color: colors.secondaryText,
        context: context,
        fontSize: 12,
        height: 1.4,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.18,
      ),
    );
  }
}

/// Toggle for the source inspector. The host retains its preview and session.
class SourceViewToggle extends StatelessWidget {
  const SourceViewToggle({
    super.key,
    required this.showingSource,
    required this.returnLabel,
    required this.onToggle,
  });

  /// Whether the source is currently visible.
  final bool showingSource;

  /// Label for returning to the associated application or preview.
  final String returnLabel;

  /// Flip modes without navigating or reloading the document.
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) => AppToolbarButton(
        tooltip: showingSource ? returnLabel : '查看源码',
        icon: showingSource ? LucideIcons.eye : LucideIcons.code,
        onPressed: onToggle,
      );
}

/// Read-only, selectable source. The file label is for display only.
class SourceCodeView extends StatelessWidget {
  const SourceCodeView({super.key, required this.source, this.fileLabel});

  /// Original text retained for selection and copying.
  final String source;

  /// Optional workspace-relative label, never a host path.
  final String? fileLabel;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    if (source.trim().isEmpty) {
      return Center(child: Text('暂无可查看的源码', style: context.captionStyle));
    }
    return SingleChildScrollView(
      key: const PageStorageKey('document-source'),
      padding: EdgeInsets.symmetric(vertical: gap.xs),
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 840),
          child: TechnicalContentSurface(
            backgroundColor: spec.structuredSurface,
            header: fileLabel == null
                ? null
                : TechnicalContentLabel(text: fileLabel!),
            contentPadding: EdgeInsets.all(gap.md),
            child: SelectableText(
              source,
              style: AppTypography.codeStyle(
                color: spec.primaryText,
                fontSize: 13,
                height: 20 / 13,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
