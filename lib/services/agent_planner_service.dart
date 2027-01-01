import 'dart:convert';

import 'package:answer_ui/answer_ui.dart';
import '../models/agent/agent_loop_limits.dart';
import '../models/agent/chat_turn_step.dart';
import '../models/agent/model_tool_call.dart';
import '../models/agent/model_turn_decision.dart';
import '../models/agent/planner_tool_option.dart';
import '../models/chat_event.dart';
import '../models/chat_turn.dart';
import '../models/context/planner_context_carrier.dart';
import 'attachments/chat_attachment_host_file_resolver.dart';
import '../models/llm/base_llm.dart';
import '../models/llm/llm_network_error.dart';
import '../models/llm/streaming_message_event.dart';
import '../models/tool/tool_access_snapshot.dart';
import '../models/tool/tool_definition.dart';
import 'chat_service.dart';
import 'debug/streaming_trace_recorder.dart';
import 'planner_tool_exposure_service.dart';
import 'prompt/prompt_builder_service.dart';
import 'prompt/prompt_locale.dart';
import 'tool_failure_guard.dart';
import 'tool_policy_service.dart';
import 'turn_delivery.dart';
import 'web_lookup_budget.dart';
import '../utils/logger.dart';
import '../utils/diagnostics/diagnostic_event.dart';
import 'prompt/prompt_stage.dart';

enum PlannerRequestTraceStage {
  requestStarted,
  firstChunk,
  requestCompleted,
}

class PlannerRequestTraceEvent {
  const PlannerRequestTraceEvent({
    required this.turnId,
    this.groupId,
    required this.requestId,
    required this.stage,
    required this.timestamp,
    this.phase,
    this.toolName,
  });

  final int turnId;
  final int? groupId;
  final String requestId;
  final PlannerRequestTraceStage stage;
  final DateTime timestamp;
  final String? phase;
  final String? toolName;
}

class AgentPlannerService {
  static const _tag = 'AgentPlannerService';
  // Architecture:
  // - docs/architecture/agent-loop-boundaries-and-decoupling.md
  //
  // Invariant:
  // - Planner-visible context is reconstructed from append-only transcript.
  // - Provider-native continuation must not become a parallel truth source.

  final BaseLLM _llm;
  final ChatAttachmentHostFileResolver? _photoResolver;
  final List<ToolDefinition> _availableTools;
  final PlannerToolExposureService _toolExposureService;
  final ToolPolicyService? _toolPolicyService;
  final PromptBuilderService _promptBuilder;
  final AnswerUiDensity Function()? _answerUiDensityReader;
  final void Function(LlmRetryProgress progress)? _onPlannerRetryScheduled;
  final void Function(StreamingMessageEvent event)? _onPlannerRuntimeStream;
  final void Function(PlannerRequestTraceEvent event)? _onPlannerRequestTrace;

  AgentPlannerService({
    required BaseLLM llm,
    ChatAttachmentHostFileResolver? photoResolver,
    List<ToolDefinition> availableTools = const [],
    PlannerToolExposureService? toolExposureService,
    ToolPolicyService? toolPolicyService,
    PromptBuilderService? promptBuilder,
    AnswerUiDensity Function()? answerUiDensityReader,
    void Function(LlmRetryProgress progress)? onPlannerRetryScheduled,
    void Function(StreamingMessageEvent event)? onPlannerRuntimeStream,
    void Function(PlannerRequestTraceEvent event)? onPlannerRequestTrace,
  })  : _llm = llm,
        _photoResolver = photoResolver,
        _availableTools = availableTools,
        _toolExposureService =
            toolExposureService ?? PlannerToolExposureService(),
        _toolPolicyService = toolPolicyService,
        _promptBuilder = promptBuilder ?? const PromptBuilderService(),
        _answerUiDensityReader = answerUiDensityReader,
        _onPlannerRetryScheduled = onPlannerRetryScheduled,
        _onPlannerRuntimeStream = onPlannerRuntimeStream,
        _onPlannerRequestTrace = onPlannerRequestTrace;

  Future<ModelTurnDecision?> planNextDecision({
    required ChatTurn turn,
    required List<ChatEvent> transcript,
    required List<ChatTurnStep> steps,
    required ChatConfig config,
    required AgentLoopLimits limits,
    required List<PlannerContextCarrier> carriers,
    String? historyReminder,
    required ChatTurnProviderStyle activeApiStyle,
    required bool currentTurnRunning,
  }) async {
    final run = config.run;
    final planner = run?.plannerRequest;
    final cancellation =
        planner?.cancellationRequested ?? run?.cancellationRequested;
    bool isCancelled() =>
        planner?.isCancellationRequested == true ||
        run?.isCancellationRequested == true;
    if (isCancelled()) return null;
    final visibleToolAccess = await _resolveVisibleToolAccess(
      turn.userInput,
      transcript,
    );
    if (isCancelled()) return null;
    final visibleTools = visibleToolAccess
        .map((access) => access.definition)
        .toList(growable: false);
    final allowedToolNames = _resolveAllowedToolNames(visibleTools);
    // Leave the authorization list intact so the harness can acknowledge
    // stale proposals for paused tools with a matching skipped receipt.
    final budget = WebLookupBudget.from(turn, transcript, limits);
    final failureGuard = ToolFailureGuard.from(turn, transcript);
    final pausedNames = [
      for (final tool in visibleTools)
        if (failureGuard.pauses(tool.name)) tool.name,
    ];
    final paused = pausedNames.join(', ');
    if (pausedNames.isNotEmpty) {
      Logger.i(_tag, 'Paused tools for turn ${turn.id}: $paused');
    }
    final eagerToolAccess = _toolExposureService.selectEagerPlannerToolAccess(
      visibleTools: visibleToolAccess,
    );
    final plannerToolOptions = _buildPlannerToolOptions(
      eagerToolAccess.where((a) {
        final name = a.definition.name;
        return !failureGuard.pauses(name) &&
            (budget.remaining > 0 || !WebLookupBudget.covers(name));
      }).toList(),
      locale: config.promptLocale,
    );
    final runtimeStreamTraceId = streamingTraceIdForTurn(turn.id!);
    final plannerRequestId = _buildPlannerRequestId(turn);
    _emitPlannerRequestTrace(
      PlannerRequestTraceEvent(
        turnId: turn.id!,
        groupId: turn.groupId,
        requestId: plannerRequestId,
        stage: PlannerRequestTraceStage.requestStarted,
        timestamp: DateTime.now(),
      ),
    );
    var hasRecordedFirstChunk = false;
    final plannerRuntimeStreamListener =
        (_onPlannerRuntimeStream == null &&
                _onPlannerRequestTrace == null &&
                planner == null)
            ? null
            : (StreamingMessageEvent event) {
                if (isCancelled()) return;
                if (event is StreamingMessageStopEvent) planner?.finishStream();
                if (!hasRecordedFirstChunk) {
                  hasRecordedFirstChunk = true;
                  _emitPlannerRequestTrace(
                    PlannerRequestTraceEvent(
                      turnId: turn.id!,
                      groupId: turn.groupId,
                      requestId: plannerRequestId,
                      stage: PlannerRequestTraceStage.firstChunk,
                      timestamp: DateTime.now(),
                    ),
                  );
                }
                if (_onPlannerRuntimeStream != null &&
                    config.run?.isCancellationRequested != true) {
                  _onPlannerRuntimeStream!(
                    event.copyWithMergedRuntimeMetadata({
                      'streamTraceId': runtimeStreamTraceId,
                      'streamTurnId': turn.id.toString(),
                      'streamGroupId': turn.groupId,
                      if (config.run != null) 'streamRunId': config.run!.runId,
                    }),
                  );
                }
              };

    final plannerConfig = ChatConfig(
      systemPrompt: _promptBuilder.buildSystemPrompt(
        stage: PromptStage.planner,
        locale: config.promptLocale,
        userSystemPrompt: _resolveUserSystemPrompt(config),
        answerUiDensity: _answerUiDensityReader?.call() ?? AnswerUiDensity.autoRich,
      ),
      userSystemPrompt: _resolveUserSystemPrompt(config),
      promptLocale: config.promptLocale,
      runtimeConfigOverride: config.runtimeConfigOverride,
      onPlannerRuntimeStream: plannerRuntimeStreamListener,
      run: config.run,
    );
    try {
      Logger.d(
        _tag,
        'planner decision start turnId=${turn.id} iteration=${turn.iterationCount} toolCalls=${turn.toolCallCount} transcriptEvents=${transcript.length} stepCount=${steps.length} userInput=${_preview(turn.userInput)}',
      );
      final onRetry = config.onPlannerRetryScheduled ?? _onPlannerRetryScheduled;
      Future<ModelTurnDecision?> request() async {
        final resolved = await _photoResolver?.forRequest(carriers) ?? carriers;
        if (isCancelled()) return null;
        return _llm.planTurnDecision(
          // Keep the system prefix out of the persisted transcript and replay.
          carriers: [
            SyntheticCarrier.system(plannerConfig.systemPrompt),
            if (historyReminder != null &&
                allowedToolNames.contains('search_chat_history'))
              SyntheticCarrier.user(historyReminder),
            ...resolved,
            if (pausedNames.isNotEmpty)
              SyntheticCarrier.user(config.promptLocale == PromptLocale.chinese
                  ? '以下工具连续失败，当前请求内已暂停：$paused。请使用已有结果或其他可用工具。如果无法完成，请说明尚未完成的部分。'
                  : 'These tools are paused for the current request after repeated failures: $paused. Use existing results or other available tools. If you cannot finish, explain what remains undone.'),
          ],
          activeApiStyle: activeApiStyle,
          currentTurnRunning: currentTurnRunning,
          config: plannerConfig,
          availableTools: plannerToolOptions,
          onRetryScheduled: (progress) {
            if (isCancelled()) return;
            Logger.trace(_tag, 'planner.retry_scheduled', data: {
              'turnId': turn.id,
              'attempt': progress.attempt,
              'retryDelayMs': progress.delay.inMilliseconds,
            });
            onRetry?.call(progress);
          },
        );
      }

      // Only abandon the model wait. Tool execution and authorization must
      // still settle under their own lifecycle in the turn harness.
      Future<ModelTurnDecision?> tracedRequest() =>
          DiagnosticScope.request(plannerRequestId, request);
      final decision = cancellation == null
          ? await tracedRequest()
          : await Future.any<ModelTurnDecision?>([
              tracedRequest(),
              cancellation.then<ModelTurnDecision?>((_) => null),
            ]);
      if (decision != null && !isCancelled()) {
        _emitPlannerRequestTrace(
          PlannerRequestTraceEvent(
            turnId: turn.id!,
            groupId: turn.groupId,
            requestId: plannerRequestId,
            stage: PlannerRequestTraceStage.requestCompleted,
            timestamp: DateTime.now(),
            phase: _phaseForDecision(decision),
            toolName: decision.toolCalls.length == 1
                ? decision.toolCalls.single.toolName.trim()
                : null,
          ),
        );
        return _sanitizeDecision(
          decision,
          allowedToolNames: allowedToolNames,
        );
      }
      _emitPlannerRequestTrace(
        PlannerRequestTraceEvent(
          turnId: turn.id!,
          groupId: turn.groupId,
          requestId: plannerRequestId,
          stage: PlannerRequestTraceStage.requestCompleted,
          timestamp: DateTime.now(),
        ),
      );
      if (isCancelled()) return null;
      Logger.w(
        _tag,
        'native planner returned null, terminating turn with planner_request_failed',
      );
      return _plannerRequestFailedDecision();
    } catch (error, stackTrace) {
      _emitPlannerRequestTrace(
        PlannerRequestTraceEvent(
          turnId: turn.id!,
          groupId: turn.groupId,
          requestId: plannerRequestId,
          stage: PlannerRequestTraceStage.requestCompleted,
          timestamp: DateTime.now(),
        ),
      );
      if (isCancelled()) return null;
      if (error is PlannerOutputTruncatedException) {
        return const ModelTurnDecision(
          toolCalls: [],
          assistantMessage: '模型输出达到长度上限，本次生成提前结束。',
          diagnosticCode: PlannerOutputTruncatedException.diagnosticCode,
          providerState: {},
          isTerminal: true,
        );
      }
      final detail = _preview(error.toString());
      final classified = LlmFailureClassifier.classify(error);
      Logger.w(
        _tag,
        'native planner decision unavailable, terminating turn '
        'kind=${classified.kind.name}: $detail',
      );
      Logger.e(_tag, 'native planner decision stack trace', stackTrace);
      return _plannerRequestFailedDecision(
        detail: detail,
        classified: classified,
      );
    }
  }

  String _resolveUserSystemPrompt(ChatConfig config) {
    final explicit = config.userSystemPrompt.trim();
    if (explicit.isNotEmpty) {
      return explicit;
    }
    return config.systemPrompt.trim();
  }

  void _emitPlannerRequestTrace(PlannerRequestTraceEvent event) {
    _onPlannerRequestTrace?.call(event);
  }

  String _buildPlannerRequestId(ChatTurn turn) {
    final turnId = turn.id ?? 0;
    return 'planner_${turnId}_${turn.iterationCount}_${DateTime.now().microsecondsSinceEpoch}';
  }

  String? _phaseForDecision(ModelTurnDecision decision) {
    if (decision.toolCalls.isNotEmpty) {
      return 'tool_call';
    }
    final assistantMessage = (decision.assistantMessage ?? '').trim();
    if (decision.isTerminal && assistantMessage.isNotEmpty) {
      return 'final_answer';
    }
    return null;
  }

  ModelTurnDecision _sanitizeDecision(
    ModelTurnDecision decision, {
    required List<String> allowedToolNames,
  }) {
    if (decision.toolCalls.isEmpty) {
      return decision;
    }

    final originalCount = decision.toolCalls.length;
    final filteredCalls = <ModelToolCall>[];
    final skipped = <SkippedToolCall>[];
    final seenToolCalls = <String>{};
    var duplicateCount = 0;
    var unsupportedCount = 0;
    for (final toolCall in decision.toolCalls) {
      if (!allowedToolNames.contains(toolCall.toolName.trim())) {
        unsupportedCount += 1;
        skipped.add((call: toolCall, reason: 'unsupported_tool'));
        Logger.w(
          _tag,
          'native planner emitted unsupported tool: ${toolCall.toolName}',
        );
        continue;
      }
      final fingerprint = _decisionToolCallFingerprint(toolCall);
      if (!seenToolCalls.add(fingerprint)) {
        duplicateCount += 1;
        skipped.add((call: toolCall, reason: 'duplicate_tool_call'));
        Logger.w(
          _tag,
          'native planner emitted duplicate tool call in same decision: ${toolCall.toolName}',
        );
        continue;
      }
      filteredCalls.add(toolCall);
    }

    if (duplicateCount > 0 || unsupportedCount > 0) {
      // A provider result is keyed by call ID. A retained call takes priority
      // even when the filtered call appeared first in the original response.
      final claimedIds = {
        for (final call in filteredCalls) call.providerCallId?.trim(),
      };
      skipped.removeWhere((entry) {
        final id = entry.call.providerCallId?.trim();
        return id == null || id.isEmpty || !claimedIds.add(id);
      });
      // The model opted in for the original batch. Any removed call requires
      // the planner to review what actually ran before ending this turn.
      for (var i = 0; i < filteredCalls.length; i++) {
        filteredCalls[i] = TurnDelivery.withoutDeliveryFlag(filteredCalls[i]);
      }
      Logger.i(
        _tag,
        'planner decision sanitized original=$originalCount retained=${filteredCalls.length} duplicates=$duplicateCount unsupported=$unsupportedCount',
      );
      Logger.trace(
        _tag,
        'planner.sanitized',
        data: {
          'originalToolCalls': originalCount,
          'retainedToolCalls': filteredCalls.length,
          if (duplicateCount > 0) 'filteredDuplicates': duplicateCount,
          if (unsupportedCount > 0) 'filteredUnsupported': unsupportedCount,
        },
      );
    }

    if (filteredCalls.isEmpty) {
      // Pre-tool narration survives in the original snapshot. It cannot
      // serve as a completed answer when none of the calls could run.
      return decision.copyWith(
        toolCalls: const [],
        skippedToolCalls: skipped,
        assistantMessage: '抱歉，我暂时无法规划下一步动作，请直接重试。',
        diagnosticCode: 'planner_unsupported_tool',
        isTerminal: true,
      );
    }

    return decision.copyWith(
      toolCalls: filteredCalls,
      skippedToolCalls: skipped,
      isTerminal: false,
    );
  }

  ModelTurnDecision _plannerRequestFailedDecision({
    String? detail,
    LlmClassifiedFailure? classified,
  }) {
    final normalizedDetail = detail?.trim();
    final assistantMessage = classified != null
        ? classified.formatUserMessage(fallbackDetail: normalizedDetail)
        : (normalizedDetail != null && normalizedDetail.isNotEmpty)
            ? '当前模型请求失败，已中断本轮流程。\n原因：$normalizedDetail'
            : '这次模型请求失败了。可以重新编辑问题，或换个模型再发送。';
    return ModelTurnDecision(
      toolCalls: [],
      assistantMessage: assistantMessage,
      diagnosticCode: 'planner_request_failed',
      providerState: {
        if (classified != null && classified.kind != LlmFailureKind.unknown)
          'failure_kind': classified.kind.name,
        if (classified?.suggestsSettingsCheck == true)
          'suggests_settings_check': true,
      },
      isTerminal: true,
    );
  }

  String _decisionToolCallFingerprint(ModelToolCall toolCall) {
    final execution = TurnDelivery.withoutDeliveryFlag(toolCall);
    final name = execution.toolName.trim();
    final args = WebLookupBudget.covers(name)
        ? ({...execution.arguments}..remove('extendedResearch'))
        : execution.arguments;
    return '$name:${_compactJson(args)}';
  }

  String _compactJson(Map<String, dynamic> value) {
    return jsonEncode(_normalizeJsonValue(value));
  }

  Object? _normalizeJsonValue(Object? value) {
    if (value is Map) {
      final sortedKeys = value.keys.map((key) => key.toString()).toList()
        ..sort();
      return {
        for (final key in sortedKeys) key: _normalizeJsonValue(value[key]),
      };
    }
    if (value is List) {
      return value.map(_normalizeJsonValue).toList(growable: false);
    }
    return value;
  }

  Future<List<ToolAccessSnapshot>> _resolveVisibleToolAccess(
    String userInput,
    List<ChatEvent> transcript,
  ) async {
    if (_availableTools.isEmpty) {
      return const [];
    }
    final accessSnapshots = <ToolAccessSnapshot>[];
    for (final tool in _availableTools) {
      accessSnapshots.add(await _resolveToolAccess(tool, transcript));
    }
    return _toolExposureService.selectVisibleToolAccess(
      userInput: userInput,
      allTools: accessSnapshots,
    );
  }

  List<PlannerToolOption> _buildPlannerToolOptions(
    List<ToolAccessSnapshot> visibleToolAccess, {
    PromptLocale locale = PromptLocale.english,
  }) {
    return visibleToolAccess
        .map(
          (access) => PlannerToolOption(
            name: access.definition.name,
            description: access.definition.resolveDescriptionForModel(locale),
            inputSchema: access.definition.toPlannerJsonSchema(locale: locale),
            executionPolicy: access.executionPolicyLabel,
          ),
        )
        .toList(growable: false);
  }

  Future<ToolAccessSnapshot> _resolveToolAccess(
    ToolDefinition tool,
    List<ChatEvent> transcript,
  ) async {
    final toolPolicyService = _toolPolicyService;
    if (toolPolicyService == null) {
      throw StateError(
        'toolPolicyService is required when planner resolves tool access',
      );
    }
    return toolPolicyService.resolveToolAccess(tool,
        currentTurnEvents: transcript);
  }

  List<String> _resolveAllowedToolNames(List<ToolDefinition> visibleTools) {
    return visibleTools.map((tool) => tool.name).toList(growable: false);
  }

  String _preview(String value) {
    final normalized = value.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (normalized.length <= 240) {
      return normalized;
    }
    return '${normalized.substring(0, 240)}...';
  }
}
