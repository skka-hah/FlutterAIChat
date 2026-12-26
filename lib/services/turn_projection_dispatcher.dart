import 'dart:async';

import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/debug/streaming_trace_snapshot.dart';
import 'package:ai_chat/models/llm/streaming_message_event.dart';
import 'package:ai_chat/providers/chat_ui_providers.dart';
import 'package:ai_chat/providers/chat_send_state_providers.dart';
import 'package:ai_chat/providers/streaming_trace_providers.dart';
import 'package:ai_chat/services/debug/streaming_trace_recorder.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Serializes runtime preview commits and truth-event commits for one active UI
/// projection pipeline.
///
/// This dispatcher keeps preview clear/final append ordering deterministic:
/// - preview deltas are published in arrival order
/// - truth events are applied in arrival order
class TurnProjectionDispatcher {
  TurnProjectionDispatcher(this._ref, this._groupId);

  final Ref _ref;
  final int? _groupId;
  Future<void> _tail = Future<void>.value();

  Future<void> dispatchPreviewEvent(StreamingMessageEvent event, {int? runId}) {
    return _enqueue(() {
      final groupId = _groupId;
      if (runId != null &&
          groupId != null &&
          _ref.read(agentRunManagerProvider).mainTurnForGroup(groupId)?.runId !=
              runId) {
        return;
      }
      final messageId = event.messageId;
      final traceId = _readRuntimeMetadataValue(
        event.runtimeMetadata,
        key: 'streamTraceId',
      );
      final turnId = _readRuntimeMetadataValue(
        event.runtimeMetadata,
        key: 'streamTurnId',
      );
      if (traceId != null && turnId != null) {
        _ref
            .read(streamingTraceRecorderForGroupProvider(_groupId).notifier)
            .recordStage(
          traceId: traceId,
          turnId: turnId,
          stage: StreamingTraceStage.streamEventReceived,
          timestamp: DateTime.now(),
          details: {
            'messageId': messageId,
            'eventType': event.runtimeType.toString(),
          },
        );
      }
      _ref
          .read(runtimeStreamingPreviewForGroupProvider(_groupId).notifier)
          .publish(event);
    });
  }

  Future<void> dispatchTruthEvent(
    ChatEvent event,
    Future<void> Function(ChatEvent event) applyTruthEvent,
  ) {
    return _enqueue(() async {
      _recordTruthStage(event);
      if (event.eventType == ChatEventType.finalAnswer) {
        final finalizedTraceId = streamingTraceIdForTurn(event.turnId);
        // Per-entity preview takeover (see ChatTimelineProjectionService
        // `_dropPreviewBlocksSupersededByTruth`): once the truth-side block
        // lands carrying the same `logicalId`, the projection hides the
        // matching preview block. A broad `clear()` here would also wipe
        // tool_use preview blocks still flowing in the same SSE stream and
        // re-introduce the takeover flash this refactor removes.
        // Disposal-time cleanup in `AgentEventProcessor.dispose()` is kept as
        // a safety net for end-of-turn.
        if (finalizedTraceId.isNotEmpty) {
          _ref
              .read(streamingTraceRecorderForGroupProvider(_groupId).notifier)
              .recordStage(
            traceId: finalizedTraceId,
            turnId: event.turnId.toString(),
            stage: StreamingTraceStage.finalTakeover,
            timestamp: DateTime.now(),
            details: {
              'eventType': event.eventType.name,
              'previewText': event.content ?? '',
            },
          );
          final recorder = _ref.read(
            streamingTraceRecorderForGroupProvider(_groupId).notifier,
          );
          if (event.isFailedAnswer) {
            recorder.markAborted(traceId: finalizedTraceId);
          } else {
            recorder.markCompleted(
              traceId: finalizedTraceId,
              takeoverAt: DateTime.now(),
            );
          }
        }
      }
      await applyTruthEvent(event);
    });
  }

  void _recordTruthStage(ChatEvent event) {
    final recorder =
        _ref.read(streamingTraceRecorderForGroupProvider(_groupId).notifier);
    final traceId = streamingTraceIdForTurn(event.turnId);
    final timestamp = event.createdAt;
    final payload = event.payloadJson;
    switch (event.eventType) {
      case ChatEventType.assistantToolCall:
      case ChatEventType.assistantToolConfirmation:
      case ChatEventType.toolExecutionStarted:
        final toolName = _readToolName(payload);
        if (toolName == null) {
          return;
        }
        recorder.recordStage(
          traceId: traceId,
          turnId: event.turnId.toString(),
          stage: StreamingTraceStage.toolCallStarted,
          timestamp: timestamp,
          details: {
            'toolName': toolName,
          },
        );
        return;
      case ChatEventType.toolResult:
        final toolName = _readToolName(payload);
        if (toolName == null) {
          return;
        }
        recorder.recordStage(
          traceId: traceId,
          turnId: event.turnId.toString(),
          stage: StreamingTraceStage.toolCallCompleted,
          timestamp: timestamp,
          details: {
            'toolName': toolName,
          },
        );
        return;
      case ChatEventType.toolError:
        final toolName = _readToolName(payload);
        if (toolName == null) {
          return;
        }
        recorder.recordStage(
          traceId: traceId,
          turnId: event.turnId.toString(),
          stage: StreamingTraceStage.toolCallFailed,
          timestamp: timestamp,
          details: {
            'toolName': toolName,
          },
        );
        return;
      case ChatEventType.userMessage:
      case ChatEventType.contextCompacted:
      case ChatEventType.assistantPlannerMessage:
      case ChatEventType.assistantReasoningDelta:
      case ChatEventType.assistantTextDelta:
      case ChatEventType.assistantTextFinal:
      case ChatEventType.assistantQuestionPrompt:
      case ChatEventType.assistantTurnSnapshot:
      case ChatEventType.userInteractionResult:
      case ChatEventType.turnStatus:
      case ChatEventType.finalAnswer:
      case ChatEventType.error:
        return;
    }
  }

  Future<void> clearRuntimePreview({int? turnId}) {
    return _enqueue(() {
      final snapshot =
          _ref.read(streamingTraceRecorderForGroupProvider(_groupId));
      if (snapshot != null &&
          (turnId == null ||
              snapshot.traceId == streamingTraceIdForTurn(turnId)) &&
          snapshot.status == StreamingTraceLifecycleStatus.running) {
        _ref
            .read(streamingTraceRecorderForGroupProvider(_groupId).notifier)
            .markAborted(
              traceId: snapshot.traceId,
            );
      }
      _ref
          .read(runtimeStreamingPreviewForGroupProvider(_groupId).notifier)
          .clear();
    });
  }

  String? _readToolName(Map<String, dynamic>? payload) {
    final value = payload?['toolName'];
    if (value is! String) {
      return null;
    }
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  Future<void> _enqueue(FutureOr<void> Function() operation) {
    final next = _tail.then((_) => operation());
    _tail = next.catchError((_) {});
    return next;
  }

  String? _readRuntimeMetadataValue(
    Map<String, dynamic>? metadata, {
    required String key,
  }) {
    final value = metadata?[key];
    if (value is! String) {
      return null;
    }
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }
}
