import 'package:ai_chat/theme/app_theme_context.dart';
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:ai_chat/widgets/shared/app_animated_icon.dart';
import 'package:ai_chat/widgets/shared/app_chat_icons.dart';
import 'package:ai_chat/widgets/shared/app_icon.dart';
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
    this.iconSize = AppIconSize.md,
    this.optical,
    this.selected = false,
    this.activeGlyph,
  });

  /// Uses the same glyph and sizing wherever this action appears.
  AnswerActionButton.action({
    Key? key,
    required AppChatIcon action,
    required VoidCallback? onPressed,
    String? tooltip,
    ActionGlyph? activeGlyph,
  }) : this(
          key: key,
          tooltip: tooltip ?? action.label,
          icon: action.icon,
          iconSize: action.size,
          optical: action.optical,
          copied: action == AppChatIcon.copied,
          activeGlyph: activeGlyph,
          onPressed: onPressed,
        );

  /// Also names the button for screen readers.
  final String tooltip;
  final IconData icon;
  final double iconSize;
  final AppIconOptical? optical;
  final VoidCallback? onPressed;
  final bool copied;

  /// A toggled action uses the palette accent until switched off.
  final bool selected;

  /// Replaces the idle icon while this action is running.
  final ActionGlyph? activeGlyph;

  @override
  Widget build(BuildContext context) {
    final colors = context.appThemeSpec;
    final foreground = copied
        ? colors.markdown.copySuccessAccent
        : selected
            ? colors.workflowRunning
            : colors.secondaryText;
    return AppPressFeedback(
      enabled: onPressed != null,
      shape: const CircleBorder(),
      tintColor: foreground,
      child: IconButton(
        tooltip: tooltip,
        onPressed: onPressed,
        style: IconButton.styleFrom(
          minimumSize: const Size.square(44),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          foregroundColor: foreground,
        ).copyWith(overlayColor: AppPressFeedback.inklessOverlay(foreground)),
        icon: AppAnimatedIcon(
          value: activeGlyph ?? icon,
          size: iconSize,
          child: activeGlyph != null
              ? ActionMark(glyph: activeGlyph!, running: true, size: iconSize)
              : AppIcon(icon,
                  key: ValueKey(icon), size: iconSize, optical: optical),
        ),
      ),
    );
  }
}
