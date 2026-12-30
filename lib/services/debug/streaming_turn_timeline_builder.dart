import 'package:ai_chat/models/debug/streaming_trace_snapshot.dart';

/// Builds a user-facing current-turn timeline from low-level trace entries.
class StreamingTurnTimelineBuilder {
  const StreamingTurnTimelineBuilder();

  StreamingTurnTimeline build(
    StreamingTraceSnapshot snapshot, {
    DateTime? now,
  }) {
    final resolvedNow = now ?? DateTime.now();
    final isCompleted =
        snapshot.status == StreamingTraceLifecycleStatus.completed;
    final stopped = snapshot.status == StreamingTraceLifecycleStatus.aborted;
    final active = !isCompleted && !stopped;
    // Keep append order for equal timestamps, including instant local calls.
    final indexed = snapshot.entries.indexed.toList()
      ..sort((a, b) {
        final byTime = a.$2.timestamp.compareTo(b.$2.timestamp);
        return byTime != 0 ? byTime : a.$1.compareTo(b.$1);
      });
    final entries = indexed.map((e) => e.$2).toList();
    final turnStart = _resolveTurnStart(snapshot, entries);
    final timelineEnd =
        active ? resolvedNow : _resolveCompletedEnd(snapshot, entries);
    final modelPhases = _resolveModelPhases(entries, timelineEnd);
    final toolSpans = _resolveToolSpans(entries, timelineEnd, active);
    final lastTool = toolSpans.lastOrNull;
    final finalAnswerStart = lastTool?.isOngoing == true
        ? null
        : _resolveFinalAnswerStart(entries, after: lastTool?.endedAt) ??
            (isCompleted ? _resolveFinalAnswerStart(entries) : null);

    final segments = <StreamingTurnTimelineSegment>[];
    var cursor = turnStart;
    String? previousToolName;

    for (final span in toolSpans) {
      if (span.startedAt.isAfter(cursor)) {
        segments.add(
          _buildGapSegment(
            id: 'gap_${segments.length}',
            startedAt: cursor,
            endedAt: span.startedAt,
            previousToolName: previousToolName,
            isFirstGap: segments.isEmpty,
          ),
        );
      }
      segments.add(
        _buildToolSegment(
          index: segments.length,
          span: span,
          modelPhase: _matchToolModelPhase(
            modelPhases: modelPhases,
            span: span,
          ),
        ),
      );
      cursor = span.endedAt;
      previousToolName = span.toolName.isEmpty ? null : span.toolName;
    }

    if (finalAnswerStart != null) {
      if (finalAnswerStart.isAfter(cursor)) {
        segments.add(
          _buildGapSegment(
            id: 'gap_${segments.length}',
            startedAt: cursor,
            endedAt: finalAnswerStart,
            previousToolName: previousToolName,
            isFirstGap: segments.isEmpty,
          ),
        );
      }
      final answerEnd = timelineEnd;
      final effectiveFinalAnswerStart =
          finalAnswerStart.isAfter(cursor) ? finalAnswerStart : cursor;
      final finalAnswerModelPhase = _matchFinalAnswerModelPhase(
        modelPhases: modelPhases,
        startedAt: effectiveFinalAnswerStart,
        endedAt: answerEnd,
      );
      segments.add(
        StreamingTurnTimelineSegment(
          id: 'final_${segments.length}',
          type: StreamingTurnTimelineSegmentType.finalAnswer,
          title: stopped
              ? '回复已中断'
              : isCompleted
                  ? '回复已生成'
                  : '回复生成中',
          detail: _buildFinalAnswerDetail(
            _resolveLatestPreviewText(entries, since: finalAnswerStart),
            completed: isCompleted,
          ),
          startedAt: effectiveFinalAnswerStart,
          endedAt: answerEnd,
          durationMs:
              answerEnd.difference(effectiveFinalAnswerStart).inMilliseconds,
          modelFirstChunkDelayMs: finalAnswerModelPhase?.firstChunkDelayMs,
          modelStreamingDurationMs: finalAnswerModelPhase?.streamingDurationMs,
          isOngoing: active,
        ),
      );
      cursor = answerEnd;
    } else if (timelineEnd.isAfter(cursor)) {
      segments.add(
        _buildGapSegment(
          id: 'gap_${segments.length}',
          startedAt: cursor,
          endedAt: timelineEnd,
          previousToolName: previousToolName,
          isFirstGap: segments.isEmpty,
          ongoing: active,
        ),
      );
    }

    if (segments.isEmpty) {
      segments.add(
        _buildGapSegment(
          id: 'gap_0',
          startedAt: turnStart,
          endedAt: timelineEnd,
          previousToolName: null,
          isFirstGap: true,
          ongoing: active,
        ),
      );
    }

    final totalElapsedMs = timelineEnd.difference(turnStart).inMilliseconds;
    final currentSegment = segments.last;
    final currentStatusTitle = stopped
        ? '已中断'
        : isCompleted
            ? '已完成'
            : currentSegment.title;
    final currentStatusDetail = isCompleted
        ? _buildCompletedStatusDetail(currentSegment)
        : currentSegment.detail;

    return StreamingTurnTimeline(
      traceId: snapshot.traceId,
      turnId: snapshot.turnId,
      status: snapshot.status,
      totalElapsedMs: totalElapsedMs,
      firstTextVisibleMs: _elapsedTo(entries, turnStart, _isAnswerFrame),
      firstOutputReadyMs: _elapsedTo(
        entries,
        turnStart,
        (entry) =>
            entry.stage == StreamingTraceStage.toolCallCompleted &&
            entry.details['outputReady'] == true,
      ),
      firstVisualVisibleMs: _elapsedTo(
        entries,
        turnStart,
        (entry) =>
            entry.stage == StreamingTraceStage.uiFirstVisible &&
            entry.details['source'] == 'artifact_final_preview',
      ),
      finalTextReceivedMs: _elapsedTo(
        entries,
        turnStart,
        (entry) =>
            entry.stage == StreamingTraceStage.finalTakeover &&
            entry.details['answerAvailable'] == true,
      ),
      currentStatusTitle: currentStatusTitle,
      currentStatusDetail: currentStatusDetail,
      segments: List.unmodifiable(
          segments.where((segment) => segment.durationMs >= 0)),
    );
  }

  int? _elapsedTo(List<StreamingTraceEntry> entries, DateTime turnStart,
          bool Function(StreamingTraceEntry) matches) =>
      entries
          .where(matches)
          .firstOrNull
          ?.timestamp
          .difference(turnStart)
          .inMilliseconds;

  // The shared visibility reporter also sees unfinished artifact previews.
  // They are neither a delivered output nor the first frame of answer text.
  bool _isAnswerFrame(StreamingTraceEntry entry) =>
      (entry.stage == StreamingTraceStage.uiFirstVisible ||
          entry.stage == StreamingTraceStage.uiUpdated) &&
      entry.details['source'] != 'artifact_runtime_preview' &&
      entry.details['source'] != 'artifact_final_preview';

  DateTime _resolveTurnStart(
    StreamingTraceSnapshot snapshot,
    List<StreamingTraceEntry> entries,
  ) {
    for (final entry in entries) {
      if (entry.stage == StreamingTraceStage.turnStarted) {
        return entry.timestamp;
      }
    }
    return snapshot.startedAt;
  }

  DateTime _resolveCompletedEnd(
    StreamingTraceSnapshot snapshot,
    List<StreamingTraceEntry> entries,
  ) {
    final takeoverAt = snapshot.takeoverAt;
    if (takeoverAt != null) {
      return takeoverAt;
    }
    if (entries.isNotEmpty) {
      return entries.last.timestamp;
    }
    return snapshot.startedAt;
  }

  DateTime? _resolveFinalAnswerStart(List<StreamingTraceEntry> entries,
      {DateTime? after}) {
    for (final entry in entries) {
      if (_isAnswerFrame(entry) &&
          (after == null || !entry.timestamp.isBefore(after))) {
        return entry.timestamp;
      }
    }
    return null;
  }

  String? _resolveLatestPreviewText(List<StreamingTraceEntry> entries,
      {required DateTime since}) {
    for (final entry in entries.reversed) {
      if (entry.timestamp.isBefore(since)) break;
      final value = entry.details['previewText'];
      if (value is String && value.trim().isNotEmpty) {
        return value.trim();
      }
    }
    return null;
  }

  StreamingTurnTimelineSegment _buildToolSegment({
    required int index,
    required _ToolSpan span,
    required _ModelRequestPhase? modelPhase,
  }) {
    return StreamingTurnTimelineSegment(
      id: 'tool_${index}_${span.toolName}',
      type: span.type,
      title: switch (span.type) {
        StreamingTurnTimelineSegmentType.confirmation => '等待确认',
        StreamingTurnTimelineSegmentType.userInput => '等待回答',
        _ => '调用 ${span.toolName}',
      },
      detail: span.isOngoing ? '进行中' : '已结束',
      startedAt: span.startedAt,
      endedAt: span.endedAt,
      durationMs: span.endedAt.difference(span.startedAt).inMilliseconds,
      modelFirstChunkDelayMs: modelPhase?.firstChunkDelayMs,
      modelStreamingDurationMs: modelPhase?.streamingDurationMs,
      isOngoing: span.isOngoing,
    );
  }

  // A streamed call describes a proposal. Only the execution boundary can
  // open a tool interval. Concurrent calls share one wall-clock interval.
  List<_ToolSpan> _resolveToolSpans(
    List<StreamingTraceEntry> entries,
    DateTime end,
    bool active,
  ) {
    final spans = <_ToolSpan>[];
    final running = <Object, String>{};
    final names = <String>{};
    DateTime? started;
    StreamingTurnTimelineSegmentType? wait;
    DateTime? waitingSince;

    void closeWait(DateTime timestamp, {bool ongoing = false}) {
      if (wait == null) return;
      spans.add(_ToolSpan(
          type: wait!,
          toolName: '',
          startedAt: waitingSince!,
          endedAt: timestamp,
          isOngoing: ongoing));
      wait = null;
      if (running.isNotEmpty) {
        started = timestamp;
        names.addAll(running.values);
      }
    }

    void closeTools(DateTime timestamp, {bool ongoing = false}) {
      if (started == null) return;
      spans.add(_ToolSpan(
          type: StreamingTurnTimelineSegmentType.toolCall,
          toolName: names.join('、'),
          startedAt: started!,
          endedAt: timestamp,
          isOngoing: ongoing));
      started = null;
      names.clear();
    }

    for (final entry in entries) {
      final time = entry.timestamp;
      final name = _readToolName(entry);
      final Object? key =
          entry.details['stepId'] ?? entry.details['providerCallId'] ?? name;
      switch (entry.stage) {
        case StreamingTraceStage.waitingForConfirmation:
        case StreamingTraceStage.waitingForInput:
          closeWait(time);
          closeTools(time);
          wait = entry.stage == StreamingTraceStage.waitingForConfirmation
              ? StreamingTurnTimelineSegmentType.confirmation
              : StreamingTurnTimelineSegmentType.userInput;
          waitingSince = time;
          break;
        case StreamingTraceStage.interactionResumed:
        case StreamingTraceStage.finalTakeover:
          closeWait(time);
          break;
        case StreamingTraceStage.toolCallStarted:
          closeWait(time);
          if (name == null || key == null) continue;
          started ??= time;
          names.add(name);
          running[key] = name;
          break;
        case StreamingTraceStage.toolCallCompleted:
        case StreamingTraceStage.toolCallFailed:
          // A parallel call can finish while a separate question is pending.
          if (running.containsKey(key) && wait != null) {
            running.remove(key);
            continue;
          }
          closeWait(time);
          if (running.remove(key) != null && running.isEmpty) closeTools(time);
          break;
        default:
          break;
      }
    }
    closeWait(end, ongoing: active);
    closeTools(end, ongoing: active);
    return spans;
  }

  List<_ModelRequestPhase> _resolveModelPhases(
    List<StreamingTraceEntry> entries,
    DateTime now,
  ) {
    final phases = <_ModelRequestPhase>[];
    _OpenModelRequestPhase? openPhase;

    for (final entry in entries) {
      switch (entry.stage) {
        case StreamingTraceStage.modelRequestStarted:
          final nextPhase = _readModelPhase(entry);
          if (nextPhase == null) {
            continue;
          }
          if (openPhase != null) {
            phases.add(
              openPhase.toClosed(
                completedAt: entry.timestamp,
                firstChunkAt: openPhase.firstChunkAt,
                isOngoing: false,
              ),
            );
          }
          openPhase = _OpenModelRequestPhase(
            phase: nextPhase,
            toolName: _readToolName(entry),
            startedAt: entry.timestamp,
          );
          break;
        case StreamingTraceStage.modelFirstChunk:
          final nextPhase = _readModelPhase(entry);
          if (openPhase == null || nextPhase == null) {
            continue;
          }
          if (openPhase.phase != nextPhase) {
            continue;
          }
          if (nextPhase == _ModelReplyPhase.toolCall) {
            final toolName = _readToolName(entry);
            if (toolName != null &&
                toolName.isNotEmpty &&
                toolName != openPhase.toolName) {
              continue;
            }
          }
          openPhase = openPhase.copyWith(firstChunkAt: entry.timestamp);
          break;
        case StreamingTraceStage.modelRequestCompleted:
          final nextPhase = _readModelPhase(entry);
          if (openPhase == null || nextPhase == null) {
            continue;
          }
          if (openPhase.phase != nextPhase) {
            continue;
          }
          if (nextPhase == _ModelReplyPhase.toolCall) {
            final toolName = _readToolName(entry);
            if (toolName != null &&
                toolName.isNotEmpty &&
                toolName != openPhase.toolName) {
              continue;
            }
          }
          phases.add(
            openPhase.toClosed(
              completedAt: entry.timestamp,
              firstChunkAt: openPhase.firstChunkAt,
              isOngoing: false,
            ),
          );
          openPhase = null;
          break;
        case StreamingTraceStage.turnStarted:
        case StreamingTraceStage.streamEventReceived:
        case StreamingTraceStage.previewEventConsumed:
        case StreamingTraceStage.previewStateCommitted:
        case StreamingTraceStage.timelineProjectionBuilt:
        case StreamingTraceStage.waitingForConfirmation:
        case StreamingTraceStage.waitingForInput:
        case StreamingTraceStage.interactionResumed:
        case StreamingTraceStage.toolCallStreamStarted:
        case StreamingTraceStage.toolCallStreamCompleted:
        case StreamingTraceStage.toolCallStarted:
        case StreamingTraceStage.toolCallCompleted:
        case StreamingTraceStage.toolCallFailed:
        case StreamingTraceStage.uiFirstVisible:
        case StreamingTraceStage.uiUpdated:
        case StreamingTraceStage.finalTakeover:
          break;
      }
    }

    if (openPhase != null) {
      phases.add(
        openPhase.toClosed(
          completedAt: now,
          firstChunkAt: openPhase.firstChunkAt,
          isOngoing: true,
        ),
      );
    }

    return phases;
  }

  _ModelRequestPhase? _matchToolModelPhase({
    required List<_ModelRequestPhase> modelPhases,
    required _ToolSpan span,
  }) {
    for (final phase in modelPhases) {
      if (phase.phase != _ModelReplyPhase.toolCall) {
        continue;
      }
      if (phase.toolName != span.toolName) {
        continue;
      }
      if (_rangesOverlap(
        startedAt: phase.startedAt,
        endedAt: phase.endedAt,
        otherStartedAt: span.startedAt,
        otherEndedAt: span.endedAt,
      )) {
        return phase;
      }
    }
    return null;
  }

  _ModelRequestPhase? _matchFinalAnswerModelPhase({
    required List<_ModelRequestPhase> modelPhases,
    required DateTime startedAt,
    required DateTime endedAt,
  }) {
    for (final phase in modelPhases) {
      if (phase.phase != _ModelReplyPhase.finalAnswer) {
        continue;
      }
      if (_rangesOverlap(
        startedAt: phase.startedAt,
        endedAt: phase.endedAt,
        otherStartedAt: startedAt,
        otherEndedAt: endedAt,
      )) {
        return phase;
      }
    }
    return null;
  }

  StreamingTurnTimelineSegment _buildGapSegment({
    required String id,
    required DateTime startedAt,
    required DateTime endedAt,
    required String? previousToolName,
    required bool isFirstGap,
    bool ongoing = false,
  }) {
    final type = isFirstGap
        ? StreamingTurnTimelineSegmentType.waitingModel
        : StreamingTurnTimelineSegmentType.stepWait;
    final title = isFirstGap ? '等待模型响应' : '步骤间等待';
    final detail = isFirstGap
        ? '等待模型开始下一步'
        : previousToolName == null
            ? '等待模型继续'
            : '$previousToolName 结束，等待下一步';
    return StreamingTurnTimelineSegment(
      id: id,
      type: type,
      title: title,
      detail: detail,
      startedAt: startedAt,
      endedAt: endedAt,
      durationMs: endedAt.difference(startedAt).inMilliseconds,
      isOngoing: ongoing,
    );
  }

  String _buildFinalAnswerDetail(
    String? previewText, {
    required bool completed,
  }) {
    final normalized =
        previewText?.replaceAll(RegExp(r'\s+'), ' ').trim() ?? '';
    if (normalized.isEmpty) {
      return completed ? '已收到最终回复' : '正在生成回复';
    }
    final prefix = completed ? '最终回复：' : '正在生成：';
    return '$prefix${_truncate(normalized, 18)}';
  }

  String _buildCompletedStatusDetail(
    StreamingTurnTimelineSegment currentSegment,
  ) {
    if (currentSegment.type == StreamingTurnTimelineSegmentType.finalAnswer) {
      return '已收到最终回复';
    }
    return '本轮已完成';
  }

  String _truncate(String value, int maxChars) {
    if (value.length <= maxChars) {
      return value;
    }
    return '${value.substring(0, maxChars)}...';
  }

  String? _readToolName(StreamingTraceEntry entry) {
    final value = entry.details['toolName'];
    if (value is! String) {
      return null;
    }
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  _ModelReplyPhase? _readModelPhase(StreamingTraceEntry entry) {
    final value = entry.details['phase'];
    if (value is! String) {
      return null;
    }
    final trimmed = value.trim();
    switch (trimmed) {
      case 'tool_call':
        return _ModelReplyPhase.toolCall;
      case 'final_answer':
        return _ModelReplyPhase.finalAnswer;
      default:
        return null;
    }
  }

  bool _rangesOverlap({
    required DateTime startedAt,
    required DateTime endedAt,
    required DateTime otherStartedAt,
    required DateTime otherEndedAt,
  }) {
    return startedAt.isBefore(otherEndedAt) &&
        endedAt
            .isAfter(otherStartedAt.subtract(const Duration(milliseconds: 1)));
  }
}

class _ToolSpan {
  const _ToolSpan({
    required this.type,
    required this.toolName,
    required this.startedAt,
    required this.endedAt,
    required this.isOngoing,
  });

  final StreamingTurnTimelineSegmentType type;
  final String toolName;
  final DateTime startedAt;
  final DateTime endedAt;
  final bool isOngoing;
}

enum _ModelReplyPhase {
  toolCall,
  finalAnswer,
}

class _OpenModelRequestPhase {
  const _OpenModelRequestPhase({
    required this.phase,
    required this.toolName,
    required this.startedAt,
    this.firstChunkAt,
  });

  final _ModelReplyPhase phase;
  final String? toolName;
  final DateTime startedAt;
  final DateTime? firstChunkAt;

  _OpenModelRequestPhase copyWith({
    DateTime? firstChunkAt,
  }) {
    return _OpenModelRequestPhase(
      phase: phase,
      toolName: toolName,
      startedAt: startedAt,
      firstChunkAt: firstChunkAt ?? this.firstChunkAt,
    );
  }

  _ModelRequestPhase toClosed({
    required DateTime completedAt,
    required DateTime? firstChunkAt,
    required bool isOngoing,
  }) {
    return _ModelRequestPhase(
      phase: phase,
      toolName: toolName,
      startedAt: startedAt,
      firstChunkAt: firstChunkAt,
      endedAt: completedAt,
      isOngoing: isOngoing,
    );
  }
}

class _ModelRequestPhase {
  const _ModelRequestPhase({
    required this.phase,
    required this.toolName,
    required this.startedAt,
    required this.firstChunkAt,
    required this.endedAt,
    required this.isOngoing,
  });

  final _ModelReplyPhase phase;
  final String? toolName;
  final DateTime startedAt;
  final DateTime? firstChunkAt;
  final DateTime endedAt;
  final bool isOngoing;

  int? get firstChunkDelayMs =>
      firstChunkAt?.difference(startedAt).inMilliseconds;

  int? get streamingDurationMs => firstChunkAt == null
      ? null
      : endedAt.difference(firstChunkAt!).inMilliseconds;
}
