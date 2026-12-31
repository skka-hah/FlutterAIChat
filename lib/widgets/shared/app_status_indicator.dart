import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import '../animations/action_mark.dart';
import 'app_icon.dart';

/// Visual phases supplied by the operation owner. Only running work loops.
enum AppStatusPhase {
  idle,
  queued,
  running,
  waiting,
  success,
  error,
  interrupted,
}

/// Compact, non-interactive status with a stable mark and a readable label.
///
/// Key a re-orderable parent by operation so completion feedback stays with it.
class AppStatusIndicator extends StatefulWidget {
  const AppStatusIndicator({
    super.key,
    required this.phase,
    required this.label,
    this.glyph = ActionGlyph.process,
  });

  /// Current state of the operation, independent of the displayed label.
  final AppStatusPhase phase;

  /// Localized status, also announced on a change.
  final String label;

  /// Operation illustrated while running.
  final ActionGlyph glyph;

  @override
  State<AppStatusIndicator> createState() => _AppStatusIndicatorState();
}

class _AppStatusIndicatorState extends State<AppStatusIndicator> {
  bool _justCompleted = false;

  @override
  void didUpdateWidget(AppStatusIndicator oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.phase == widget.phase) return;
    // Loading a saved result is not a new completion.
    _justCompleted = oldWidget.phase == AppStatusPhase.running &&
        widget.phase == AppStatusPhase.success &&
        !MediaQuery.disableAnimationsOf(context) &&
        TickerMode.of(context);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context) || !TickerMode.of(context)) {
      _justCompleted = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final motion = spec.core.motion;
    final (icon, tone) = switch (widget.phase) {
      AppStatusPhase.idle => (LucideIcons.list, spec.secondaryText),
      AppStatusPhase.queued => (LucideIcons.clock, spec.secondaryText),
      AppStatusPhase.running => (null, spec.workflowRunning),
      AppStatusPhase.waiting => (
          LucideIcons.circleHelp,
          spec.workflowWarning
        ),
      AppStatusPhase.success => (
          LucideIcons.circleCheck,
          spec.workflowSuccess
        ),
      AppStatusPhase.error => (
          LucideIcons.circleAlert,
          spec.semantic.state.error
        ),
      AppStatusPhase.interrupted => (
          LucideIcons.circlePause,
          spec.secondaryText
        ),
    };
    // Replace the running mark immediately. No outgoing ticker during a pause.
    final mark = icon == null
        ? ActionMark(
            glyph: widget.glyph,
            running: true,
            size: AppIconSize.sm,
            color: tone,
          )
        : AppIcon(icon, size: AppIconSize.sm, color: tone);
    return Semantics(
      liveRegion: true,
      label: widget.label,
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: spec.core.spacing.xs,
        children: [
          if (_justCompleted)
            TweenAnimationBuilder<double>(
              duration: context.motionDuration(motion.quick),
              curve: motion.easeOut,
              tween: Tween(begin: .72, end: 1),
              builder: (_, scale, child) =>
                  Transform.scale(scale: scale, child: child),
              child: mark,
            )
          else
            mark,
          Flexible(
              child: Text(widget.label,
                  style: context.uiType(13, color: spec.secondaryText))),
        ],
      ),
    );
  }
}
