import 'package:flutter/material.dart';

import '../theme/app_control_style.dart';
import '../theme/app_theme_context.dart';
import 'shared/app_animated_icon.dart';
import 'shared/app_chat_icons.dart';
import 'shared/app_icon.dart';
import 'shared/app_press_feedback.dart';

/// The composer's fixed hit target and its send / stop transition.
/// The owner decides when a press is safe and handles the action.
class ComposerPrimaryButton extends StatelessWidget {
  const ComposerPrimaryButton({
    super.key,
    required this.showStop,
    required this.onPressed,
    this.tooltip,
  });

  /// Show the stop action instead of the send arrow.
  final bool showStop;

  /// Null while the current action is unavailable.
  final VoidCallback? onPressed;

  /// Describe a simulated press when showing this control in a preview.
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final colors = context.appThemeSpec;
    final motion = colors.core.motion;
    final duration = context.motionDuration(motion.quick);
    final primary = showStop ? AppChatIcon.stop : AppChatIcon.send;
    final enabled = onPressed != null;
    return Tooltip(
      message: tooltip ?? primary.label,
      child: AppPressFeedback(
        enabled: enabled,
        shape: const CircleBorder(),
        tintSize: const Size.square(36),
        tintColor: colors.semantic.text.inverse,
        child: SizedBox.square(
          dimension: 44,
          child: FilledButton(
            key: const ValueKey('chat-input-send-button'),
            style: FilledButton.styleFrom(
                    padding: EdgeInsets.zero,
                    minimumSize: const Size.square(36),
                    tapTargetSize: MaterialTapTargetSize.padded,
                    shape: const CircleBorder(),
                    backgroundColor: Colors.transparent,
                    disabledBackgroundColor: Colors.transparent,
                    elevation: 0,
                    foregroundColor: colors.semantic.text.inverse)
                .copyWith(
                    overlayColor: AppPressFeedback.inklessOverlay(
                        colors.semantic.text.inverse)),
            onPressed: onPressed,
            child: AnimatedContainer(
              duration: duration,
              curve: motion.easeOut,
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: !enabled
                      ? colors.secondaryText.withValues(alpha: .45)
                      : showStop
                          ? colors.primaryText
                          : colors.workflowRunning),
              alignment: Alignment.center,
              child: AppAnimatedIcon(
                value: primary,
                size: primary.size,
                child: AppIcon(primary.icon,
                    key: ValueKey(showStop ? 'chat-input-stop-icon' : '发送消息'),
                    color: colors.semantic.text.inverse,
                    size: primary.size,
                    optical: primary.optical),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
