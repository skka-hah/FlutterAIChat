import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import 'app_icon.dart';
import 'app_press_feedback.dart';

/// Controlled disclosure. Keep selection and any drafts with the owner.
/// Only explicit changes animate, so refreshing the content never replays it.
class AppCollapsible extends StatefulWidget {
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
  State<AppCollapsible> createState() => _AppCollapsibleState();

  Widget _content(BuildContext context, double progress) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final radius = BorderRadius.circular(spec.core.radius.md);
    Widget trigger = AppPressFeedback(
      pressedScale: 1,
      shape: RoundedRectangleBorder(borderRadius: radius),
      // Own the ink layer so hover and focus stay visible on opaque hosts.
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: () => onChanged(!expanded),
          borderRadius: radius,
          highlightColor: Colors.transparent,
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
                  child: AppIcon(LucideIcons.chevronDown,
                      color: spec.secondaryText, size: AppIconSize.md),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (tooltip != null) trigger = Tooltip(message: tooltip!, child: trigger);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(button: true, expanded: expanded, hint: hint, child: trigger),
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
}

class _AppCollapsibleState extends State<AppCollapsible>
    with SingleTickerProviderStateMixin {
  double get _target => widget.expanded ? 1 : 0;
  late final _progress = AnimationController(vsync: this, value: _target);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Finish in place so restoring motion cannot revive a partial height or
    // remount a focused editor in the detail.
    if (MediaQuery.disableAnimationsOf(context)) _progress.value = _target;
  }

  @override
  void didUpdateWidget(AppCollapsible oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.expanded == widget.expanded) return;
    final motion = context.appThemeSpec.core.motion;
    _progress.animateTo(
      _target,
      duration: context
          .motionDuration(widget.compact ? motion.quick : motion.standard),
      curve: motion.easeOut,
    );
  }

  @override
  void dispose() {
    _progress.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: _progress,
        builder: (context, _) => widget._content(context, _progress.value),
      );
}
