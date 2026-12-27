import 'package:flutter/material.dart';

import '../theme/app_theme_context.dart';
import 'shared/app_press_feedback.dart';

/// Icon-only voice action with a full tap target in the compact composer.
class ComposerVoiceButton extends StatelessWidget {
  const ComposerVoiceButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.primary = false,
    this.active = false,
    this.surfaceKey,
  });

  /// Action name for long press, hover and screen readers.
  final String tooltip;
  final IconData icon;
  final VoidCallback onPressed;
  final bool primary;
  final bool active;
  final Key? surfaceKey;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final ink = primary
        ? spec.semantic.text.inverse
        : active
            ? spec.workflowRunning
            : spec.primaryText;
    final fill = primary
        ? spec.workflowRunning
        : active
            ? spec.workflowRunning.withValues(alpha: .16)
            : spec.userBubbleSurface;
    return AppPressFeedback(
      enabled: !MediaQuery.disableAnimationsOf(context),
      child: IconButton(
        tooltip: tooltip,
        onPressed: onPressed,
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints.tightFor(width: 44, height: 44),
        icon: Container(
          key: surfaceKey,
          width: 40,
          height: 40,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: fill,
            border: primary || active ? null : Border.all(color: spec.divider),
          ),
          child: Icon(icon, size: primary ? 24 : 22, color: ink),
        ),
      ),
    );
  }
}
