import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';

/// Controlled disclosure. Keep selection and any drafts with the owner.
/// Only explicit changes animate, so refreshing the content never replays it.
class AppCollapsible extends StatelessWidget {
  const AppCollapsible({
    super.key,
    required this.expanded,
    required this.onChanged,
    required this.header,
    required this.child,
    this.compact = false,
    this.tooltip,
    this.hint,
  });

  /// The owner's current choice.
  final bool expanded;

  /// Requests a change from the header. The body remains independently interactive.
  final ValueChanged<bool> onChanged;

  /// Non-interactive title or summary. The trailing chevron is supplied here.
  final Widget header;

  /// Detail to mount on demand. Hidden content has no focus, semantics or taps.
  final Widget child;

  /// Use the short transition for brief help text.
  final bool compact;

  /// Optional action label for pointer and long-press help.
  final String? tooltip;

  /// Additional screen reader hint when the header needs clarification.
  final String? hint;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final motion = spec.core.motion;
    final gap = spec.core.spacing;
    final target = expanded ? 1.0 : 0.0;
    final duration =
        context.motionDuration(compact ? motion.quick : motion.standard);
    Widget content(double progress) {
      Widget trigger = InkWell(
        onTap: () => onChanged(!expanded),
        borderRadius: BorderRadius.circular(spec.core.radius.md),
        child: Container(
          constraints: const BoxConstraints(minHeight: 44),
          padding: EdgeInsets.symmetric(
              horizontal: compact ? gap.xxs : gap.sm, vertical: gap.xs),
          child: Row(
            spacing: gap.xs,
            children: [
              Expanded(child: header),
              Transform.rotate(
                angle: progress * math.pi,
                child: Icon(Icons.expand_more_rounded,
                    color: spec.secondaryText, size: 18),
              ),
            ],
          ),
        ),
      );
      if (tooltip != null) trigger = Tooltip(message: tooltip!, child: trigger);
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
              button: true, expanded: expanded, hint: hint, child: trigger),
          if (progress > 0)
            ExcludeFocus(
              excluding: !expanded,
              child: ExcludeSemantics(
                excluding: !expanded,
                child: IgnorePointer(
                  ignoring: !expanded,
                  child: ClipRect(
                    child: Align(
                        alignment: AlignmentDirectional.topStart,
                        heightFactor: progress,
                        child: child),
                  ),
                ),
              ),
            ),
        ],
      );
    }

    return TweenAnimationBuilder<double>(
      tween: Tween(end: target),
      duration: duration,
      curve: motion.easeOut,
      builder: (_, value, __) =>
          content(duration == Duration.zero ? target : value),
    );
  }
}
