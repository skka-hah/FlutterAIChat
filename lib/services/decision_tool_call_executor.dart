import 'dart:async';
import 'dart:collection';

import '../models/agent/agent_loop_limits.dart';
import '../models/agent/chat_turn_step.dart';
import '../models/agent/model_tool_call.dart';
import '../models/agent/model_turn_decision.dart';
import '../models/chat_event.dart';
import '../models/chat_turn.dart';
import '../models/interaction/ask_user_question_request.dart';
import '../models/tool/ephemeral_visual_observation.dart';
import '../models/tool/tool_access_snapshot.dart';
import '../models/tool/tool_definition.dart';
import '../models/tool/tool_invocation.dart';
import '../models/tool/tool_result.dart';
import '../repositories/chat_event_repository.dart';
import '../repositories/chat_turn_repository.dart';
import '../repositories/chat_turn_step_repository.dart';
import '../services/chat_service.dart';
import '../tools/core/tool_argument_log.dart';
import '../tools/core/tool_display_names.dart';
import '../tools/core/tool_execution_context.dart';
import '../utils/logger.dart';
import 'agent_run_manager.dart';
import 'question_checkpoint.dart';
import 'tool_call_service.dart';
import 'tool_failure_guard.dart';

class DecisionToolExecutionSummary {
  final bool enteredAwaitingConfirmation;
  final bool enteredAwaitingUserInteraction;
  final bool hasFailedStep;
  final bool shouldStopFurtherExecution;
  final int executedToolCount;

  /// Failure streak after all parallel results have settled.
  final int consecutiveFailures;

  const DecisionToolExecutionSummary({
    this.enteredAwaitingConfirmation = false,
    this.enteredAwaitingUserInteraction = false,
    this.hasFailedStep = false,
    this.shouldStopFurtherExecution = false,
    this.executedToolCount = 0,
    this.consecutiveFailures = 0,
  });
}

class DecisionToolExecutionUpdate {
  final ChatEvent? event;
  final DecisionToolExecutionSummary? summary;

  const DecisionToolExecutionUpdate._({
    this.event,
    this.summary,
  });

  const DecisionToolExecutionUpdate.event(ChatEvent event)
      : this._(event: event);

  const DecisionToolExecutionUpdate.summary(
    DecisionToolExecutionSummary summary,
  ) : this._(summary: summary);
}

class DecisionToolExecutionBatch {
  final List<ModelToolCall> toolCalls;
  final bool isConcurrent;

  /// A checkpoint ends with consecutive question steps. Earlier steps in this
  /// batch are independent local reads that can run before suspension.
  final int questionCount;

  const DecisionToolExecutionBatch({
    required this.toolCalls,
    required this.isConcurrent,
    this.questionCount = 0,
  });
}

abstract class DecisionToolCallExecutor {
  /// Executes only calls within the turn's remaining admission budget.
  Stream<DecisionToolExecutionUpdate> executeDecisionToolCalls({
    required ChatTurn turn,
    required ModelTurnDecision decision,
    required ChatConfig config,
    required int consecutiveFailures,
    int? sharedStepId,
    bool Function()? hasTimeRemaining,
  });
}

class DefaultDecisionToolCallExecutor implements DecisionToolCallExecutor {
  static const _tag = 'DecisionToolCallExecutor';
  static const int _defaultMaxConcurrentExecutions = 10;

  final ChatTurnRepository _turnRepository;
  final ChatTurnStepRepository? _stepRepository;
  final ChatEventRepository _eventRepository;
  final ToolCallService _toolCallService;
  // Only the harness claims input, after checking the next planner budget.
  final bool Function(int groupId)? _hasWaitingSteer;
  final AgentLoopLimits _limits;
  final int _maxConcurrentExecutions;
  final void Function(EphemeralVisualObservation observation)?
      _onEphemeralVisualObservation;

  DefaultDecisionToolCallExecutor({
    required ChatTurnRepository turnRepository,
    required ChatEventRepository eventRepository,
    required ToolCallService toolCallService,
    required AgentLoopLimits limits,
    ChatTurnStepRepository? stepRepository,
    bool Function(int groupId)? hasWaitingSteer,
    int maxConcurrentExecutions = _defaultMaxConcurrentExecutions,
    void Function(EphemeralVisualObservation observation)?
        onEphemeralVisualObservation,
  })  : _turnRepository = turnRepository,
        _eventRepository = eventRepository,
        _toolCallService = toolCallService,
        _hasWaitingSteer = hasWaitingSteer,
        _limits = limits,
        _stepRepository = stepRepository,
        _maxConcurrentExecutions = maxConcurrentExecutions,
        _onEphemeralVisualObservation = onEphemeralVisualObservation;

  @override
  Stream<DecisionToolExecutionUpdate> executeDecisionToolCalls({
    required ChatTurn turn,
    required ModelTurnDecision decision,
    required ChatConfig config,
    required int consecutiveFailures,
    int? sharedStepId,
    bool Function()? hasTimeRemaining,
  }) async* {
    final decisionResponseId = _resolveDecisionResponseId(decision);
    final startedCalls = <ModelToolCall>{};
    var summary = const DecisionToolExecutionSummary();
    String? stopReason;
    final runnable = <ModelToolCall>[];
    final skipped = [...decision.skippedToolCalls];
    final maxCalls = _limits.maxToolCallsPerTurn;
    var admitted = turn.toolCallCount;
    for (final call in decision.toolCalls) {
      if (_isQuestion(call)) {
        runnable.add(call);
      } else if (maxCalls == null || admitted < maxCalls) {
        admitted++;
        runnable.add(call);
      } else {
        skipped.add((call: call, reason: 'max_tool_calls_reached'));
      }
    }
    skipped.sort((a, b) => a.call.sequence.compareTo(b.call.sequence));
    final filtered = ListQueue<SkippedToolCall>.of(skipped);
    final deferred = <_PreparedDecisionToolCall>{};

    Stream<DecisionToolExecutionUpdate> skippedResults(
      List<SkippedToolCall> calls,
    ) =>
        recordSkippedToolCalls(
          turn: turn,
          stepRepository: _stepRepository,
          eventRepository: _eventRepository,
          calls: calls,
          responseId: decisionResponseId,
          plannedStepIds: {
            if (sharedStepId != null && decision.toolCalls.length == 1)
              decision.toolCalls.single: sharedStepId,
            for (final call in deferred)
              if (call.stepId != null) call.toolCall: call.stepId!,
          },
          suspended: summary.enteredAwaitingConfirmation ||
              summary.enteredAwaitingUserInteraction,
        ).map(DecisionToolExecutionUpdate.event);

    for (final batch in debugBuildExecutionBatches(runnable)) {
      if (config.run?.isCancellationRequested == true) break;
      // A filtered call belongs in the transcript but must neither execute nor
      // contribute to the failure count or stop a later, valid batch.
      if (filtered.isNotEmpty) {
        final preceding = <SkippedToolCall>[];
        while (filtered.isNotEmpty &&
            filtered.first.call.sequence < batch.toolCalls.first.sequence) {
          preceding.add(filtered.removeFirst());
        }
        if (preceding.isNotEmpty) yield* skippedResults(preceding);
        if (config.run?.isCancellationRequested == true) break;
      }
      // Never take a new batch from a plan that predates a pending steer.
      // A singleton can already have a ledger step allocated by the harness.
      if (sharedStepId == null &&
          _hasWaitingSteer?.call(turn.groupId) == true) {
        stopReason = 'pending_user_input';
        break;
      }
      if (hasTimeRemaining?.call() == false) {
        stopReason = 'max_duration_reached';
        break;
      }
      final preparedCalls = await _createPreparedToolCalls(
        turnId: turn.id!,
        toolCalls: batch.toolCalls,
        sharedStepId: sharedStepId,
        decisionResponseId: decisionResponseId,
      );
      if (config.run?.isCancellationRequested == true) {
        deferred.addAll(preparedCalls);
        break;
      }
      if (_hasWaitingSteer?.call(turn.groupId) == true) {
        deferred.addAll(preparedCalls);
        stopReason = 'pending_user_input';
        break;
      }
      if (hasTimeRemaining?.call() == false) {
        deferred.addAll(preparedCalls);
        stopReason = 'max_duration_reached';
        break;
      }

      final events = batch.questionCount > 0
          ? _executeQuestionBatch(
              turn: turn,
              calls: preparedCalls,
              questionCount: batch.questionCount,
              config: config,
              onDeferred: deferred.addAll,
              hasTimeRemaining: hasTimeRemaining,
            )
          : batch.isConcurrent
              ? _executeConcurrentBatch(
                  turn: turn,
                  preparedCalls: preparedCalls,
                  config: config,
                  onDeferred: deferred.addAll,
                  hasTimeRemaining: hasTimeRemaining,
                )
              : _executePlannedToolCall(
                  turn: turn,
                  toolCall: preparedCalls.single.toolCall,
                  stepId: preparedCalls.single.stepId,
                  config: config,
                  providerResponseId: decisionResponseId,
                );
      String? failure;
      var hasResult = false;
      await for (final event in events) {
        switch (event.eventType) {
          case ChatEventType.toolError:
            failure ??= event.payloadJson?['errorMessage'] as String? ??
                'tool_execution_failed';
            stopReason = 'earlier_tool_failed';
          case ChatEventType.assistantToolConfirmation:
            stopReason = 'awaiting_confirmation';
          case ChatEventType.assistantQuestionPrompt:
            stopReason = 'awaiting_user_input';
          case ChatEventType.toolResult:
            hasResult = true;
            // A completed host call does not necessarily confirm an external
            // action. Let the planner review that evidence before more work.
            final result = ToolResult.fromJson(event.payloadJson ?? const {});
            stopReason ??= switch (result.externalActionOutcome) {
              null || ExternalActionOutcome.created => null,
              ExternalActionOutcome.cancelled => 'earlier_action_cancelled',
              ExternalActionOutcome.failed => 'earlier_tool_failed',
              _ => 'earlier_action_unconfirmed',
            };
          default:
            break;
        }
        yield DecisionToolExecutionUpdate.event(event);
      }
      final started = preparedCalls.where((call) => !deferred.contains(call));
      startedCalls.addAll(started.map((call) => call.toolCall));
      if (config.run?.isCancellationRequested == true) break;
      if (deferred.isNotEmpty) {
        stopReason ??= hasTimeRemaining?.call() == false
            ? 'max_duration_reached'
            : 'pending_user_input';
      }

      summary = await _summarizeBatchOutcome(
        turn: turn,
        stepIds: started.map((call) => call.stepId).toList(),
        hasFailedStepHint: failure != null,
        enteredAwaitingConfirmationHint: stopReason == 'awaiting_confirmation',
        enteredAwaitingUserInteractionHint: stopReason == 'awaiting_user_input',
      );
      consecutiveFailures =
          summary.hasFailedStep && !hasResult ? consecutiveFailures + 1 : 0;
      if (stopReason != null || summary.shouldStopFurtherExecution) {
        // A concurrent batch can finish in any order. Wait for every result
        // before applying a consecutive-failure limit.
        final maxFailures = _limits.maxConsecutiveFailures;
        if (failure != null &&
            !summary.enteredAwaitingUserInteraction &&
            !summary.enteredAwaitingConfirmation &&
            maxFailures != null &&
            consecutiveFailures >= maxFailures) {
          await _turnRepository.markFailed(turn.id!, errorMessage: failure);
        }
        break;
      }
    }

    final wasCancelled = config.run?.isCancellationRequested == true;
    if (wasCancelled) stopReason = 'turn_cancelled';
    final remaining = [
      ...filtered,
      if (stopReason != null)
        for (final call in runnable)
          if (!startedCalls.contains(call)) (call: call, reason: stopReason),
    ];
    if (remaining.isNotEmpty) {
      if (stopReason == 'pending_user_input') {
        Logger.trace(_tag, 'tools.steered', data: {
          'turnId': turn.id,
          'groupId': turn.groupId,
          'started': startedCalls.length,
          'unstarted': runnable.length - startedCalls.length,
        });
      }
      remaining.sort((a, b) => a.call.sequence.compareTo(b.call.sequence));
      yield* skippedResults(remaining);
    }

    yield DecisionToolExecutionUpdate.summary(
      DecisionToolExecutionSummary(
        enteredAwaitingConfirmation: summary.enteredAwaitingConfirmation,
        enteredAwaitingUserInteraction: summary.enteredAwaitingUserInteraction,
        hasFailedStep: summary.hasFailedStep,
        shouldStopFurtherExecution:
            summary.shouldStopFurtherExecution || stopReason != null,
        executedToolCount: startedCalls.length,
        consecutiveFailures: consecutiveFailures,
      ),
    );
  }

  List<DecisionToolExecutionBatch> debugBuildExecutionBatches(
    List<ModelToolCall> toolCalls,
  ) {
    final batches = <DecisionToolExecutionBatch>[];
    var index = 0;
    while (index < toolCalls.length) {
      final current = toolCalls[index];
      if (_isQuestion(current)) {
        final questions = [current];
        final reads = <ModelToolCall>[];
        index++;
        while (index < toolCalls.length) {
          final next = toolCalls[index];
          // Never cross a filtered provider call, a write, an authorization,
          // an external service or a potentially dependent operation.
          if (next.sequence != toolCalls[index - 1].sequence + 1) break;
          final definition = _toolCallService.findDefinition(next.toolName);
          if (definition?.resolvedRuntimeKind ==
                  ToolRuntimeKind.userInteraction &&
              next.toolName == current.toolName &&
              _stepRepository != null) {
            questions.add(next);
          } else if (definition != null &&
              definition.canReadAlongsideQuestion &&
              definition.isConcurrencySafe &&
              definition.resolvedRuntimeKind == ToolRuntimeKind.immediate &&
              !definition.requiresConfirmation) {
            reads.add(next);
          } else {
            break;
          }
          index++;
        }
        batches.add(DecisionToolExecutionBatch(
          toolCalls: [...reads, ...questions],
          isConcurrent: false,
          questionCount: questions.length,
        ));
        continue;
      }
      final isConcurrent = _isConcurrencySafe(current.toolName);
      final batchCalls = <ModelToolCall>[current];
      index += 1;
      if (isConcurrent) {
        while (index < toolCalls.length &&
            _isConcurrencySafe(toolCalls[index].toolName) &&
            !_isQuestion(toolCalls[index])) {
          batchCalls.add(toolCalls[index]);
          index += 1;
        }
      }
      batches.add(
        DecisionToolExecutionBatch(
          toolCalls: batchCalls,
          isConcurrent: isConcurrent,
        ),
      );
    }
    return batches;
  }

  bool _isQuestion(ModelToolCall call) =>
      _toolCallService.findDefinition(call.toolName)?.resolvedRuntimeKind ==
      ToolRuntimeKind.userInteraction;

  Future<List<_PreparedDecisionToolCall>> _createPreparedToolCalls({
    required int turnId,
    required List<ModelToolCall> toolCalls,
    required int? sharedStepId,
    required String? decisionResponseId,
  }) async {
    if (sharedStepId != null || _stepRepository == null) {
      return [
        for (final toolCall in toolCalls)
          _PreparedDecisionToolCall(
            toolCall: toolCall,
            stepId: sharedStepId,
            providerResponseId: decisionResponseId,
          ),
      ];
    }

    final preparedCalls = <_PreparedDecisionToolCall>[];
    var nextStepIndex = (await _stepRepository!.listSteps(turnId)).fold<int>(
          0,
          (maxValue, step) =>
              step.stepIndex > maxValue ? step.stepIndex : maxValue,
        ) +
        1;
    for (final toolCall in toolCalls) {
      final stepId = await _stepRepository!.createStep(
        ChatTurnStep(
          turnId: turnId,
          stepIndex: nextStepIndex,
          providerResponseId: decisionResponseId,
          providerCallId: toolCall.providerCallId,
          toolName: toolCall.toolName,
          toolArgsJson: toolCall.arguments,
          status: ChatTurnStepStatus.planned,
        ),
      );
      nextStepIndex += 1;
      preparedCalls.add(
        _PreparedDecisionToolCall(
          toolCall: toolCall,
          stepId: stepId,
          providerResponseId: decisionResponseId,
        ),
      );
    }
    return preparedCalls;
  }

  Stream<ChatEvent> _executeConcurrentBatch({
    required ChatTurn turn,
    required List<_PreparedDecisionToolCall> preparedCalls,
    required ChatConfig config,
    bool alongsideQuestion = false,
    void Function(Iterable<_PreparedDecisionToolCall>)? onDeferred,
    bool Function()? hasTimeRemaining,
  }) async* {
    if (preparedCalls.isEmpty) {
      return;
    }

    // Independent calls see the same turn boundary, including history lookup
    // anchors and results from earlier batches. Even queued siblings must not
    // depend on which calls happened to finish first. Keep policy checks and
    // proposal/result writes per call, and refresh after every batch.
    final batchEvents = preparedCalls.length > 1
        ? List<ChatEvent>.unmodifiable(
            await _eventRepository.listEventsByTurn(turn.id!))
        : null;
    final controller = StreamController<ChatEvent>();
    final queue = ListQueue<_PreparedDecisionToolCall>.from(preparedCalls);
    Object? fatalError;
    StackTrace? fatalStackTrace;
    var activeCount = 0;

    Future<void> maybeClose() async {
      if (activeCount != 0 || queue.isNotEmpty || controller.isClosed) {
        return;
      }
      if (fatalError != null) {
        controller.addError(fatalError!, fatalStackTrace);
      }
      await controller.close();
    }

    void scheduleNext() {
      if (config.run?.isCancellationRequested == true ||
          hasTimeRemaining?.call() == false) {
        onDeferred?.call(queue);
        queue.clear();
      }
      // A concurrent batch may have more proposals than free execution slots.
      // Let active calls settle and recheck for withdrawal before closing the
      // unstarted tail. Reads bound to an active question keep its checkpoint.
      if (queue.isNotEmpty &&
          !alongsideQuestion &&
          onDeferred != null &&
          _hasWaitingSteer?.call(turn.groupId) == true) {
        if (activeCount > 0) return;
        onDeferred(queue);
        queue.clear();
      }
      while (fatalError == null &&
          activeCount < _maxConcurrentExecutions &&
          queue.isNotEmpty) {
        final preparedCall = queue.removeFirst();
        activeCount += 1;
        unawaited(() async {
          try {
            await for (final event in _executePlannedToolCall(
              turn: turn,
              toolCall: preparedCall.toolCall,
              stepId: preparedCall.stepId,
              config: config,
              providerResponseId: preparedCall.providerResponseId,
              alongsideQuestion: alongsideQuestion,
              batchEvents: batchEvents,
            )) {
              controller.add(event);
            }
          } catch (error, stackTrace) {
            queue.clear();
            fatalError ??= error;
            fatalStackTrace ??= stackTrace;
          } finally {
            activeCount -= 1;
            if (fatalError == null) {
              scheduleNext();
            }
            await maybeClose();
          }
        }());
      }
      unawaited(maybeClose());
    }

    scheduleNext();
    yield* controller.stream;
  }

  Future<DecisionToolExecutionSummary> _summarizeBatchOutcome({
    required ChatTurn turn,
    required List<int?> stepIds,
    bool hasFailedStepHint = false,
    bool enteredAwaitingConfirmationHint = false,
    bool enteredAwaitingUserInteractionHint = false,
  }) async {
    final refreshedTurn = await _turnRepository.getTurn(turn.id!) ?? turn;
    final enteredAwaitingConfirmation = enteredAwaitingConfirmationHint ||
        refreshedTurn.status == ChatTurnStatus.awaitingToolConfirmation;
    final enteredAwaitingUserInteraction = enteredAwaitingUserInteractionHint ||
        refreshedTurn.status == ChatTurnStatus.awaitingUserInteraction;
    final terminalOrStopped = refreshedTurn.status == ChatTurnStatus.failed ||
        refreshedTurn.status == ChatTurnStatus.completed ||
        refreshedTurn.status == ChatTurnStatus.cancelled;

    var hasFailedStep = hasFailedStepHint;
    var hasPendingStep = false;
    if (_stepRepository != null) {
      for (final stepId in stepIds.whereType<int>()) {
        final persistedStep = await _stepRepository!.getStep(stepId);
        if (persistedStep == null ||
            persistedStep.status == ChatTurnStepStatus.planned ||
            persistedStep.status == ChatTurnStepStatus.running) {
          hasPendingStep = true;
          continue;
        }
        if (persistedStep.status == ChatTurnStepStatus.failed) {
          hasFailedStep = true;
        }
      }
    }

    final shouldStop = enteredAwaitingConfirmation ||
        enteredAwaitingUserInteraction ||
        terminalOrStopped ||
        hasFailedStep ||
        hasPendingStep;

    return DecisionToolExecutionSummary(
      enteredAwaitingConfirmation: enteredAwaitingConfirmation,
      enteredAwaitingUserInteraction: enteredAwaitingUserInteraction,
      hasFailedStep: hasFailedStep,
      shouldStopFurtherExecution: shouldStop,
    );
  }

  bool _isConcurrencySafe(String toolName) {
    final definition = _toolCallService.findDefinition(toolName);
    return definition?.isConcurrencySafe ?? false;
  }

  String? _resolveDecisionResponseId(ModelTurnDecision decision) {
    final responseId = decision.providerState['response_id'] ??
        decision.providerState['message_id'];
    if (responseId is! String) {
      return null;
    }
    final trimmed = responseId.trim();
    if (trimmed.isEmpty) {
      return null;
    }
    return trimmed;
  }

  Stream<ChatEvent> _executeQuestionBatch({
    required ChatTurn turn,
    required List<_PreparedDecisionToolCall> calls,
    required int questionCount,
    required ChatConfig config,
    required void Function(Iterable<_PreparedDecisionToolCall>) onDeferred,
    bool Function()? hasTimeRemaining,
  }) async* {
    final readCount = calls.length - questionCount;
    final questions = calls.skip(readCount);
    final checkpoint = QuestionCheckpoint([
      for (final call in questions)
        AskUserQuestionRequest.fromJson({
          'questions': call.toolCall.arguments['questions'],
          'agentTurnId': turn.id!,
          'stepId': call.stepId,
          'providerCallId': call.toolCall.providerCallId,
        }),
    ]);

    // The form becomes actionable only after these reads settle. The run
    // still owns its execution slot now and could not accept a resume yet.
    if (readCount > 0) {
      yield* _executeConcurrentBatch(
        turn: turn,
        preparedCalls: calls.take(readCount).toList(growable: false),
        config: config,
        alongsideQuestion: true,
        onDeferred: onDeferred,
        hasTimeRemaining: hasTimeRemaining,
      );
    }
    for (final call in questions) {
      if (config.run?.isCancellationRequested == true ||
          hasTimeRemaining?.call() == false) {
        onDeferred(questions);
        return;
      }
      yield await _appendProposal(
        turn: turn,
        toolCall: call.toolCall,
        stepId: call.stepId,
        providerResponseId: call.providerResponseId,
      );
    }
    if (config.run?.isCancellationRequested == true ||
        hasTimeRemaining?.call() == false) {
      onDeferred(questions);
      return;
    }
    final request = checkpoint.prompt;
    final providerResponseId = questions.first.providerResponseId;
    await _turnRepository.markAwaitingUserInteraction(turn.id!);
    Logger.trace(
      _tag,
      'interaction.awaiting_user',
      data: {
        'turnId': turn.id,
        'stepId': request.stepId,
        'questionCount': request.questions.length,
        'interactionCalls': questionCount,
        'independentReads': readCount,
      },
    );
    yield await _eventRepository.appendAssistantQuestionPrompt(
      turnId: turn.id!,
      groupId: turn.groupId,
      request: request,
      content: _buildQuestionPromptSummary(request),
      payloadJson: {
        ...request.toJson(),
        if (providerResponseId != null)
          'providerResponseId': providerResponseId,
      },
    );
  }

  Future<ChatEvent> _appendProposal({
    required ChatTurn turn,
    required ModelToolCall toolCall,
    required int? stepId,
    required String? providerResponseId,
  }) {
    final toolDisplayName = resolveToolDisplayName(toolCall.toolName);
    Logger.trace(
      _tag,
      'tool.start',
      data: {
        'turnId': turn.id,
        'stepId': stepId,
        'toolName': toolCall.toolName,
      },
    );
    Logger.d(
      _tag,
      'planner chose tool ${toolCall.toolName} with args=${toolArgumentsForLog(toolCall.toolName, toolCall.arguments)}',
    );
    return _eventRepository.appendToolCall(
      turnId: turn.id!,
      groupId: turn.groupId,
      toolName: toolCall.toolName,
      arguments: toolCall.arguments,
      summary: '准备执行工具：$toolDisplayName',
      payloadJson: {
        'toolName': toolCall.toolName,
        'arguments': toolCall.arguments,
        'providerCallId': toolCall.providerCallId,
        if (providerResponseId != null)
          'providerResponseId': providerResponseId,
        'status': ToolInvocationStatus.proposed.name,
        'summary': '准备执行工具：$toolDisplayName',
        'requiresConfirmation': false,
        'stepId': stepId,
      },
    );
  }

  Stream<ChatEvent> _executePlannedToolCall({
    required ChatTurn turn,
    required ModelToolCall toolCall,
    required int? stepId,
    required ChatConfig config,
    String? providerResponseId,
    bool alongsideQuestion = false,
    List<ChatEvent>? batchEvents,
  }) async* {
    yield await _appendProposal(
      turn: turn,
      toolCall: toolCall,
      stepId: stepId,
      providerResponseId: providerResponseId,
    );
    final toolDisplayName = resolveToolDisplayName(toolCall.toolName);
    final invocation = ToolInvocation(
      toolName: toolCall.toolName,
      arguments: toolCall.arguments,
      status: ToolInvocationStatus.running,
      summary: '正在执行工具：$toolDisplayName',
      requiresConfirmation: false,
      stepId: stepId,
      providerCallId: toolCall.providerCallId,
    );
    final controller = StreamController<ChatEvent>();
    unawaited(() async {
      try {
        final currentTurnEvents =
            batchEvents ?? await _eventRepository.listEventsByTurn(turn.id!);
        final run = config.run;
        final turnId = turn.id!;
        final model = config.runtimeConfigOverride;
        final LocalAgentToolExecution? localAgentExecution = run != null &&
                run.phase == AgentRunPhase.running &&
                run.groupId == turn.groupId &&
                run.turnId == turnId &&
                model != null
            ? (
                run: run,
                turnId: turnId,
                model: model,
                locale: config.promptLocale
              )
            : null;
        final execution = await _toolCallService.executeToolInvocation(
          groupId: turn.groupId,
          invocation: invocation,
          currentTurnEvents: currentTurnEvents,
          sideRuntimeConfigOverride: config.sideRuntimeConfigOverride,
          sideModelUnavailable: config.sideModelUnavailable,
          localAgentExecution: localAgentExecution,
          isCancellationRequested:
              run == null ? null : () => run.isCancellationRequested,
          onExecutionStarted: (
              {required invocation, required toolAccess}) async {
            final toolPayload = _buildToolInvocationPayload(
              invocation: invocation,
              toolAccess: toolAccess,
            );
            controller.add(
              await _eventRepository.appendToolExecutionStarted(
                turnId: turnId,
                groupId: turn.groupId,
                content: invocation.summary,
                payloadJson: toolPayload,
              ),
            );
            if (stepId != null) {
              await _stepRepository?.markRunning(stepId);
            }
          },
        );

        // If access changed while this batch was being prepared, do not
        // replace the pending question with an unrelated approval prompt.
        // The next planner round can request that read under its new policy.
        if (alongsideQuestion &&
            execution.toolInvocation?.requiresConfirmation == true) {
          final existing =
              stepId == null ? null : await _stepRepository?.getStep(stepId);
          final skipped = _skippedStep(
            turnId: turn.id!,
            call: toolCall,
            index: existing?.stepIndex ?? 0,
            reason: 'requires_confirmation',
            responseId: providerResponseId,
            existing: existing,
          );
          if (existing != null) await _stepRepository!.updateStep(skipped);
          controller.add(await _appendSkippedToolResult(
              _eventRepository, turn.groupId, skipped));
          return;
        }

        await for (final event in _handleToolExecution(
          turn: turn,
          invocation: invocation,
          execution: execution,
          stepId: stepId,
          providerCallId: toolCall.providerCallId,
        )) {
          controller.add(event);
        }
      } catch (error, stackTrace) {
        controller.addError(error, stackTrace);
      } finally {
        await controller.close();
      }
    }());

    yield* controller.stream;
  }

  Stream<ChatEvent> _handleToolExecution({
    required ChatTurn turn,
    required ToolInvocation invocation,
    required ToolPreparationResult execution,
    int? stepId,
    String? providerCallId,
  }) async* {
    final turnId = turn.id!;
    final groupId = turn.groupId;
    final toolResult = execution.toolResult ??
        ToolResult.missing(toolName: invocation.toolName);
    if (toolResult.isSkipped) {
      yield await recordUnexecutedToolCall(
        stepRepository: _stepRepository,
        eventRepository: _eventRepository,
        turn: turn,
        invocation: invocation,
        result: toolResult,
      );
      return;
    }
    final toolInvocation = _stableToolInvocation(
      fallback: invocation,
      override: execution.toolInvocation,
      stepId: stepId,
      providerCallId: providerCallId,
    );
    final toolPayload = _buildToolInvocationPayload(
      invocation: toolInvocation,
      toolAccess: execution.toolAccess,
    );

    if (toolInvocation.requiresConfirmation) {
      await _turnRepository.markAwaitingToolConfirmation(turnId);
      Logger.trace(
        _tag,
        'tool.awaiting_confirmation',
        data: {
          'turnId': turnId,
          'stepId': stepId,
          'toolName': toolInvocation.toolName,
        },
      );
      yield await _eventRepository.appendToolConfirmation(
        turnId: turnId,
        groupId: groupId,
        toolName: toolInvocation.toolName,
        arguments: toolInvocation.arguments,
        summary: toolInvocation.summary,
        payloadJson: toolPayload,
      );
      return;
    }

    if (!execution.executionStarted) {
      yield await _eventRepository.appendToolExecutionStarted(
        turnId: turnId,
        groupId: groupId,
        content: toolInvocation.summary,
        payloadJson: toolPayload,
      );
      if (stepId != null) {
        await _stepRepository?.markRunning(stepId);
      }
    }

    final ephemeralVisual = toolResult.status == ToolExecutionStatus.success
        ? EphemeralVisualObservation.tryExtractFromData(
            toolResult.data,
            toolName: toolResult.toolName,
            toolCallId: providerCallId ?? toolInvocation.providerCallId,
          )
        : null;
    if (ephemeralVisual != null) {
      _onEphemeralVisualObservation?.call(ephemeralVisual);
    }
    final persistedToolResult =
        EphemeralVisualObservation.stripFromToolResult(toolResult);

    if (persistedToolResult.status == ToolExecutionStatus.failure) {
      Logger.trace(
        _tag,
        'tool.failed',
        level: LogLevel.error,
        data: {
          'turnId': turnId,
          'stepId': stepId,
          'toolName': persistedToolResult.toolName,
          'error': persistedToolResult.errorMessage ?? 'tool_execution_failed',
        },
      );
      Logger.w(
        _tag,
        'tool execution failed for ${persistedToolResult.toolName}: ${persistedToolResult.errorMessage ?? 'tool_execution_failed'}',
      );
      yield await _eventRepository.appendToolError(
        turnId: turnId,
        groupId: groupId,
        content: persistedToolResult.summary,
        errorCode: persistedToolResult.errorMessage,
        payloadJson: {
          ...persistedToolResult.toJson(),
          if (stepId != null) 'stepId': stepId,
          if (providerCallId != null) 'providerCallId': providerCallId,
        },
      );
      await _turnRepository.incrementToolCallCount(turnId);
      if (stepId != null) {
        await _stepRepository?.markFailed(
          stepId,
          errorCode:
              persistedToolResult.errorMessage ?? 'tool_execution_failed',
          resultSummary: persistedToolResult.summary,
          resultJson: persistedToolResult.data,
        );
      }

      return;
    }

    Logger.d(
      _tag,
      'tool execution succeeded for ${persistedToolResult.toolName}: ${persistedToolResult.summary}',
    );
    Logger.trace(
      _tag,
      'tool.done',
      data: {
        'turnId': turnId,
        'stepId': stepId,
        'toolName': toolResult.toolName,
      },
    );
    yield await _eventRepository.appendToolResult(
      turnId: turnId,
      groupId: groupId,
      content: persistedToolResult.summary,
      payloadJson: {
        ...persistedToolResult.toJson(),
        if (stepId != null) 'stepId': stepId,
        if (providerCallId != null) 'providerCallId': providerCallId,
      },
    );
    await _turnRepository.incrementToolCallCount(turnId);
    if (stepId != null) {
      await _stepRepository?.markCompleted(
        stepId,
        resultSummary: persistedToolResult.summary,
        resultJson: persistedToolResult.data,
      );
    }
  }

  ToolInvocation _stableToolInvocation({
    required ToolInvocation fallback,
    required ToolInvocation? override,
    required int? stepId,
    required String? providerCallId,
  }) {
    final effective = override ?? fallback;
    return effective.copyWith(
      stepId: stepId ?? effective.stepId,
      providerCallId: providerCallId ?? effective.providerCallId,
    );
  }

  Map<String, dynamic> _buildToolInvocationPayload({
    required ToolInvocation invocation,
    required ToolAccessSnapshot? toolAccess,
  }) {
    return {
      ...invocation.toJson(),
      if (toolAccess != null) 'toolAccess': toolAccess.toJson(),
    };
  }

  String _buildQuestionPromptSummary(AskUserQuestionRequest request) {
    if (request.questions.length == 1) {
      return request.questions.single.question;
    }
    return '请先回答这 ${request.questions.length} 个问题';
  }
}

/// Record calls removed by the planner or skipped after a blocked batch.
/// A suspended turn closes its checkpoint before emitting the skipped tail.
/// [plannedStepIds] identifies the unstarted portion of an admitted batch.
Stream<ChatEvent> recordSkippedToolCalls({
  required ChatTurn turn,
  required ChatTurnStepRepository? stepRepository,
  required ChatEventRepository eventRepository,
  required List<SkippedToolCall> calls,
  required String? responseId,
  Map<ModelToolCall, int> plannedStepIds = const {},
  bool suspended = false,
}) async* {
  final steps = await stepRepository?.listSteps(turn.id!) ?? const [];
  final byId = {
    if (plannedStepIds.isNotEmpty)
      for (final step in steps) step.id: step,
  };
  var index = steps.isEmpty ? 0 : steps.last.stepIndex;
  for (final (:call, :reason) in calls) {
    // A queued concurrent call already owns its planned step. Update that
    // exact step instead of creating a second outcome for the same proposal.
    final plannedId = plannedStepIds[call];
    final existing = byId[plannedId];
    if (plannedId != null && existing?.status != ChatTurnStepStatus.planned) {
      throw StateError('Cannot skip a tool step that is no longer planned');
    }
    final step = _skippedStep(
      turnId: turn.id!,
      call: call,
      index: existing?.stepIndex ?? ++index,
      reason: reason,
      responseId: responseId,
      existing: existing,
    );
    final id = plannedId ?? await stepRepository?.createStep(step);
    if (existing != null) await stepRepository!.updateStep(step);
    if (suspended && id != null) continue;
    yield await _appendSkippedToolResult(
      eventRepository,
      turn.groupId,
      step.copyWith(id: id),
    );
  }
}

ChatTurnStep _skippedStep({
  required int turnId,
  required ModelToolCall call,
  required int index,
  required String reason,
  required String? responseId,
  ChatTurnStep? existing,
}) =>
    ChatTurnStep(
      id: existing?.id,
      createdAt: existing?.createdAt,
      turnId: turnId,
      stepIndex: index,
      providerResponseId: responseId,
      providerCallId: call.providerCallId,
      toolName: call.toolName,
      toolArgsJson: call.arguments,
      status: ChatTurnStepStatus.skipped,
      errorCode: 'tool_not_executed',
      resultSummary: reason == ToolFailureGuard.skipReason
          ? '${resolveToolDisplayName(call.toolName)}连续失败，本轮已暂停'
          : '未执行：${resolveToolDisplayName(call.toolName)}',
      resultJson: {'reason': reason},
      completedAt: DateTime.now(),
    );

/// A rejected confirmation resolves its provider call without executing it.
Future<void> recordCancelledToolCall({
  required ChatTurnStepRepository stepRepository,
  required ChatEventRepository eventRepository,
  required ChatTurn turn,
  required ToolInvocation invocation,
}) async {
  final result = ToolResult(
    toolName: invocation.toolName,
    status: ToolExecutionStatus.failure,
    summary: invocation.summary,
    errorMessage: 'tool_cancelled',
  );
  await recordUnexecutedToolCall(
    stepRepository: stepRepository,
    eventRepository: eventRepository,
    turn: turn,
    invocation: invocation,
    result: result,
  );
  await appendDeferredToolResults(
    stepRepository: stepRepository,
    eventRepository: eventRepository,
    turn: turn,
    checkpointId: invocation.stepId,
  ).drain<void>();
}

/// Closes an existing proposal after a stop or rejected approval.
Future<ChatEvent> recordUnexecutedToolCall({
  required ChatTurnStepRepository? stepRepository,
  required ChatEventRepository eventRepository,
  required ChatTurn turn,
  required ToolInvocation invocation,
  required ToolResult result,
}) async {
  final id = invocation.stepId;
  final step = id == null ? null : await stepRepository?.getStep(id);
  if (step != null && step.turnId == turn.id) {
    final now = DateTime.now();
    await stepRepository!.updateStep(step.copyWith(
      status: ChatTurnStepStatus.skipped,
      errorCode: result.errorMessage,
      resultSummary: result.summary,
      resultJson: result.data.isEmpty ? step.resultJson : result.data,
      updatedAt: now,
      completedAt: now,
    ));
  }
  return eventRepository.appendToolError(
    turnId: turn.id!,
    groupId: turn.groupId,
    content: result.summary,
    errorCode: result.errorMessage,
    payloadJson: {
      ...result.toJson(),
      if (id != null) 'stepId': id,
      if (invocation.providerCallId != null)
        'providerCallId': invocation.providerCallId,
    },
  );
}

/// Finish the unexecuted tail of a suspended decision after its checkpoint.
/// A new planner decision must receive one result per proposed provider call.
Stream<ChatEvent> appendDeferredToolResults({
  required ChatTurnStepRepository? stepRepository,
  required ChatEventRepository eventRepository,
  required ChatTurn turn,
  required int? checkpointId,
}) async* {
  if (stepRepository == null || checkpointId == null) return;
  final steps = await stepRepository.listSteps(turn.id!);
  final checkpoint = steps.indexWhere((step) => step.id == checkpointId);
  if (checkpoint < 0) return;
  for (final step in steps.skip(checkpoint + 1)) {
    if (step.status != ChatTurnStepStatus.skipped ||
        step.errorCode != 'tool_not_executed') {
      break;
    }
    yield await _appendSkippedToolResult(eventRepository, turn.groupId, step);
  }
}

/// Pair an unexecuted call with its provider ID without reporting it as run.
Future<ChatEvent> _appendSkippedToolResult(
  ChatEventRepository repository,
  int groupId,
  ChatTurnStep step,
) {
  final result = ToolResult(
    toolName: step.toolName,
    status: ToolExecutionStatus.failure,
    summary: step.resultSummary,
    errorMessage: step.errorCode,
    data: step.resultJson,
    providerCallId: step.providerCallId,
  );
  return repository.appendToolError(
    turnId: step.turnId,
    groupId: groupId,
    content: result.summary,
    errorCode: result.errorMessage,
    payloadJson: {
      ...result.toJson(),
      if (step.id != null) 'stepId': step.id,
    },
  );
}

class _PreparedDecisionToolCall {
  final ModelToolCall toolCall;
  final int? stepId;
  final String? providerResponseId;

  const _PreparedDecisionToolCall({
    required this.toolCall,
    required this.stepId,
    this.providerResponseId,
  });
}
