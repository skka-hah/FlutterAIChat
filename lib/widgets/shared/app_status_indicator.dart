import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import '../animations/action_mark.dart';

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
      AppStatusPhase.idle => (CupertinoIcons.list_bullet, spec.secondaryText),
      AppStatusPhase.queued => (CupertinoIcons.clock, spec.secondaryText),
      AppStatusPhase.running => (null, spec.workflowRunning),
      AppStatusPhase.waiting => (
          CupertinoIcons.question_circle,
          spec.workflowWarning
        ),
      AppStatusPhase.success => (
          CupertinoIcons.checkmark_circle,
          spec.workflowSuccess
        ),
      AppStatusPhase.error => (
          CupertinoIcons.exclamationmark_circle,
          spec.semantic.state.error
        ),
      AppStatusPhase.interrupted => (
          CupertinoIcons.pause_circle,
          spec.secondaryText
        ),
    };
    // Replace the running mark immediately. No outgoing ticker during a pause.
    final mark = icon == null
        ? ActionMark(glyph: widget.glyph, running: true, size: 16, color: tone)
        : Icon(icon, size: 16, color: tone);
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
