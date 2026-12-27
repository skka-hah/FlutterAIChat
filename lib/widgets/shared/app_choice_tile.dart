import 'package:flutter/material.dart';

import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';

/// One exclusive preference with its consequence visible before selection.
class AppChoiceTile extends StatelessWidget {
  const AppChoiceTile({
    super.key,
    required this.title,
    this.detail,
    required this.selected,
    required this.onSelect,
  });

  final String title;
  final String? detail;
  final bool selected;
  final VoidCallback onSelect;

  @override
  Widget build(BuildContext context) {
    final colors = context.appThemeSpec;
    final gap = colors.core.spacing;
    final radius = BorderRadius.circular(colors.core.radius.lg);
    return Semantics(
      button: true,
      selected: selected,
      inMutuallyExclusiveGroup: true,
      child: Material(
        color: selected
            ? colors.workflowRunning.withValues(alpha: .10)
            : colors.structuredSurface.withValues(alpha: .65),
        borderRadius: radius,
        child: InkWell(
          onTap: onSelect,
          borderRadius: radius,
          child: Padding(
            padding: EdgeInsets.all(gap.lg),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title,
                          style: context.uiType(15, weight: FontWeight.w600)),
                      if (detail != null) ...[
                        SizedBox(height: gap.xxs),
                        Text(detail!,
                            style: context.uiType(13,
                                color: colors.secondaryText)),
                      ],
                    ],
                  ),
                ),
                SizedBox(width: gap.md),
                Icon(
                  selected ? Icons.check_circle_rounded : Icons.circle_outlined,
                  color: selected
                      ? colors.workflowRunning
                      : colors.semantic.interaction.border,
                  size: 18,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
