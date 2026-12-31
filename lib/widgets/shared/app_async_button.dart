import 'package:flutter/material.dart';

import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import '../animations/action_mark.dart';
import 'app_press_feedback.dart';
import 'app_status_indicator.dart';

/// Existing theme button roles for an operation that can take time.
enum AppAsyncButtonVariant { filled, outlined, text }

/// A controlled action. The owner starts the operation and supplies its state.
class AppAsyncButton extends StatelessWidget {
  const AppAsyncButton({
    super.key,
    required this.label,
    required this.busyLabel,
    required this.busy,
    required this.onPressed,
    this.variant = AppAsyncButtonVariant.filled,
    this.glyph = ActionGlyph.process,
  });

  /// Action available while idle.
  final String label;

  /// Current work announced while this action is in flight.
  final String busyLabel;

  /// Only the action in progress should be marked busy.
  final bool busy;

  /// A null callback disables the action without suggesting progress.
  final VoidCallback? onPressed;

  /// Visual emphasis from the app's Material component theme.
  final AppAsyncButtonVariant variant;

  /// Active mark shown alongside the busy label.
  final ActionGlyph glyph;

  @override
  Widget build(BuildContext context) {
    final press = busy ? null : onPressed;
    final spec = context.appThemeSpec;
    // Measure both states to keep adjacent actions fixed, even for wrapped text.
    // The hidden label has no active ticker or accessibility node.
    final content = IndexedStack(
      alignment: Alignment.center,
      index: busy ? 1 : 0,
      children: [
        Text(label, textAlign: TextAlign.center),
        AppStatusIndicator(
          phase: busy ? AppStatusPhase.running : AppStatusPhase.idle,
          glyph: glyph,
          label: busyLabel,
        ),
      ],
    );
    final filled = variant == AppAsyncButtonVariant.filled;
    final foreground = filled ? spec.semantic.text.inverse : spec.actionInk;
    final secondaryStyle = ButtonStyle(
      animationDuration: context.motionDuration(spec.core.motion.quick),
      overlayColor: AppPressFeedback.inklessOverlay(foreground),
    );
    return AppPressFeedback(
      enabled: press != null,
      tintColor: foreground,
      child: switch (variant) {
        AppAsyncButtonVariant.filled => FilledButton(
            style: ButtonStyle(
                overlayColor: AppPressFeedback.inklessOverlay(foreground)),
            onPressed: press,
            child: content),
        AppAsyncButtonVariant.outlined => OutlinedButton(
            style: secondaryStyle, onPressed: press, child: content),
        AppAsyncButtonVariant.text =>
          TextButton(style: secondaryStyle, onPressed: press, child: content),
      },
    );
  }
}
