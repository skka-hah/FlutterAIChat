import 'package:flutter/material.dart';

import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import 'app_press_feedback.dart';

/// Flat navigation control with a stable target and optional menu label.
class AppToolbarButton extends StatelessWidget {
  const AppToolbarButton({
    super.key,
    this.buttonKey,
    required this.tooltip,
    required this.onPressed,
    this.onLongPress,
    this.icon,
    this.label,
    this.semanticLabel,
    this.secondary = false,
  }) : assert(icon != null || label != null);

  static const extent = 46.0;
  final Key? buttonKey;
  final String tooltip;
  final VoidCallback? onPressed;
  final VoidCallback? onLongPress;
  final IconData? icon;
  final String? label;

  /// Accessible button name when it includes state beyond the icon or text.
  final String? semanticLabel;
  final bool secondary;

  @override
  Widget build(BuildContext context) {
    final colors = context.appThemeSpec;
    final gap = colors.core.spacing;
    final enabled = onPressed != null;
    final button = SizedBox(
      height: extent,
      width: label == null ? extent : null,
      child: Tooltip(
        message: tooltip,
        excludeFromSemantics: semanticLabel != null,
        triggerMode: onLongPress == null ? null : TooltipTriggerMode.manual,
        child: AppPressFeedback(
          enabled: enabled && !MediaQuery.disableAnimationsOf(context),
          pressedScale: .96,
          child: TextButton(
            key: buttonKey,
            onPressed: onPressed,
            onLongPress: enabled ? onLongPress : null,
            style: TextButton.styleFrom(
              animationDuration:
                  context.motionDuration(colors.core.motion.quick),
              foregroundColor:
                  secondary ? colors.secondaryText : colors.primaryText,
              minimumSize: const Size.square(extent),
              padding: label == null
                  ? EdgeInsets.zero
                  : EdgeInsets.symmetric(horizontal: gap.xxs),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(colors.core.radius.md)),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: label == null
                ? Icon(icon, size: 18)
                : Row(mainAxisSize: MainAxisSize.min, children: [
                    Flexible(
                        child: Text(label!,
                            overflow: TextOverflow.ellipsis,
                            maxLines: 1,
                            style:
                                context.uiType(15, weight: FontWeight.w500))),
                    SizedBox(width: gap.xxs),
                    const Icon(Icons.keyboard_arrow_down_rounded, size: 16),
                  ]),
          ),
        ),
      ),
    );
    if (semanticLabel == null) return button;
    return MergeSemantics(
      child: Semantics(label: semanticLabel, child: button),
    );
  }
}
