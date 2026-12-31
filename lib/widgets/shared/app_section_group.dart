import 'package:flutter/material.dart';

import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import 'app_surface.dart';

/// Unified grouped paper section for settings overviews, directories, and forms.
class AppSectionGroup extends StatelessWidget {
  const AppSectionGroup({
    super.key,
    this.title,
    this.summary,
    this.headerTrailing,
    this.children,
    this.child,
    this.framed = true,
    this.contentPadding,
    this.showDividers = false,
  }) : assert((children != null) != (child != null));

  /// Quiet section label placed above the group surface.
  final String? title;

  /// Optional brief explanation beneath [title].
  final String? summary;

  /// Optional trailing badge or compact control aligned with [title].
  final Widget? headerTrailing;

  /// Vertically stacked rows sharing one surface.
  final List<Widget>? children;

  /// Single custom child such as a form block or toggle group.
  final Widget? child;

  /// Set false when the child already supplies its own item surfaces.
  final bool framed;

  /// Overrides default surface padding.
  final EdgeInsetsGeometry? contentPadding;

  /// Insert hairline dividers between adjacent [children].
  final bool showDividers;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final hasTitle = (title ?? '').trim().isNotEmpty;
    final hasSummary = (summary ?? '').trim().isNotEmpty;
    final hasHeader = hasTitle || hasSummary || headerTrailing != null;

    Widget content;
    if (children != null) {
      final list = children!;
      content = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < list.length; i++) ...[
            if (showDividers && i > 0)
              Divider(height: 1, thickness: 1, color: spec.divider),
            list[i],
          ],
        ],
      );
    } else {
      content = SizedBox(width: double.infinity, child: child);
    }

    final resolvedPadding = contentPadding ??
        (children != null
            ? EdgeInsets.symmetric(horizontal: gap.lg, vertical: gap.xs)
            : EdgeInsets.all(gap.lg));

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (hasHeader)
          Padding(
            padding: EdgeInsets.fromLTRB(gap.xs, 0, gap.xs, gap.xs),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (hasTitle || headerTrailing != null)
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      if (hasTitle)
                        Expanded(
                          child: Text(
                            title!.trim(),
                            style: context.uiText(
                              AppTextRole.caption,
                              color: spec.secondaryText,
                              weight: FontWeight.w500,
                            ),
                          ),
                        ),
                      if (headerTrailing != null) headerTrailing!,
                    ],
                  ),
                if (hasSummary) ...[
                  if (hasTitle) SizedBox(height: gap.xxs),
                  Text(
                    summary!.trim(),
                    style: context.uiText(
                      AppTextRole.caption,
                      color: spec.secondaryText,
                    ),
                  ),
                ],
              ],
            ),
          ),
        if (!framed)
          content
        else
          AppSurface(
            role: AppSurfaceRole.group,
            padding: resolvedPadding,
            child: content,
          ),
      ],
    );
  }
}
