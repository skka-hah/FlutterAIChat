import 'dart:async';

import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/services/turn_delivery.dart';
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
              'answerAvailable': !event.isFailedAnswer &&
                  (event.content?.trim().isNotEmpty == true),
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
    // Proposals and skipped provider calls have no execution interval.
    final stage = switch (event.eventType) {
      ChatEventType.assistantToolConfirmation =>
        StreamingTraceStage.waitingForConfirmation,
      ChatEventType.assistantQuestionPrompt =>
        StreamingTraceStage.waitingForInput,
      ChatEventType.userInteractionResult =>
        StreamingTraceStage.interactionResumed,
      ChatEventType.toolExecutionStarted => StreamingTraceStage.toolCallStarted,
      ChatEventType.toolResult => StreamingTraceStage.toolCallCompleted,
      ChatEventType.toolError
          when payload?['errorMessage'] == 'tool_cancelled' =>
        StreamingTraceStage.interactionResumed,
      ChatEventType.toolError
          when payload?['errorMessage'] != 'tool_not_executed' =>
        StreamingTraceStage.toolCallFailed,
      _ => null,
    };
    if (stage == null) return;
    final name = _readToolName(payload);
    recorder.recordStage(
      traceId: traceId,
      turnId: event.turnId.toString(),
      stage: stage,
      timestamp: timestamp,
      details: {
        if (name != null) 'toolName': name,
        if (payload?['stepId'] != null) 'stepId': payload!['stepId'],
        if (payload?['providerCallId'] != null)
          'providerCallId': payload!['providerCallId'],
        if (stage == StreamingTraceStage.toolCallCompleted &&
            payload != null &&
            TurnDelivery.hasDisplayableResult(ToolResult.fromJson(payload)))
          'outputReady': true,
      },
    );
  }

  /// A steer replaces just the unfinished preview. Keep the execution trace
  /// open for the next planner request and retain already committed messages.
  Future<void> discardPlannerPreview(int runId) {
    return _enqueue(() {
      final groupId = _groupId;
      if (groupId == null ||
          _ref.read(agentRunManagerProvider).mainTurnForGroup(groupId)?.runId !=
              runId) {
        return;
      }
      _ref
          .read(runtimeStreamingPreviewForGroupProvider(groupId).notifier)
          .clear();
    });
  }

  Future<void> clearRuntimePreview({int? turnId, int? runId}) {
    return _enqueue(() {
      final groupId = _groupId;
      final activeRun = groupId == null
          ? null
          : _ref.read(agentRunManagerProvider).mainTurnForGroup(groupId);
      if (runId != null && activeRun != null && activeRun.runId != runId) {
        return;
      }
      if (turnId != null &&
          activeRun != null &&
          activeRun.turnId != null &&
          activeRun.turnId != turnId) {
        return;
      }
      final snapshot =
          _ref.read(streamingTraceRecorderForGroupProvider(_groupId));
      if (snapshot != null &&
          (turnId == null ||
              snapshot.traceId == streamingTraceIdForTurn(turnId)) &&
          snapshot.status == StreamingTraceLifecycleStatus.running &&
          snapshot.currentStage != StreamingTraceStage.waitingForConfirmation &&
          snapshot.currentStage != StreamingTraceStage.waitingForInput) {
        _ref
            .read(streamingTraceRecorderForGroupProvider(_groupId).notifier)
            .markAborted(
              traceId: snapshot.traceId,
            );
      }
      final previewNotifier =
          _ref.read(runtimeStreamingPreviewForGroupProvider(_groupId).notifier);
      final previewState =
          _ref.read(runtimeStreamingPreviewForGroupProvider(_groupId));
      if (turnId == null || previewState.isEmpty) {
        previewNotifier.clear();
        return;
      }
      final expectedTurnId = '$turnId';
      final hasForeignTurnMessage = previewState.messages.any((message) {
        final streamTurnId = message.streamTurnId?.trim();
        return streamTurnId != null &&
            streamTurnId.isNotEmpty &&
            streamTurnId != expectedTurnId;
      });
      if (!hasForeignTurnMessage) {
        previewNotifier.clear();
        return;
      }
      for (final message in previewState.messages) {
        if (message.streamTurnId?.trim() == expectedTurnId) {
          previewNotifier.removeMessage(message.messageId);
        }
      }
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
