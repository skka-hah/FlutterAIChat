import 'package:ai_chat/models/chat/active_turn_status_presentation.dart';
import 'package:ai_chat/theme/app_control_style.dart';
import 'package:ai_chat/theme/app_motion.dart';
import 'package:ai_chat/theme/app_radius.dart';
import 'package:ai_chat/theme/app_spacing.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/theme/app_typography.dart';
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:ai_chat/widgets/animations/tool_action_glyph.dart';
import 'package:ai_chat/widgets/chat_blocks/operation_elapsed.dart';
import 'package:flutter/material.dart';

/// Shared primary running-status surface used by both inline and floating hosts.
class UnifiedTurnStatusBar extends StatelessWidget {
  const UnifiedTurnStatusBar({
    super.key,
    required this.status,
    this.target,
    this.variant = UnifiedTurnStatusBarVariant.inline,
    this.isRunning = true,
  });

  final ActiveTurnStatusPresentation status;

  /// Optional target of the live step when the preview and status share a row.
  final String? target;
  final UnifiedTurnStatusBarVariant variant;
  final bool isRunning;

  bool get _isFloating => variant == UnifiedTurnStatusBarVariant.floating;

  // Give overlapping transitions separate identities when a label returns
  // before its previous fade has ended.
  static Widget _fadeLabel(Widget child, Animation<double> animation) =>
      FadeTransition(opacity: animation, child: child);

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
        ActionGlyph.thinking,
      ActiveTurnStatusPhase.executingTool => status.toolName == null
          ? ActionGlyph.process
          : toolActionGlyph(status.toolName),
      ActiveTurnStatusPhase.streamingResponse => status.toolName == null
          ? ActionGlyph.writing
          : toolActionGlyph(status.toolName),
      ActiveTurnStatusPhase.awaitingConfirmation ||
      ActiveTurnStatusPhase.queued ||
      ActiveTurnStatusPhase.idle =>
        null,
    };
    final active = activity != null && isRunning;
    final animate = active && !reduceMotion;
    final label = target == null ? status.text : '${status.text} · $target';
    final text = Text(
      label,
      key: ValueKey((status.phase, status.text)),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: AppTypography.uiStyle(
        context: context,
        color: colors.secondaryText,
        fontSize: 13,
        fontWeight: FontWeight.w500,
        height: 1.4,
      ),
    );
    final line = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (activity != null)
          ActionMark(glyph: activity, running: animate)
        else
          Icon(
              switch (status.phase) {
                ActiveTurnStatusPhase.awaitingConfirmation =>
                  Icons.pause_circle_outline_rounded,
                ActiveTurnStatusPhase.queued => Icons.schedule_rounded,
                _ => Icons.info_outline_rounded,
              },
              size: 18,
              color: colors.secondaryText),
        SizedBox(width: spacing.xs),
        Flexible(
          // Switch only the text. The single activity mark stays in place,
          // and a request for user input immediately clears past motion.
          child: !animate
              ? text
              : AnimatedSwitcher(
                  duration: context.motionDuration(motion.quick),
                  switchInCurve: motion.easeOut,
                  switchOutCurve: motion.easeIn,
                  transitionBuilder: _fadeLabel,
                  layoutBuilder: (current, previous) => Stack(
                    alignment: AlignmentDirectional.centerStart,
                    children: [...previous, if (current != null) current],
                  ),
                  child: text,
                ),
        ),
        if (active && status.startedAt != null) ...[
          SizedBox(width: spacing.xs),
          OperationElapsed(startedAt: status.startedAt!),
        ],
      ],
    );
    return Container(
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
        label: label,
        excludeSemantics: true,
        child: line,
      ),
    );
  }
}

enum UnifiedTurnStatusBarVariant {
  inline,
  floating,
}
