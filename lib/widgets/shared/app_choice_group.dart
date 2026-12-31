import 'package:ai_chat/theme/app_control_style.dart';
import 'package:ai_chat/theme/app_theme_context.dart';
import 'package:ai_chat/widgets/shared/app_press_feedback.dart';
import 'package:flutter/material.dart';

/// A controlled selection with a single moving marker. No page or model state.
class AppChoiceGroup<T> extends StatelessWidget {
  const AppChoiceGroup(
      {super.key,
      required this.value,
      required this.options,
      required this.onChanged,
      this.tabs = false});

  /// Selected key in display order.
  final T value;

  /// Each key identifies one choice, even when labels repeat.
  final Map<T, String> options;

  /// Null disables the entire group.
  final ValueChanged<T>? onChanged;

  /// Underline for navigation, inset selection for input.
  final bool tabs;

  @override
  Widget build(BuildContext context) {
    if (options.isEmpty) return const SizedBox.shrink();
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final motion = spec.core.motion;
    final radius = BorderRadius.circular(spec.core.radius.sm);
    final duration = context.motionDuration(motion.quick);
    final keys = options.keys.toList();
    final active = keys.indexOf(value);
    final marker = BoxDecoration(
        color: tabs ? spec.primaryText : spec.paper,
        borderRadius: radius,
        boxShadow: tabs
            ? null
            : [
                BoxShadow(
                    color: spec.core.elevation.shadowColor,
                    offset: const Offset(0, 1),
                    blurRadius: gap.xxs)
              ]);
    Widget option(int i) {
      final enabled = onChanged != null;
      final chosen = i == active;
      return Semantics(
          selected: chosen,
          button: true,
          enabled: enabled,
          child: AppPressFeedback(
              enabled: enabled,
              pressedScale: 1,
              shape: RoundedRectangleBorder(borderRadius: radius),
              child: Material(
                  type: MaterialType.transparency,
                  child: InkWell(
                      borderRadius: radius,
                      highlightColor: Colors.transparent,
                      onTap: enabled ? () => onChanged!(keys[i]) : null,
                      child: Container(
                          constraints: const BoxConstraints(minHeight: 44),
                          padding: EdgeInsets.all(gap.xxs),
                          alignment: Alignment.center,
                          child: AnimatedDefaultTextStyle(
                              duration: duration,
                              curve: motion.easeOut,
                              style: context.uiType(14,
                                  weight: chosen
                                      ? FontWeight.w600
                                      : FontWeight.w400,
                                  color: !enabled
                                      ? Theme.of(context).disabledColor
                                      : chosen
                                          ? spec.primaryText
                                          : spec.secondaryText),
                              child: Text(options[keys[i]]!,
                                  textAlign: TextAlign.center)))))));
    }

    return Container(
        padding: tabs ? EdgeInsets.zero : EdgeInsets.all(gap.xxs),
        decoration: tabs
            ? BoxDecoration(
                border: Border(bottom: BorderSide(color: spec.divider)))
            : BoxDecoration(
                color: spec.structuredSurface,
                borderRadius: BorderRadius.circular(spec.core.radius.md)),
        child: LayoutBuilder(builder: (context, box) {
          final minimum = MediaQuery.textScalerOf(context).scale(66);
          if (!box.hasBoundedWidth || box.maxWidth < keys.length * minimum) {
            return Column(mainAxisSize: MainAxisSize.min, children: [
              for (var i = 0; i < keys.length; i++)
                AnimatedContainer(
                    duration: duration,
                    curve: motion.easeOut,
                    decoration: BoxDecoration(
                        borderRadius: radius,
                        color: i == active
                            ? (tabs ? spec.structuredSurface : spec.paper)
                            : spec.paper.withValues(alpha: 0)),
                    child: option(i)),
            ]);
          }
          return Stack(children: [
            if (active >= 0)
              Positioned.fill(
                  child: AnimatedAlign(
                      duration: duration,
                      curve: motion.easeOut,
                      alignment: AlignmentDirectional(
                          keys.length == 1
                              ? 0
                              : 2 * active / (keys.length - 1) - 1,
                          1),
                      child: SizedBox(
                          width: box.maxWidth / keys.length,
                          height: tabs ? 2 : double.infinity,
                          child: DecoratedBox(decoration: marker)))),
            IntrinsicHeight(
                child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                  for (var i = 0; i < keys.length; i++)
                    Expanded(child: option(i)),
                ])),
          ]);
        }));
  }
}
