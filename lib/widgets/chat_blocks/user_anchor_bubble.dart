import 'package:ai_chat/theme/app_control_style.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/theme/app_radius.dart';
import 'package:ai_chat/theme/app_spacing.dart';
import 'package:ai_chat/theme/app_typography.dart';
import 'package:flutter/material.dart';

import '../shared/app_press_feedback.dart';

/// Compact user bubble used as a question anchor in the chat timeline.
class UserAnchorBubble extends StatelessWidget {
  final String text;

  /// Optional provenance visible above the message body.
  final String? originLabel;

  /// Shows press feedback when the surrounding row opens a long-press menu.
  final bool longPressFeedback;

  const UserAnchorBubble({
    super.key,
    required this.text,
    this.originLabel,
    this.longPressFeedback = false,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).extension<AppThemeSpec>()!;
    final spacing = Theme.of(context).extension<AppSpacing>()!;
    final radius = Theme.of(context).extension<AppRadius>()!;

    final label = originLabel;
    final body = Text(text,
        style: AppTypography.documentStyle(
            context: context,
            color: colors.primaryText,
            fontSize: 15,
            height: 23 / 15));
    final shape = BorderRadius.circular(radius.lg + spacing.xxs);
    return LayoutBuilder(builder: (context, box) {
      return Align(
        alignment: Alignment.centerRight,
        child: AppPressFeedback(
          enabled: longPressFeedback,
          pressedScale: 1,
          longPressOnly: true,
          shape: RoundedRectangleBorder(borderRadius: shape),
          child: Container(
            constraints:
                BoxConstraints(maxWidth: (box.maxWidth * .88).clamp(0, 468)),
            padding: EdgeInsets.symmetric(
                horizontal: spacing.lg, vertical: spacing.sm),
            decoration: BoxDecoration(
              color: colors.userBubbleSurface,
              borderRadius: shape,
            ),
            child: label == null
                ? body
                : MergeSemantics(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: spacing.xxs,
                      children: [
                        Text(
                          label,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style:
                              context.uiType(13, color: colors.secondaryText),
                        ),
                        body,
                      ],
                    ),
                  ),
                ),
        ),
      );
    });
  }
}
