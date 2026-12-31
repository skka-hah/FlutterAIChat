import 'package:ai_chat/theme/app_control_style.dart';
import 'package:ai_chat/theme/app_theme_context.dart';
import 'package:ai_chat/widgets/shared/app_press_feedback.dart';
import 'package:flutter/material.dart';

/// Small controlled switch for rows with a full-size activation target.
class AppCompactSwitch extends StatelessWidget {
  const AppCompactSwitch(
      {super.key, required this.value, required this.onChanged});

  /// The current value is owned by the caller.
  final bool value;

  /// Toggle request, or null when read-only.
  final ValueChanged<bool>? onChanged;
  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final motion = spec.core.motion;
    final duration = context.motionDuration(motion.quick);
    final radius = BorderRadius.circular(spec.core.radius.pill);
    final enabled = onChanged != null;
    final color = enabled ? spec.actionInk : Theme.of(context).disabledColor;
    return Semantics(
        toggled: value,
        enabled: enabled,
        child: AppPressFeedback(
            enabled: enabled,
            pressedScale: 1,
            shape: RoundedRectangleBorder(borderRadius: radius),
            tintColor: value ? spec.semantic.text.inverse : spec.primaryText,
            child: Material(
                type: MaterialType.transparency,
                child: InkWell(
                    borderRadius: radius,
                    highlightColor: Colors.transparent,
                    onTap: enabled ? () => onChanged!(!value) : null,
                    child: AnimatedContainer(
                      duration: duration,
                      curve: motion.easeOut,
                      width: 36,
                      height: 21,
                      padding: const EdgeInsets.all(2),
                      decoration: BoxDecoration(
                          color:
                              value ? color : spec.semantic.interaction.border,
                          borderRadius: radius),
                      child: AnimatedAlign(
                          duration: duration,
                          curve: motion.easeOut,
                          alignment: value
                              ? AlignmentDirectional.centerEnd
                              : AlignmentDirectional.centerStart,
                          child: DecoratedBox(
                              decoration: BoxDecoration(
                                  shape: BoxShape.circle, color: spec.paper),
                              child: const SizedBox.square(dimension: 17))),
                    )))));
  }
}
