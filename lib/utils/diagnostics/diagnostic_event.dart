import 'dart:async';

import 'package:flutter/foundation.dart';

/// An attempt owns its asynchronous calls, even after navigating to another chat.
class DiagnosticScope {
  static final _attemptKey = Object();
  static final _requestKey = Object();
  final int _group;
  final int _run;
  final int? Function() _turn;
  DiagnosticScope._(this._group, this._run, this._turn);

  /// Resolve the turn lazily because it can be persisted after execution starts.
  static T attempt<T>(
          int group, int run, int? Function() turn, T Function() body) =>
      runZoned(body, zoneValues: {
        _attemptKey: DiagnosticScope._(group, run, turn),
        _requestKey: null,
      });

  /// Associate transport events with the planner's existing request identity.
  static T request<T>(String id, T Function() body) =>
      runZoned(body, zoneValues: {_requestKey: id});
}

/// Closed schema for remote diagnostics. Never serialize the local log line.
class DiagnosticEvent {
  DiagnosticEvent._(Map<String, Object> values)
      : fields = Map.unmodifiable(values);

  /// Only these primitive fields may cross the private storage boundary.
  final Map<String, Object> fields;

  /// Project one Logger call to a safe event, including unrecognized calls.
  factory DiagnosticEvent.capture({
    required DateTime timestamp,
    required int startup,
    required int sequence,
    required bool labs,
    required String kind,
    required String level,
    required String tag,
    required String message,
    Map<String, dynamic>? data,
    Object? error,
    bool synthetic = false,
    // Host build metadata, independent of untrusted per-event data.
    String buildRevision = const String.fromEnvironment('APP_BUILD_REVISION'),
    String buildSource = const String.fromEnvironment('APP_BUILD_SOURCE'),
  }) {
    final scope = Zone.current[DiagnosticScope._attemptKey] as DiagnosticScope?;
    final request =
        Zone.current[DiagnosticScope._requestKey] ?? data?['requestId'];
    final group = scope?._group ?? data?['groupId'];
    final turn = scope?._turn() ?? data?['agentTurnId'] ?? data?['turnId'];
    final turnId = turn is String && turn.length <= 16
        ? int.tryParse(turn, radix: 10)
        : turn;
    final values = <String, Object>{
      '_time': timestamp.toUtc().toIso8601String(),
      'sessionId': 'run_$startup',
      'eventId': '$startup-$sequence',
      'platform': defaultTargetPlatform.name,
      'buildMode':
          kReleaseMode ? 'release' : (kProfileMode ? 'profile' : 'debug'),
      if (_revision.hasMatch(buildRevision)) 'buildRevision': buildRevision,
      'buildSource': _revision.hasMatch(buildRevision) &&
              const {'clean', 'dirty'}.contains(buildSource)
          ? buildSource
          : 'unknown',
      'product': labs ? 'labs' : 'standard',
      'kind':
          const {'runtime', 'trace', 'temp'}.contains(kind) ? kind : 'unknown',
      'level': const {'debug', 'info', 'warning', 'error'}.contains(level)
          ? level
          : 'unknown',
      'module': _modules.contains(tag) ? tag : 'other',
      'event': _eventName(tag, message),
      if (group is int && group > 0) 'conversationId': group,
      if (turnId is int && turnId > 0) 'turnId': turnId,
      if (scope != null) 'runId': scope._run,
      if (request is String &&
          request.length < 80 &&
          _requestId.hasMatch(request))
        'requestId': request,
      if (synthetic) 'synthetic': true,
    };
    final cause = error ?? data?['error'];
    if (cause != null) {
      values['errorType'] = switch (cause) {
        TimeoutException() => 'timeout',
        FormatException() => 'format',
        StateError() => 'state',
        ArgumentError() => 'argument',
        StackTrace() => 'stack',
        _ => 'other',
      };
    }
    if (data != null) {
      final reason = switch (values['event']) {
        'turn.failed' || 'tool.paused' => data['reason'],
        'tool.failed' => data['error'],
        _ => null,
      };
      if (_choices['failureReason']!.contains(reason)) {
        values['failureReason'] = reason as String;
      }
      for (final key in _measurements) {
        final value = data[key];
        if (value is int && value >= 0 && value <= 0x7fffffff) {
          values[key] = value;
        }
      }
      for (final entry in _choices.entries) {
        final value = data[entry.key];
        if (value is String && entry.value.contains(value)) {
          values[entry.key] = value;
        }
      }
    }
    return DiagnosticEvent._(values);
  }

  static final _requestId = RegExp(r'^planner_[0-9]+_[0-9]+_[0-9]+$');
  static final _revision = RegExp(r'^[0-9a-f]{40}$');

  static String _eventName(String tag, String message) {
    if (_events.contains(message)) return message;
    if (tag == 'ChatTrace') {
      final end = message.indexOf(' ');
      final name = end < 0 ? message : message.substring(0, end);
      final parts = name.split('.');
      if (parts.length == 2 &&
          _chatStages.contains(parts.first) &&
          const {'started', 'inProgress', 'success', 'failure'}
              .contains(parts.last)) {
        return name;
      }
    }
    // Dynamic previews, paths, exception messages and arbitrary text stay local.
    return 'unstructured';
  }

  static const _modules = {
    'AppRun',
    'AgentRunManager',
    'ArtifactRenderSessionRecorder',
    'BootstrapStartup',
    'DatabaseHelper',
    'WebChatStorage',
    'ChatRecovery',
    'ChatInput',
    'ChatController',
    'ChatTrace',
    'ChatService',
    'ChatSendCoordinator',
    'ChatSessionCoordinator',
    'ChatSummaryController',
    'ChatEventRepository',
    'ChatGroupTitleController',
    'ModelRecommendationRecovery',
    'ChatAttachmentStorageService',
    'ManagedAttachmentCopies',
    'ChatListPlacement',
    'MessagesNotifier',
    'FollowUpMode',
    'TaskNotifications',
    'MemorySession',
    'MemoryPause',
    'SessionContextService',
    'SessionContextProjector',
    'ModelContextItemEncoder',
    'SpeechInput',
    'SpeechOutput',
    'TurnHarness',
    'AgentPlannerService',
    'DecisionToolCallExecutor',
    'DefaultToolAdapters',
    'ToolPolicyService',
    'ToolFailureGuard',
    'ToolOrchestratorService',
    'LocalAgentSessionBackend',
    'ApplicationPage',
    'ArtifactPreviewSurface',
    'ArtifactWebViewLease',
    'StableArtifactBlock',
    'StreamingTraceRecorder',
    'StreamingDecisionAccumulator',
    'ConfigurableHttpLLM',
    'SdkResponsesAdapter',
    'OpenAiResponsesRuntime',
    'OpenAiChatCompletionsRuntime',
    'AnthropicMessagesRuntime',
    'DshHost',
  };
  static const _chatStages = {
    'sendStart',
    'sendDone',
    'sendFailed',
    'contextSelected',
    'llmRequestStart',
    'llmFirstToken',
    'llmDone',
    'toolExecuteDone',
    'toolContextBuilt',
    'toolConfirmationAction',
  };
  static const _events = {
    'run.queued',
    'run.started',
    'run.cancelled',
    'run.suspended',
    'run.completed',
    'run.failed',
    'app_run.start',
    'bootstrap.start',
    'bootstrap.first_frame',
    'bootstrap.composer_editable',
    'bootstrap.ready',
    'bootstrap.failed',
    'turn.start',
    'turn.done',
    'turn.failed',
    'turn.terminal_response_ready',
    'turn.verifier_retry',
    'planner.start',
    'planner.done',
    'planner.sanitized',
    'planner.steered',
    'planner.retry_scheduled',
    'tools.steered',
    'tool.start',
    'tool.done',
    'tool.failed',
    'tool.paused',
    'tool.awaiting_confirmation',
    'interaction.awaiting_user',
    'interaction.resume_confirmation',
    'interaction.resumed',
    'llm.request.start',
    'llm.first_chunk',
    'llm.request.done',
    'llm.request.failed',
    'streaming.trace.stage',
    'streaming.trace.lifecycle',
    'responses.replay_item_skipped',
    'responses.stream.normalized_event',
    'responses.stream.raw_event',
    'webpage.content',
    'attachments.context_item_encoded',
    'attachments.cleanup',
    'attachments.cleanup_skipped',
    'attachments.file_skipped',
    'attachments.index_unavailable',
    'attachments.registration_failed',
    'attachments.event_projected_to_context',
    'attachments.responses_input_item_built',
    'attachments.runtime_context_staged',
    'attachments.turn_runtime_context_extracted',
    'attachments.turn_runtime_context_missing',
    'attachments.user_event_appended',
    'speech.input.failed',
    'speech.input.offline_handoff',
    'speech.input.stopped',
    'artifact.preview.anomaly',
    'artifact.preview.dom_commit',
    'artifact.preview.final_controller_prepared',
    'artifact.preview.final_takeover',
    'artifact.preview.height_applied',
    'artifact.preview.height_sampled',
    'artifact.preview.runtime_apply_completed',
    'artifact.preview.runtime_apply_started',
    'artifact.preview.session_done',
    'artifact.preview.session_started',
    'artifact.preview.source_progressed',
    'artifact.preview.surface_lifecycle',
    'host.start.ready',
    'host.start.failed',
    'host.exited',
    'gateway.verify.failed',
    'gateway.verify.ready',
  };
  static const _measurements = {
    'stepId',
    'iteration',
    'toolCalls',
    'originalToolCalls',
    'retainedToolCalls',
    'filteredDuplicates',
    'filteredUnsupported',
    'transcriptEvents',
    'questionCount',
    'elapsedMsSinceStart',
    'elapsedMsFromStart',
    'elapsedMs',
    'processingMs',
    'idleMs',
    'firstChunkMs',
    'totalMs',
    'messageCount',
    'payloadBytes',
    'chunkCount',
    'attachmentCount',
    'deletedCount',
    'inputTokens',
    'estimatedInputTokens',
    'outputTokens',
    'cachedInputTokens',
    'cacheReadInputTokens',
    'cacheWriteInputTokens',
    'cacheMissInputTokens',
    'statusCode',
    'assistantChars',
    'reasoningChars',
    'webRoundsUsed',
    'webRoundsRemaining',
    'attempt',
    'retryDelayMs',
  };
  static const _choices = {
    'apiStyle': {'chatCompletions', 'responses', 'anthropicMessages'},
    'purpose': {'planner', 'summary', 'webpageProcessing', 'sideTask'},
    'failureReason': {
      'invalid_arguments',
      'tool_blocked',
      'tool_cancelled',
      'tool_execution_failed',
      'tool_failure_limit_reached',
      'max_duration_reached',
      'max_iterations_reached',
      'max_tool_calls_reached',
    },
    'stage': {
      'turnStarted',
      'modelRequestStarted',
      'modelFirstChunk',
      'modelRequestCompleted',
      'toolCallStreamStarted',
      'toolCallStreamCompleted',
      'waitingForConfirmation',
      'waitingForInput',
      'interactionResumed',
      'toolCallStarted',
      'toolCallCompleted',
      'toolCallFailed',
      'uiFirstVisible',
      'finalTakeover',
    },
    'toolName': {
      'Read',
      'Write',
      'Edit',
      'Delete',
      'LS',
      'Glob',
      'Grep',
      'ask_user_question',
      'search_chat_history',
      'generate_image',
      'web_search',
      'image_search',
      'fetch_webpage',
      'delegate_readonly',
      'skill',
      'create_skill',
      'create_personal_task',
      'deepwiki_read_structure',
      'create_visualization__guideline',
      'create_visualization',
      'create_application__guideline',
      'create_application',
      'inspect_application',
      'create_reminder',
      'create_calendar_event',
      'share_result',
    }
  };
}
