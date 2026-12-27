import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/theme/app_radius.dart';
import 'package:ai_chat/theme/app_spacing.dart';
import 'package:ai_chat/theme/app_typography.dart';
import 'package:flutter/material.dart';

/// Compact user bubble used as a question anchor in the chat timeline.
class UserAnchorBubble extends StatelessWidget {
  final String text;

  const UserAnchorBubble({
    super.key,
    required this.text,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).extension<AppThemeSpec>()!;
    final spacing = Theme.of(context).extension<AppSpacing>()!;
    final radius = Theme.of(context).extension<AppRadius>()!;

    return LayoutBuilder(builder: (context, box) {
      return Align(
        alignment: Alignment.centerRight,
        child: Container(
          constraints:
              BoxConstraints(maxWidth: (box.maxWidth * .88).clamp(0, 468)),
          padding: EdgeInsets.symmetric(
              horizontal: spacing.lg, vertical: spacing.sm),
          decoration: BoxDecoration(
            color: colors.userBubbleSurface,
            borderRadius: BorderRadius.circular(radius.lg + spacing.xxs),
          ),
          child: Text(text,
              style: AppTypography.documentStyle(
                  context: context,
                  color: colors.primaryText,
                  fontSize: 15,
                  height: 23 / 15)),
        ),
      );
    });
  }
}
