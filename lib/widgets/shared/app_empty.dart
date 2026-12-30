import 'package:flutter/material.dart';

import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';

/// An empty directory or a search with no matching entries.
class AppEmpty extends StatelessWidget {
  const AppEmpty({
    super.key,
    required this.title,
    this.icon,
    this.description,
    this.action,
  });

  /// Explains which collection or query has no results.
  final String title;

  /// Optional visual cue for the current collection or filter.
  final IconData? icon;

  /// One useful next step when the title alone is insufficient.
  final String? description;

  /// Optional explicit action. Browsing the empty state has no side effects.
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    return Column(
      mainAxisSize: MainAxisSize.min,
      spacing: gap.xs,
      children: [
        if (icon case final graphic?)
          ExcludeSemantics(
            child: Icon(graphic, size: 24, color: spec.secondaryText),
          ),
        Text(title,
            textAlign: TextAlign.center,
            style: context.uiType(15, weight: FontWeight.w600)),
        if (description case final detail?)
          Text(detail,
              textAlign: TextAlign.center,
              style: context.uiType(13, color: spec.secondaryText)),
        if (action case final button?) button,
      ],
    );
  }
}
