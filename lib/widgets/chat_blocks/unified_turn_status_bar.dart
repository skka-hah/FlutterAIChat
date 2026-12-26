import 'package:ai_chat/models/chat/active_turn_status_presentation.dart';
import 'package:ai_chat/theme/app_motion.dart';
import 'package:ai_chat/theme/app_radius.dart';
import 'package:ai_chat/theme/app_spacing.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/theme/app_typography.dart';
import 'package:ai_chat/widgets/animations/chat_activity_mark.dart';
import 'package:ai_chat/widgets/animations/message_growth_animation.dart';
import 'package:ai_chat/widgets/tool_renderers/tool_running_effects.dart';
import 'package:flutter/material.dart';

/// Shared primary running-status surface used by both inline and floating hosts.
class UnifiedTurnStatusBar extends StatelessWidget {
  const UnifiedTurnStatusBar({
    super.key,
    required this.status,
    this.variant = UnifiedTurnStatusBarVariant.inline,
    this.isRunning = true,
    this.textSweepDuration = const Duration(milliseconds: 2500),
  });

  final ActiveTurnStatusPresentation status;
  final UnifiedTurnStatusBarVariant variant;
  final bool isRunning;
  final Duration textSweepDuration;

  bool get _isFloating => variant == UnifiedTurnStatusBarVariant.floating;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).extension<AppThemeSpec>()!;
    final motion = Theme.of(context).extension<AppMotion>()!;
    final radius = Theme.of(context).extension<AppRadius>()!;
    final spacing = Theme.of(context).extension<AppSpacing>()!;

    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final activity = switch (status.phase) {
      ActiveTurnStatusPhase.planning ||
      ActiveTurnStatusPhase.thinking =>
        ChatActivity.thinking,
      ActiveTurnStatusPhase.executingTool => ChatActivity.tool,
      ActiveTurnStatusPhase.streamingResponse => ChatActivity.writing,
      ActiveTurnStatusPhase.awaitingConfirmation ||
      ActiveTurnStatusPhase.idle =>
        null,
    };
    final animate = activity != null && isRunning && !reduceMotion;
    final line = Row(
      key: ValueKey((status.phase, status.text)),
      mainAxisSize: MainAxisSize.min,
      children: [
        if (activity != null)
          ChatActivityMark(activity: activity, running: animate)
        else
          Icon(
              status.phase == ActiveTurnStatusPhase.awaitingConfirmation
                  ? Icons.pause_circle_outline_rounded
                  : Icons.info_outline_rounded,
              size: 18,
              color: colors.secondaryText),
        SizedBox(width: spacing.xs),
        Flexible(
            child: RunningSweepText(
          text: status.text,
          style: AppTypography.uiStyle(
              context: context,
              color: colors.secondaryText,
              fontSize: 13,
              fontWeight: FontWeight.w500,
              height: 1.4),
          isRunning: animate && activity != ChatActivity.writing,
          visibleSweepDuration: textSweepDuration,
        )),
      ],
    );
    final content = Container(
      key: const ValueKey('latest-message-running-tail'),
      margin: EdgeInsets.only(top: spacing.xs),
      padding: EdgeInsets.symmetric(
          horizontal: spacing.sm,
          vertical: _isFloating ? spacing.xs : spacing.xxs),
      decoration: _isFloating
          ? BoxDecoration(
              color: colors.paper,
              borderRadius: BorderRadius.circular(radius.lg),
              border: Border.all(color: colors.divider),
            )
          : null,
      child: Semantics(
        liveRegion: true,
        label: status.text,
        excludeSemantics: true,
        child: reduceMotion
            ? line
            : AnimatedSwitcher(
                duration: motion.standard,
                reverseDuration: motion.instant,
                switchInCurve: motion.easeOut,
                switchOutCurve: motion.easeIn,
                layoutBuilder: (current, previous) => Stack(
                  alignment: AlignmentDirectional.centerStart,
                  children: [...previous, if (current != null) current],
                ),
                transitionBuilder: (child, animation) => FadeTransition(
                  opacity: animation,
                  child: SlideTransition(
                    position:
                        Tween(begin: const Offset(0, .18), end: Offset.zero)
                            .animate(animation),
                    child: child,
                  ),
                ),
                child: line,
              ),
      ),
    );
    return reduceMotion || !isRunning
        ? content
        : MessageGrowthAnimation(
            duration: motion.standard,
            curve: motion.easeOut,
            beginScale: 1,
            offsetY: 4,
            child: content,
          );
  }
}

enum UnifiedTurnStatusBarVariant {
  inline,
  floating,
}
