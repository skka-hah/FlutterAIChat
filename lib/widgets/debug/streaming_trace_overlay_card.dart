import 'dart:async';

import 'package:ai_chat/models/debug/streaming_trace_snapshot.dart';
import 'package:ai_chat/services/debug/streaming_turn_timeline_builder.dart';
import 'package:ai_chat/theme/app_control_style.dart';
import 'package:ai_chat/theme/app_theme_context.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/theme/app_typography.dart';
import 'package:ai_chat/widgets/shared/app_surface.dart';
import 'package:flutter/material.dart';

/// Lightweight runtime-only overlay for inspecting the streaming timeline.
class StreamingTraceOverlayCard extends StatefulWidget {
  const StreamingTraceOverlayCard({
    super.key,
    required this.snapshot,
  });

  /// Session-scoped trace currently pinned in the overlay.
  final StreamingTraceSnapshot snapshot;

  @override
  State<StreamingTraceOverlayCard> createState() =>
      _StreamingTraceOverlayCardState();
}

class _StreamingTraceOverlayCardState extends State<StreamingTraceOverlayCard> {
  static const _timelineBuilder = StreamingTurnTimelineBuilder();
  Timer? _clock;

  @override
  void initState() {
    super.initState();
    _syncClock();
  }

  @override
  void didUpdateWidget(StreamingTraceOverlayCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncClock();
  }

  void _syncClock() {
    if (widget.snapshot.status == StreamingTraceLifecycleStatus.running) {
      _clock ??=
          Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
    } else {
      _clock?.cancel();
      _clock = null;
    }
  }

  @override
  void dispose() {
    _clock?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appThemeSpec;
    final spacing = colors.core.spacing;
    final media = MediaQuery.of(context);
    final viewportHeight =
        media.size.height - media.padding.vertical - media.viewInsets.vertical;
    final timeline = _timelineBuilder.build(widget.snapshot);
    final metrics = [
      if (timeline.firstTextVisibleMs case final first?)
        '文字首次可见 ${_formatDuration(first)}',
      if (timeline.firstOutputReadyMs case final ready?)
        '成果就绪 ${_formatDuration(ready)}',
      if (timeline.firstVisualVisibleMs case final visible?)
        '图解首次可见 ${_formatDuration(visible)}',
      if (timeline.finalTextReceivedMs case final finalText?)
        '终稿送达 ${_formatDuration(finalText)}',
      for (final entry in const {
        StreamingTurnTimelineSegmentType.waitingModel: '初始等待',
        StreamingTurnTimelineSegmentType.toolCall: '工具执行',
        StreamingTurnTimelineSegmentType.stepWait: '步骤间等待',
        StreamingTurnTimelineSegmentType.confirmation: '等待确认',
        StreamingTurnTimelineSegmentType.userInput: '等待回答',
        StreamingTurnTimelineSegmentType.finalAnswer: '正文生成',
      }.entries)
        if (timeline.durationFor(entry.key) > 0)
          '${entry.value} ${_formatDuration(timeline.durationFor(entry.key))}',
    ];
    final maxDurationMs = timeline.segments.fold<int>(
      1,
      (current, segment) =>
          segment.durationMs > current ? segment.durationMs : current,
    );

    // The chat anchors this overlay from the top right without a bottom
    // constraint. Keep even the metrics scrollable above an open keyboard.
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: (media.size.width - spacing.lg * 2).clamp(0.0, 320.0),
        maxHeight: (viewportHeight * .7).clamp(0.0, 560.0),
      ),
      child: AppSurface(
        role: AppSurfaceRole.menu,
        padding: EdgeInsets.all(spacing.md),
        child: SingleChildScrollView(
          primary: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Streaming Timeline',
                  style: context.uiType(14, weight: FontWeight.w600)),
              SizedBox(height: spacing.xxs),
              Text('本轮已耗时 ${_formatDuration(timeline.totalElapsedMs)}',
                  style: context.captionStyle),
              SizedBox(height: spacing.xxs),
              Text(
                widget.snapshot.status ==
                        StreamingTraceLifecycleStatus.completed
                    ? timeline.currentStatusDetail
                    : '${timeline.currentStatusTitle} · ${timeline.currentStatusDetail}',
                style: context.uiType(13, weight: FontWeight.w500),
              ),
              Wrap(
                spacing: spacing.sm,
                children: [
                  for (final metric in metrics)
                    Text(metric, style: context.captionStyle),
                ],
              ),
              for (final (index, segment) in timeline.segments.indexed)
                Padding(
                  padding: EdgeInsets.only(top: spacing.md),
                  child: _TimelineSegmentRow(
                    segment: segment,
                    maxDurationMs: maxDurationMs,
                    isLast: index == timeline.segments.length - 1,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

String _formatDuration(int durationMs) {
  if (durationMs >= 1000) {
    return '${(durationMs / 1000).toStringAsFixed(1)}s';
  }
  return '${durationMs}ms';
}

class _TimelineSegmentRow extends StatelessWidget {
  const _TimelineSegmentRow({
    required this.segment,
    required this.maxDurationMs,
    required this.isLast,
  });

  final StreamingTurnTimelineSegment segment;
  final int maxDurationMs;
  final bool isLast;

  @override
  Widget build(BuildContext context) {
    final colors = context.appThemeSpec;
    final spacing = colors.core.spacing;
    final widthFactor = (segment.durationMs / maxDurationMs).clamp(0.18, 1.0);
    final accent = _accentColor(colors, segment.type, segment.isOngoing);

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Column(
          children: [
            Container(
              width: 9,
              height: 9,
              decoration: BoxDecoration(
                color: accent,
                shape: BoxShape.circle,
              ),
            ),
            if (!isLast)
              Container(
                width: 1.5,
                height: 38,
                margin: EdgeInsets.only(top: spacing.xxs),
                color: colors.divider.withValues(alpha: 0.8),
              ),
          ],
        ),
        SizedBox(width: spacing.sm),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                spacing: spacing.xs,
                children: [
                  Text(segment.title,
                      style: context.uiType(13, weight: FontWeight.w600)),
                  Text(
                    _formatDuration(segment.durationMs),
                    style: AppTypography.codeStyle(
                      color: colors.secondaryText,
                      fontSize: 12,
                      height: 1.5,
                    ),
                  ),
                ],
              ),
              SizedBox(height: spacing.xxs),
              Text(_buildSegmentDetail(segment), style: context.captionStyle),
              SizedBox(height: spacing.xs),
              FractionallySizedBox(
                alignment: AlignmentDirectional.centerStart,
                widthFactor: widthFactor,
                child: Container(
                  height: 7,
                  decoration: BoxDecoration(
                    color: accent.withValues(
                        alpha: segment.isOngoing ? 0.92 : 0.76),
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  String _buildSegmentDetail(StreamingTurnTimelineSegment segment) {
    final metrics = <String>[];
    final firstChunkDelayMs = segment.modelFirstChunkDelayMs;
    if (firstChunkDelayMs != null) {
      metrics.add('首包 ${_formatDuration(firstChunkDelayMs)}');
    }
    final streamingDurationMs = segment.modelStreamingDurationMs;
    if (streamingDurationMs != null) {
      metrics.add('流式 ${_formatDuration(streamingDurationMs)}');
    }
    if (metrics.isEmpty) {
      return segment.detail;
    }
    return '${segment.detail} · ${metrics.join(' / ')}';
  }

  Color _accentColor(
    AppThemeSpec colors,
    StreamingTurnTimelineSegmentType type,
    bool isOngoing,
  ) {
    switch (type) {
      case StreamingTurnTimelineSegmentType.waitingModel:
        return colors.workflowWarning
            .withValues(alpha: isOngoing ? 0.92 : 0.82);
      case StreamingTurnTimelineSegmentType.toolCall:
        return colors.workflowRunning
            .withValues(alpha: isOngoing ? 0.96 : 0.84);
      case StreamingTurnTimelineSegmentType.confirmation:
      case StreamingTurnTimelineSegmentType.userInput:
      case StreamingTurnTimelineSegmentType.stepWait:
        return colors.semantic.interaction.focus
            .withValues(alpha: isOngoing ? 0.94 : 0.82);
      case StreamingTurnTimelineSegmentType.finalAnswer:
        return colors.workflowSuccess
            .withValues(alpha: isOngoing ? 0.94 : 0.84);
    }
  }
}
