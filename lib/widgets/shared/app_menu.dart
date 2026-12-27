import 'package:flutter/material.dart';

import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';

/// Shared icon and label layout for short contextual actions.
PopupMenuItem<T> appMenuItem<T>(
  BuildContext context, {
  required T value,
  required IconData icon,
  required String label,
  bool destructive = false,
  bool enabled = true,
}) {
  final spec = context.appThemeSpec;
  final gap = spec.core.spacing;
  final color = !enabled
      ? Theme.of(context).disabledColor
      : destructive
          ? Theme.of(context).colorScheme.error
          : spec.primaryText;
  return PopupMenuItem<T>(
    value: value,
    enabled: enabled,
    height: 44,
    padding: EdgeInsets.symmetric(horizontal: gap.lg, vertical: gap.xs),
    child: Row(children: [
      Icon(icon,
          size: 17,
          color: destructive || !enabled ? color : spec.secondaryText),
      SizedBox(width: gap.sm),
      Flexible(child: Text(label, style: context.uiType(14, color: color))),
    ]),
  );
}

/// Match popups to the same enter and exit timing as composer menus.
AnimationStyle appMenuAnimation(BuildContext context) {
  final motion = context.appThemeSpec.core.motion;
  return AnimationStyle(
    duration: context.motionDuration(motion.quick),
    reverseDuration: context.motionDuration(motion.instant),
    curve: motion.easeOut,
    reverseCurve: motion.easeIn,
  );
}
