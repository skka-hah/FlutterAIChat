import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import 'app_icon.dart';
import 'app_press_feedback.dart';

/// A choice with optional supporting detail and a stable selection marker.
class AppChoiceTile extends StatelessWidget {
  const AppChoiceTile({
    super.key,
    required this.title,
    this.detail,
    required this.selected,
    required this.onSelect,
    this.compact = false,
    this.multiSelect = false,
    this.recommended = false,
  });

  final String title;
  final String? detail;
  final bool selected;

  /// A null callback keeps the submitted choice visible but read-only.
  final VoidCallback? onSelect;

  /// Use inside a shared surface to avoid a separate card for each option.
  final bool compact;

  /// Independent choices have checkbox visuals and semantics.
  final bool multiSelect;

  /// Explicit guidance from the question author, independent of selection.
  final bool recommended;

  @override
  Widget build(BuildContext context) {
    final colors = context.appThemeSpec;
    final gap = colors.core.spacing;
    final radius = BorderRadius.circular(
        compact ? colors.core.radius.md : colors.core.radius.lg);
    final marker = multiSelect
        ? selected
            ? LucideIcons.squareCheck
            : LucideIcons.square
        : compact
            ? selected
                ? LucideIcons.check
                : null
            : selected
                ? LucideIcons.circleCheck
                : LucideIcons.circle;
    final titleText = Text(title,
        style: context.uiType(15,
            weight: compact && !selected ? FontWeight.w500 : FontWeight.w600));
    return Semantics(
      enabled: onSelect != null,
      button: !multiSelect,
      selected: multiSelect ? null : selected,
      checked: multiSelect ? selected : null,
      inMutuallyExclusiveGroup: !multiSelect,
      child: AppPressFeedback(
        enabled: onSelect != null,
        pressedScale: 1,
        shape: RoundedRectangleBorder(borderRadius: radius),
        child: Material(
          animationDuration: context.motionDuration(colors.core.motion.quick),
          color: selected
              ? colors.workflowRunning.withValues(alpha: .10)
              : compact
                  ? Colors.transparent
                  : colors.structuredSurface.withValues(alpha: .65),
          borderRadius: radius,
          child: InkWell(
            onTap: onSelect,
            borderRadius: radius,
            highlightColor: Colors.transparent,
            child: Container(
              constraints: const BoxConstraints(minHeight: 44),
              padding: compact
                  ? EdgeInsets.symmetric(horizontal: gap.md, vertical: gap.sm)
                  : EdgeInsets.all(gap.lg),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (!recommended)
                          titleText
                        else
                          Wrap(
                            spacing: gap.xs,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              titleText,
                              Text('推荐',
                                  style: context.uiType(12,
                                      color: colors.workflowSuccess)),
                            ],
                          ),
                        if (detail?.isNotEmpty == true) ...[
                          SizedBox(height: gap.xxs),
                          Text(detail!,
                              style: context.uiType(13,
                                  color: colors.secondaryText)),
                        ],
                      ],
                    ),
                  ),
                  SizedBox(width: gap.md),
                  if (marker != null)
                    AppIcon(
                      marker,
                      color: selected
                          ? colors.semantic.interaction.focus
                          : colors.semantic.interaction.border,
                      size: AppIconSize.md,
                    )
                  else
                    const SizedBox.square(dimension: AppIconSize.md),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
