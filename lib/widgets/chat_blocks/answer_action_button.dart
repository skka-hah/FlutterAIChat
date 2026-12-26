import 'package:ai_chat/theme/app_control_style.dart';
import 'package:ai_chat/theme/app_theme_context.dart';
import 'package:ai_chat/widgets/shared/app_press_feedback.dart';
import 'package:flutter/material.dart';

/// Quiet, icon-only action shared by answers and inline results.
class AnswerActionButton extends StatelessWidget {
  const AnswerActionButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.copied = false,
  });

  /// Also names the button for screen readers.
  final String tooltip;
  final IconData icon;
  final VoidCallback? onPressed;
  final bool copied;

  @override
  Widget build(BuildContext context) {
    final colors = context.appThemeSpec;
    final duration = context.motionDuration(colors.core.motion.quick);
    return AppPressFeedback(
      enabled: onPressed != null,
      child: IconButton(
        tooltip: tooltip,
        onPressed: onPressed,
        style: IconButton.styleFrom(
          minimumSize: const Size.square(44),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          foregroundColor:
              copied ? colors.markdown.copySuccessAccent : colors.secondaryText,
        ),
        icon: AnimatedSwitcher(
          duration: duration,
          child: Icon(copied ? Icons.check_rounded : icon,
              key: ValueKey(copied), size: 18),
        ),
      ),
    );
  }
}
