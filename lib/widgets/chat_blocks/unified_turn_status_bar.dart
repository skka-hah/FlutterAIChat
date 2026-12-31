import 'dart:async';
import 'artifact_authoring_loading.dart';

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
import 'package:lucide_icons_flutter/lucide_icons.dart';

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

  @override
  Widget build(BuildContext context) {
    if (!_isFloating &&
        isRunning &&
        status.phase == ActiveTurnStatusPhase.streamingResponse &&
        (status.toolName == 'create_application' ||
            status.toolName == 'create_visualization')) {
      return ArtifactAuthoringLoading(
        key: ValueKey((status.turnId, status.startedAt)),
        application: status.toolName == 'create_application',
        lastProgressAt: status.lastProgressAt,
        startedAt: status.startedAt,
        applicationProgress: status.applicationProgress,
      );
    }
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
    final line = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (activity != null)
          ActionMark(glyph: activity, running: animate)
        else
          Icon(
              switch (status.phase) {
                ActiveTurnStatusPhase.awaitingConfirmation =>
                  LucideIcons.circlePause,
                ActiveTurnStatusPhase.queued => LucideIcons.clock,
                _ => LucideIcons.info,
              },
              size: 18,
              color: colors.secondaryText),
        SizedBox(width: spacing.xs),
        Flexible(
          child: _PhaseLabel(
            key: ValueKey((status.turnId, animate)),
            phase: (status.phase, status.text),
            label: label,
            duration:
                active ? context.motionDuration(motion.quick) : Duration.zero,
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
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            liveRegion: true,
            label: label,
            excludeSemantics: true,
            child: line,
          ),
          if (isRunning &&
              status.receivedCharacters != null &&
              status.lastProgressAt != null)
            _GenerationProgress(
              key: ValueKey((status.turnId, status.startedAt)),
              characters: status.receivedCharacters!,
              lastProgressAt: status.lastProgressAt!,
            ),
        ],
      ),
    );
  }
}

// Replace the text and its width immediately. A burst of tool events shares
// one emphasis, so a new target never restarts or queues another transition.
class _PhaseLabel extends StatefulWidget {
  const _PhaseLabel({
    super.key,
    required this.phase,
    required this.label,
    required this.duration,
  });

  final (ActiveTurnStatusPhase, String) phase;
  final String label;
  final Duration duration;

  @override
  State<_PhaseLabel> createState() => _PhaseLabelState();
}

class _PhaseLabelState extends State<_PhaseLabel>
    with SingleTickerProviderStateMixin {
  late final _settle = AnimationController(vsync: this, value: 1);

  @override
  void didUpdateWidget(_PhaseLabel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.duration != Duration.zero &&
        widget.phase != oldWidget.phase &&
        !_settle.isAnimating) {
      _settle
        ..duration = widget.duration
        ..forward(from: 0);
    }
  }

  @override
  void dispose() {
    _settle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).extension<AppThemeSpec>()!;
    final style = AppTypography.uiStyle(
      context: context,
      color: colors.secondaryText,
      fontSize: 13,
      fontWeight: FontWeight.w500,
      height: 1.4,
    );
    return AnimatedBuilder(
      animation: _settle,
      builder: (context, _) => Text(
        widget.label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: style.copyWith(
          color: Color.lerp(colors.primaryText, colors.secondaryText,
              colors.core.motion.easeOut.transform(_settle.value)),
        ),
      ),
    );
  }
}

enum UnifiedTurnStatusBarVariant {
  inline,
  floating,
}

// Keep the clock local: idle feedback must update without rebuilding the
// transcript or decoding growing application source on every timer tick.
class _GenerationProgress extends StatefulWidget {
  const _GenerationProgress(
      {super.key, required this.characters, required this.lastProgressAt});
  final int characters;
  final DateTime lastProgressAt;
  @override
  State<_GenerationProgress> createState() => _GenerationProgressState();
}

class _GenerationProgressState extends State<_GenerationProgress> {
  Timer? _timer;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (TickerMode.of(context)) {
      _timer ??=
          Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
    } else {
      _timer?.cancel();
      _timer = null;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final idle = DateTime.now().difference(widget.lastProgressAt).inSeconds;
    final text = idle >= 20
        ? '暂未收到新内容 · 已等待 $idle 秒'
        : widget.characters == 0
            ? '等待内容开始生成'
            : '已接收 ${widget.characters} 字符 · 仍在生成';
    return Semantics(
        liveRegion: true,
        // Announce state changes, not every character or elapsed second.
        label: idle >= 20
            ? '暂未收到新内容'
            : widget.characters == 0
                ? '等待内容开始生成'
                : '仍在生成',
        excludeSemantics: true,
        child: Text(
          text,
          style: context.uiType(12,
              color:
                  Theme.of(context).extension<AppThemeSpec>()!.secondaryText),
        ));
  }
}
