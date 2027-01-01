import 'dart:async';

import '../tools/core/tool_execution_context.dart';

import 'turn_delivery.dart';
import 'tool_failure_guard.dart';
import 'web_lookup_budget.dart';
import 'prompt/web_lookup_reminder.dart';

import 'package:flutter/foundation.dart';

import '../models/agent/chat_turn_step.dart';
import '../models/agent/model_turn_decision.dart';
import '../models/agent/agent_loop_limits.dart';
import '../models/chat_event.dart';
import '../models/chat/chat_attachment.dart';
import '../models/chat_message.dart';
import '../models/chat/send_message_request.dart';
import '../models/chat_turn.dart';
import '../models/session/turn_model_binding.dart';
import '../models/interaction/ask_user_question_request.dart';
import '../models/context/planner_context_carrier.dart';
import '../models/interaction/ask_user_question_response.dart';
import '../models/llm/base_llm.dart';
import '../models/skill/invoked_skill_context.dart';
import '../models/skill/skill_catalog_entry.dart';
import '../models/skill/skill_read_receipt.dart';
import '../models/tool/ephemeral_visual_observation.dart';
import '../models/tool/tool_access_snapshot.dart';
import '../models/tool/tool_invocation.dart';
import '../models/tool/tool_result.dart';
import '../repositories/chat_event_repository.dart';
import '../repositories/chat_turn_repository.dart';
import '../repositories/chat_turn_step_repository.dart';
import '../storage/chat_storage.dart';
import '../utils/logger.dart';
import 'agent_planner_service.dart';
import 'agent_run_manager.dart';
import 'chat_service.dart';
import 'decision_tool_call_executor.dart';
import 'follow_up_dispatch_queue.dart';
import 'question_checkpoint.dart';
import 'turn_verifier.dart';
import 'tool_call_service.dart';
import 'transcript_builder_service.dart';
import 'session_context_service.dart';
import 'session_runtime_marker_service.dart';
import 'skills/explicit_skill_invocation_parser.dart';
import 'skills/invoked_skill_reminder_builder.dart';
import 'skills/skill_invocation_guard.dart';

class TurnHarness {
  static const _tag = 'TurnHarness';
  static const _seededUserMessagesRuntimeContextKey = 'seeded_user_messages';
  final AgentPlannerService _plannerService;
  final ChatTurnRepository _turnRepository;
  final ChatTurnStepRepository? _stepRepository;
  final ChatEventRepository _eventRepository;
  final TranscriptBuilderService _transcriptBuilderService;
  final TurnVerifier _turnVerifier;
  final ToolCallService _toolCallService;
  final DecisionToolCallExecutor _decisionToolCallExecutor;
  final AgentLoopLimits _limits;
  final SessionContextService? _sessionContextService;
  final ChatStorage _chatStorage;
  final FollowUpDispatchQueue? _followUpDispatchQueue;
  final ExplicitSkillInvocationParser? _explicitSkillParser;
  final EphemeralToolVisualBuffer _ephemeralVisualBuffer;

  TurnHarness._({
    required AgentPlannerService plannerService,
    required ChatTurnRepository turnRepository,
    required ChatTurnStepRepository? stepRepository,
    required ChatEventRepository eventRepository,
    required TranscriptBuilderService transcriptBuilderService,
    required TurnVerifier turnVerifier,
    required ToolCallService toolCallService,
    required ChatStorage chatStorage,
    required DecisionToolCallExecutor decisionToolCallExecutor,
    required SessionContextService? sessionContextService,
    required FollowUpDispatchQueue? followUpDispatchQueue,
    required ExplicitSkillInvocationParser? explicitSkillParser,
    required AgentLoopLimits limits,
    required EphemeralToolVisualBuffer ephemeralVisualBuffer,
  })  : _plannerService = plannerService,
        _turnRepository = turnRepository,
        _stepRepository = stepRepository,
        _eventRepository = eventRepository,
        _transcriptBuilderService = transcriptBuilderService,
        _turnVerifier = turnVerifier,
        _toolCallService = toolCallService,
        _chatStorage = chatStorage,
        _decisionToolCallExecutor = decisionToolCallExecutor,
        _sessionContextService = sessionContextService,
        _followUpDispatchQueue = followUpDispatchQueue,
        _explicitSkillParser = explicitSkillParser,
        _limits = limits,
        _ephemeralVisualBuffer = ephemeralVisualBuffer;

  factory TurnHarness({
    required AgentPlannerService plannerService,
    required ChatTurnRepository turnRepository,
    ChatTurnStepRepository? turnStepRepository,
    required ChatEventRepository eventRepository,
    required TranscriptBuilderService transcriptBuilderService,
    required TurnVerifier turnVerifier,
    required ToolCallService toolCallService,
    required ChatStorage chatStorage,
    SessionContextService? sessionContextService,
    FollowUpDispatchQueue? followUpDispatchQueue,
    ExplicitSkillInvocationParser? explicitSkillParser,
    DecisionToolCallExecutor? decisionToolCallExecutor,
    EphemeralToolVisualBuffer? ephemeralVisualBuffer,
    AgentLoopLimits limits = const AgentLoopLimits(),
  }) {
    final visualBuffer = ephemeralVisualBuffer ?? EphemeralToolVisualBuffer();
    return TurnHarness._(
      plannerService: plannerService,
      turnRepository: turnRepository,
      stepRepository: turnStepRepository,
      eventRepository: eventRepository,
      transcriptBuilderService: transcriptBuilderService,
      turnVerifier: turnVerifier,
      toolCallService: toolCallService,
      chatStorage: chatStorage,
      decisionToolCallExecutor: decisionToolCallExecutor ??
          DefaultDecisionToolCallExecutor(
            turnRepository: turnRepository,
            stepRepository: turnStepRepository,
            eventRepository: eventRepository,
            toolCallService: toolCallService,
            hasWaitingSteer: followUpDispatchQueue?.hasWaitingSteer,
            limits: limits,
            onEphemeralVisualObservation: visualBuffer.record,
          ),
      sessionContextService: sessionContextService,
      followUpDispatchQueue: followUpDispatchQueue,
      explicitSkillParser: explicitSkillParser,
      limits: limits,
      ephemeralVisualBuffer: visualBuffer,
    );
  }

  Stream<ChatEvent> runTurn({
    required ChatTurn turn,
    required ChatConfig config,
  }) async* {
    final turnId = turn.id!;
    Logger.trace(
      _tag,
      'turn.start',
      data: {
        'turnId': turnId,
        'groupId': turn.groupId,
        'iteration': turn.iterationCount,
        'toolCalls': turn.toolCallCount,
      },
    );
    Logger.i(
      _tag,
      'runTurn start turnId=$turnId groupId=${turn.groupId} iteration=${turn.iterationCount} toolCalls=${turn.toolCallCount} userInput=${_preview(turn.userInput)}',
    );
    final seededUserMessages = _extractSeededUserMessages(turn);
    if (seededUserMessages.isNotEmpty) {
      final invoked = <String>{};
      for (final seed in seededUserMessages) {
        final skill = seed.invokedSkill;
        SkillReadReceipt? receipt;
        if (skill != null &&
            skill.skillId.isNotEmpty &&
            invoked.add(skill.skillId)) {
          yield await _appendExplicitSkill(
            turnId: turnId,
            groupId: turn.groupId,
            skill: skill,
            sourceMessageId: seed.messageId,
          );
          receipt = SkillReadReceipt.fromInvocation(skill);
        }
        yield await _eventRepository.appendUserMessage(
          turnId: turnId,
          groupId: turn.groupId,
          content: seed.text,
          kind: seed.kind,
          attachments: seed.attachments,
          extraPayloadJson: {
            if (seed.messageId != null) 'messageId': seed.messageId,
            if (receipt != null)
              SkillReadReceipt.inputEventKey: receipt.toJson(),
          },
        );
      }
    } else {
      final userAttachments = _extractUserAttachments(turn);
      yield await _eventRepository.appendUserMessage(
        turnId: turnId,
        groupId: turn.groupId,
        content: turn.userInput,
        attachments: userAttachments,
      );
    }

    yield* _continueTurnLoop(
      turn: turn,
      config: config,
      consecutiveFailures: 0,
    );
  }

  Future<ChatEvent> _appendExplicitSkill({
    required int turnId,
    required int groupId,
    required InvokedSkillContext skill,
    int? sourceMessageId,
    SkillInvocationSource source = SkillInvocationSource.user,
  }) =>
      _eventRepository.appendUserMessage(
        turnId: turnId,
        groupId: groupId,
        kind: ChatEventUserMessageKind.systemReminder,
        content: const InvokedSkillReminderBuilder().build(skill),
        extraPayloadJson: {
          InvokedSkillContext.explicitEventKey:
              SkillInvocationGuard.reminderPayload(skill, source),
          if (sourceMessageId != null) 'sourceMessageId': sourceMessageId,
        },
      );

  List<ChatAttachment> _extractUserAttachments(ChatTurn? turn) {
    final runtimeContext =
        turn?.providerStateJson?[SessionRuntimeMarkerService.runtimeContextKey];
    if (runtimeContext is! Map) {
      return const <ChatAttachment>[];
    }
    final rawAttachments = runtimeContext['user_attachments'];
    if (rawAttachments is! List) {
      Logger.temp(
        _tag,
        'attachments.turn_runtime_context_missing',
        reason: 'diagnose_image_attachment_context_chain',
        data: {
          'turnId': turn?.id,
          'groupId': turn?.groupId,
          'runtimeContextKeys':
              runtimeContext.keys.map((key) => '$key').toList(),
        },
      );
      return const <ChatAttachment>[];
    }
    final attachments = rawAttachments
        .whereType<Map>()
        .map(
          (item) => ChatAttachment.fromJson(
            Map<String, dynamic>.from(item),
          ),
        )
        .toList(growable: false);
    Logger.temp(
      _tag,
      'attachments.turn_runtime_context_extracted',
      reason: 'diagnose_image_attachment_context_chain',
      data: {
        'turnId': turn?.id,
        'groupId': turn?.groupId,
        'attachmentCount': attachments.length,
        'localIds':
            attachments.map((attachment) => attachment.localId).toList(),
        'hasProviderDataUrl': attachments
            .map(
              (attachment) =>
                  attachment.providerFileRefJson?['data_url'] is String &&
                  (attachment.providerFileRefJson?['data_url'] as String)
                      .trim()
                      .isNotEmpty,
            )
            .toList(),
      },
    );
    return attachments;
  }

  List<_TurnUserMessageSeed> _extractSeededUserMessages(ChatTurn? turn) {
    final runtimeContext =
        turn?.providerStateJson?[SessionRuntimeMarkerService.runtimeContextKey];
    if (runtimeContext is! Map) {
      return const <_TurnUserMessageSeed>[];
    }
    final rawMessages = runtimeContext[_seededUserMessagesRuntimeContextKey];
    if (rawMessages is! List) {
      return const <_TurnUserMessageSeed>[];
    }
    return rawMessages
        .whereType<Map>()
        .map((item) => _TurnUserMessageSeed.fromJson(
              Map<String, dynamic>.from(item),
            ))
        .toList(growable: false);
  }

  Future<bool> _isPendingStep(
    int turnId,
    int? stepId,
    String? providerCallId,
  ) async {
    if (_stepRepository == null) return true;
    if (stepId == null) return false;
    final step = await _stepRepository!.getStep(stepId);
    return step != null &&
        step.turnId == turnId &&
        step.status == ChatTurnStepStatus.planned &&
        (step.providerCallId ?? '').trim() == (providerCallId ?? '').trim();
  }

  Stream<ChatEvent> resumeAfterConfirmation({
    required int turnId,
    required ToolInvocation invocation,
    required ChatConfig config,
    bool trustTool = false,
  }) async* {
    final currentTurn = await _requireTurn(turnId);
    final run = config.run;
    if (currentTurn.status != ChatTurnStatus.awaitingToolConfirmation ||
        (run != null &&
            (run.groupId != currentTurn.groupId || run.turnId != turnId)) ||
        !await _isPendingStep(
          turnId,
          invocation.stepId,
          invocation.providerCallId,
        )) {
      return;
    }
    final bindApproval = _toolCallService
            .findDefinition(invocation.toolName)
            ?.bindsApprovalTarget ==
        true;
    final approvedEvents =
        bindApproval ? await _eventRepository.listEventsByTurn(turnId) : null;
    final confirmed = bindApproval
        ? _storedApproval(approvedEvents!, invocation)
        : invocation;
    if (confirmed == null) return;
    final cancellation = run == null ? null : () => run.isCancellationRequested;
    final model = config.runtimeConfigOverride;
    final LocalAgentToolExecution? localAgentExecution = run != null &&
            run.phase == AgentRunPhase.running &&
            run.groupId == currentTurn.groupId &&
            run.turnId == turnId &&
            model != null
        ? (run: run, turnId: turnId, model: model, locale: config.promptLocale)
        : null;
    if (bindApproval &&
        localAgentExecution == null &&
        cancellation?.call() != true) {
      return;
    }
    Logger.trace(
      _tag,
      'interaction.resume_confirmation',
      data: {
        'turnId': turnId,
        'toolName': invocation.toolName,
        'stepId': invocation.stepId,
        'trustTool': trustTool,
      },
    );
    if (cancellation?.call() != true) {
      await _turnRepository.markRunning(turnId);
    }
    final controller = StreamController<ChatEvent>();
    unawaited(() async {
      try {
        final currentTurnEvents =
            approvedEvents ?? await _eventRepository.listEventsByTurn(turnId);
        Future<void> onExecutionStarted({
          required ToolInvocation invocation,
          required ToolAccessSnapshot toolAccess,
        }) async {
          final toolPayload = _buildToolInvocationPayload(
            invocation: invocation,
            toolAccess: toolAccess,
          );
          controller.add(
            await _eventRepository.appendToolExecutionStarted(
              turnId: turnId,
              groupId: currentTurn.groupId,
              content: invocation.summary,
              payloadJson: toolPayload,
            ),
          );
          if (invocation.stepId != null) {
            await _stepRepository?.markRunning(invocation.stepId!);
          }
        }

        final execution = cancellation?.call() == true
            ? ToolPreparationResult(
                toolResult: ToolResult.notExecutedAfterStop(
                    toolName: confirmed.toolName),
              )
            : bindApproval
                ? await _toolCallService.executeApprovedToolInvocation(
                    groupId: currentTurn.groupId,
                    invocation: confirmed,
                    currentTurnEvents: currentTurnEvents,
                    localAgentExecution: localAgentExecution!,
                    trustTool: trustTool,
                    isCancellationRequested: cancellation,
                    onExecutionStarted: onExecutionStarted,
                  )
                : await _toolCallService.executeToolInvocation(
                    groupId: currentTurn.groupId,
                    invocation: confirmed,
                    trustTool: trustTool,
                    currentTurnEvents: currentTurnEvents,
                    sideRuntimeConfigOverride: config.sideRuntimeConfigOverride,
                    sideModelUnavailable: config.sideModelUnavailable,
                    isCancellationRequested: cancellation,
                    onExecutionStarted: onExecutionStarted,
                  );

        await for (final event in _handleToolExecution(
          turn: currentTurn,
          invocation: confirmed,
          execution: execution,
          stepId: invocation.stepId,
        )) {
          controller.add(event);
        }

        final refreshedTurn =
            await _turnRepository.getTurn(turnId) ?? currentTurn;
        if (refreshedTurn.status == ChatTurnStatus.awaitingToolConfirmation &&
            execution.toolResult?.isSkipped != true) {
          return;
        }
        await for (final event in appendDeferredToolResults(
          stepRepository: _stepRepository,
          eventRepository: _eventRepository,
          turn: currentTurn,
          checkpointId: invocation.stepId,
        )) {
          controller.add(event);
        }
        if (refreshedTurn.status == ChatTurnStatus.running &&
            execution.toolResult?.isSkipped != true) {
          await for (final event in _continueTurnLoop(
            turn: refreshedTurn,
            config: config,
            consecutiveFailures:
                execution.toolResult?.status == ToolExecutionStatus.success
                    ? 0
                    : 1,
          )) {
            controller.add(event);
          }
        }
      } catch (error, stackTrace) {
        controller.addError(error, stackTrace);
      } finally {
        await controller.close();
      }
    }());

    yield* controller.stream;
  }

  ToolInvocation? _storedApproval(
    List<ChatEvent> events,
    ToolInvocation selected,
  ) {
    if (selected.stepId == null ||
        selected.status != ToolInvocationStatus.awaitingConfirmation) {
      return null;
    }
    final event = events
        .where((event) =>
            event.eventType == ChatEventType.assistantToolConfirmation)
        .lastOrNull;
    final payload = event?.payloadJson;
    if (payload == null) return null;
    final stored = ToolInvocation.fromJson(payload);
    if (stored.toolName != selected.toolName ||
        stored.stepId != selected.stepId ||
        stored.providerCallId != selected.providerCallId ||
        stored.status != ToolInvocationStatus.awaitingConfirmation ||
        !stored.requiresConfirmation) {
      return null;
    }
    return stored;
  }

  Stream<ChatEvent> resumeAfterQuestionAnswered({
    required int turnId,
    required AskUserQuestionRequest request,
    required AskUserQuestionResponse response,
    required ChatConfig config,
  }) async* {
    final currentTurn = await _requireTurn(turnId);
    if (request.agentTurnId != turnId ||
        currentTurn.status != ChatTurnStatus.awaitingUserInteraction ||
        !await _isPendingStep(turnId, request.stepId, request.providerCallId) ||
        config.run?.isCancellationRequested == true) {
      return;
    }
    final checkpoint = QuestionCheckpoint.restore(
      request,
      await _stepRepository?.listSteps(turnId) ?? const [],
    );
    if (checkpoint == null) return;
    if (checkpoint.calls.length > 1 &&
        checkpoint.prompt.questions.any(
            (item) => !response.answersByQuestionId.containsKey(item.id))) {
      // Incomplete forms remain actionable. An explicit skip has an entry
      // whose value is the empty string.
      return;
    }
    if (config.run?.isCancellationRequested == true) return;
    Logger.trace(
      _tag,
      'interaction.resumed',
      data: {
        'turnId': turnId,
        'questionCount': request.questions.length,
        'stepId': request.stepId,
      },
    );
    await _turnRepository.markRunning(turnId);
    for (final call in checkpoint.calls) {
      final answers = checkpoint.answersFor(call, response);
      final content = _formatUserInteractionTranscript(call, answers);
      yield await _eventRepository.appendUserInteractionResult(
        turnId: turnId,
        groupId: currentTurn.groupId,
        response: answers,
        content: content,
        payloadJson: {
          ...answers.toJson(),
          if ((call.providerCallId ?? '').trim().isNotEmpty)
            'providerCallId': call.providerCallId,
        },
      );
      if (call.stepId != null) {
        await _stepRepository?.markCompleted(
          call.stepId!,
          resultSummary: 'user_answered',
          resultJson: {...answers.toJson(), 'transcriptContent': content},
        );
      }
    }

    yield* appendDeferredToolResults(
      stepRepository: _stepRepository,
      eventRepository: _eventRepository,
      turn: currentTurn,
      checkpointId: checkpoint.calls.last.stepId,
    );
    final resumedTurn = await _turnRepository.getTurn(turnId) ?? currentTurn;
    yield* _continueTurnLoop(
      turn: resumedTurn,
      config: config,
      consecutiveFailures: 0,
    );
  }

  Stream<ChatEvent> _continueTurnLoop({
    required ChatTurn turn,
    required ChatConfig config,
    required int consecutiveFailures,
    int? continuedFromMessageId,
    Stopwatch? activeTime,
    DateTime? wallStartedAt,
  }) async* {
    final turnId = turn.id!;
    var failures = consecutiveFailures;

    final runtime =
        turn.providerStateJson?[SessionRuntimeMarkerService.runtimeContextKey];
    final activeSkills =
        runtime is Map ? runtime[SkillInvocationGuard.continuationKey] : null;
    if (activeSkills is List) {
      final existingEvents = await _eventRepository.listEventsByTurn(turnId);
      const guard = SkillInvocationGuard();
      for (final record in activeSkills.whereType<Map<String, dynamic>>()) {
        final skill = InvokedSkillContext.tryFromJson(record);
        if (config.run?.isCancellationRequested == true) return;
        if (skill == null ||
            guard.wasSkillInvoked(
                events: existingEvents,
                skillId: skill.skillId,
                skillName: skill.name)) {
          continue;
        }
        yield await _appendExplicitSkill(
          turnId: turnId,
          groupId: turn.groupId,
          skill: skill,
          source: SkillInvocationGuard.activationSource(record),
        );
      }
    }
    final maxActiveDuration = _limits.maxActiveDuration;
    final activeClock = activeTime ??
        (maxActiveDuration == null ? null : (Stopwatch()..start()));
    final wallStart = wallStartedAt ?? turn.createdAt;

    Duration? timeRemaining() {
      final maxDuration = _limits.maxDuration;
      final wall = maxDuration == null
          ? null
          : maxDuration - DateTime.now().difference(wallStart);
      final active = maxActiveDuration == null
          ? null
          : maxActiveDuration - activeClock!.elapsed;
      if (wall == null) return active;
      return active != null && active < wall ? active : wall;
    }

    bool hasTimeRemaining() {
      final remaining = timeRemaining();
      return remaining == null || remaining > Duration.zero;
    }

    while (config.run?.isCancellationRequested != true) {
      final currentTurn = await _turnRepository.getTurn(turnId) ?? turn;
      if (currentTurn.status != ChatTurnStatus.running) return;
      final maxToolCallsPerTurn = _limits.maxToolCallsPerTurn;
      if (maxToolCallsPerTurn != null &&
          currentTurn.toolCallCount >= maxToolCallsPerTurn) {
        yield await _stopForBudget(currentTurn, 'max_tool_calls_reached');
        break;
      }
      if (!hasTimeRemaining()) {
        yield await _stopForBudget(currentTurn, 'max_duration_reached');
        break;
      }
      final maxIterations = _limits.maxIterations;
      if (maxIterations != null &&
          currentTurn.iterationCount >= maxIterations) {
        yield await _stopForBudget(currentTurn, 'max_iterations_reached');
        break;
      }

      if (config.run?.isCancellationRequested == true) return;
      final insertedFollowUps =
          await _consumeSteerFollowUpsBeforePlanner(currentTurn);
      for (final event in insertedFollowUps) {
        yield event;
      }
      final transcript = await _transcriptBuilderService.loadTranscript(turnId);
      final budget = WebLookupBudget.from(currentTurn, transcript, _limits);
      final toolFailures = ToolFailureGuard.from(currentTurn, transcript);
      final prepared = await _sessionContextService?.preparePlannerIteration(
        limits: _limits,
        groupId: currentTurn.groupId,
        currentTurnId: turnId,
        currentTurnTranscript: transcript,
        config: config,
      );
      if (config.run?.isCancellationRequested == true) return;
      if (prepared?.compaction case final compaction?) {
        final compactionRestart = await _restartCompactedTurn(
          turn: currentTurn,
          compactionResult: compaction,
          budget: budget,
          toolFailures: toolFailures,
          transcript: transcript,
          config: config,
        );
        if (compactionRestart.boundaryEvent != null) {
          yield compactionRestart.boundaryEvent!;
        }
        yield* _continueTurnLoop(
          turn: compactionRestart.continuationTurn,
          config: config,
          consecutiveFailures: failures,
          activeTime: activeClock,
          wallStartedAt: wallStart,
          continuedFromMessageId: continuedFromMessageId ??
              ChatEvent.firstInputMessageId(transcript, currentTurn.groupId),
        );
        break;
      }
      Logger.trace(
        _tag,
        'planner.start',
        data: {
          'turnId': turnId,
          'iteration': currentTurn.iterationCount,
          'toolCalls': currentTurn.toolCallCount,
          'transcriptEvents': transcript.length,
          if (budget.used > 0) 'webRoundsUsed': budget.used,
          if (budget.used > 0) 'webRoundsRemaining': budget.remaining,
        },
      );
      Logger.d(
        _tag,
        'planning iteration=${currentTurn.iterationCount} toolCalls=${currentTurn.toolCallCount} transcriptEvents=${transcript.length}',
      );
      Logger.d(
        _tag,
        'transcript summary turnId=$turnId ${_summarizeTranscript(transcript)}',
      );
      final steps = _stepRepository == null
          ? <ChatTurnStep>[]
          : await _stepRepository!.listSteps(turnId);
      final carriers = prepared?.carriers ??
          [
            ..._fallbackPlannerCarriers(transcript),
            if (webLookupReminder(transcript, config.promptLocale,
                    budget: budget)
                case final hint?)
              SyntheticCarrier.user(hint),
          ];
      final group = await _chatStorage.getGroupById(currentTurn.groupId);
      if (group == null) {
        throw StateError(
          'Group ${currentTurn.groupId} not found while planning turn $turnId',
        );
      }
      if (config.run?.isCancellationRequested == true) return;
      // Input can arrive during context preparation. Only interrupt a live
      // planner request, never a tool execution or a suspended checkpoint.
      if (_hasWaitingSteer(currentTurn.groupId)) continue;
      final remaining = timeRemaining();
      if (remaining != null && remaining <= Duration.zero) {
        yield await _stopForBudget(currentTurn, 'max_duration_reached');
        break;
      }
      final run = config.run;
      final planner = run?.beginPlannerRequest();
      final canReplan = maxIterations == null ||
          currentTurn.iterationCount + 1 < maxIterations;
      void onInput() {
        if (canReplan && _hasWaitingSteer(currentTurn.groupId)) {
          planner?.interrupt();
        }
      }

      final plannerCarriers =
          _ephemeralVisualBuffer.attachToCarriers(carriers);
      final ModelTurnDecision? result;
      var deadlineReached = false;
      _followUpDispatchQueue?.addListener(onInput);
      try {
        final request = _plannerService.planNextDecision(
          turn: currentTurn,
          transcript: transcript,
          steps: steps,
          config: config,
          limits: _limits,
          carriers: plannerCarriers,
          historyReminder: prepared?.historyReminder,
          activeApiStyle: currentTurn.providerStyle ??
              ChatTurnProviderStyle.openaiChatCompletions,
          currentTurnRunning: true,
        );
        result = remaining == null
            ? await request
            : await request.timeout(remaining, onTimeout: () {
                deadlineReached = true;
                planner?.interrupt();
                return null;
              });
      } finally {
        _followUpDispatchQueue?.removeListener(onInput);
        run?.endPlannerRequest();
      }
      if (run?.isCancellationRequested == true) return;
      if (deadlineReached) {
        yield await _stopForBudget(currentTurn, 'max_duration_reached');
        break;
      }
      if (planner?.isCancellationRequested == true) {
        Logger.trace(_tag, 'planner.steered', data: {
          'turnId': turnId,
          'groupId': currentTurn.groupId,
          'iteration': currentTurn.iterationCount,
        });
        // No complete provider decision exists to replay. Leave accepted tool
        // results intact, and claim the new input only at the next boundary.
        await config.onPlannerInterrupted?.call();
        await _turnRepository.incrementIteration(turnId);
        continue;
      }
      final decision = (result == null
              ? null
              : toolFailures.enforce(budget.enforce(result))) ??
          const ModelTurnDecision(
            toolCalls: [],
            assistantMessage: '这次模型请求失败了。可以重新编辑问题，或换个模型再发送。',
            diagnosticCode: 'planner_request_failed',
            providerState: {},
            isTerminal: true,
          );
      Logger.trace(
        _tag,
        'planner.done',
        data: {
          'turnId': turnId,
          'diagnosticCode': decision.diagnosticCode,
          'toolCalls': decision.toolCalls.length,
          'isTerminal': decision.isTerminal,
        },
      );
      await _persistDecisionRuntimeState(
        turnId: turnId,
        turn: currentTurn,
        decision: decision,
      );
      final runtimeTurn = await _turnRepository.getTurn(turnId) ?? currentTurn;
      // Persist the provider's raw assistant message for round-trip replay
      // (spec 2026-05-22). One event per planner iteration with content.
      final rawAssistantMessage =
          decision.providerState['raw_assistant_message'];
      if (rawAssistantMessage is Map<String, dynamic> &&
          decision.providerStyle != null) {
        yield await _eventRepository.appendAssistantTurnSnapshot(
          turnId: turnId,
          groupId: runtimeTurn.groupId,
          apiStyle: decision.providerStyle!,
          rawAssistantMessageJson: rawAssistantMessage,
        );
      }
      final plannerAssistantMessage = (decision.assistantMessage ?? '').trim();
      final shouldPersistPlannerMessage = plannerAssistantMessage.isNotEmpty &&
          !(decision.isTerminal && decision.toolCalls.isEmpty);
      if (shouldPersistPlannerMessage) {
        yield await _eventRepository.appendAssistantPlannerMessage(
          turnId: turnId,
          groupId: runtimeTurn.groupId,
          content: plannerAssistantMessage,
          payloadJson: {
            'diagnosticCode': decision.diagnosticCode,
            'isTerminal': decision.isTerminal,
            if (_logicalIdForPlannerMessage(decision) != null)
              'logicalId': _logicalIdForPlannerMessage(decision),
            if ((decision.providerState['response_id'] ?? '')
                .toString()
                .trim()
                .isNotEmpty)
              'responseId': decision.providerState['response_id'],
          },
        );
      }
      final decisionResponseId = _resolveDecisionResponseId(decision);
      if (decision.toolCalls.isEmpty && decision.skippedToolCalls.isNotEmpty) {
        // Even an entirely filtered snapshot needs matching tool results.
        yield* recordSkippedToolCalls(
          turn: runtimeTurn,
          stepRepository: _stepRepository,
          eventRepository: _eventRepository,
          calls: decision.skippedToolCalls,
          responseId: decisionResponseId,
        );
        final refusal = decision.skippedToolCalls
                .any((entry) => entry.reason == ToolFailureGuard.skipReason)
            ? ToolFailureGuard.skipReason
            : WebLookupBudget.skipReason;
        if (!decision.isTerminal &&
            decision.skippedToolCalls.any((entry) => entry.reason == refusal)) {
          // Only an entirely refused decision uses the repair opportunity.
          // Partial batches can still finish or resume other authorized work.
          yield await _eventRepository.appendTurnStatus(
            turnId: turnId,
            groupId: runtimeTurn.groupId,
            content: refusal,
            continuedFromMessageId: continuedFromMessageId,
          );
          continuedFromMessageId = null;
          await _turnRepository.incrementIteration(turnId);
          continue;
        }
      }
      if (decision.toolCalls.isNotEmpty) {
        final reasoningEvent = await _appendVisibleReasoningIfPresent(
          turnId: turnId,
          groupId: runtimeTurn.groupId,
          decision: decision,
          scope: 'tool_use',
        );
        if (reasoningEvent != null) {
          yield reasoningEvent;
        }
        await _turnRepository.incrementIteration(turnId);
        yield await _eventRepository.appendTurnStatus(
          turnId: turnId,
          groupId: runtimeTurn.groupId,
          content: _decisionStatusContent(decision),
          continuedFromMessageId: continuedFromMessageId,
        );
        // Subsequent tool calls and resumed attempts read this status.
        continuedFromMessageId = null;

        if (config.run?.isCancellationRequested == true) return;
        if (_hasWaitingSteer(runtimeTurn.groupId)) {
          // The planner never saw this input. Close its proposed calls before
          // adding the user message, without starting a tool or a checkpoint.
          // The next iteration checks the budget before claiming the input.
          final skipped = <SkippedToolCall>[
            ...decision.skippedToolCalls,
            for (final call in decision.toolCalls)
              (call: call, reason: 'pending_user_input'),
          ]..sort((a, b) => a.call.sequence.compareTo(b.call.sequence));
          yield* recordSkippedToolCalls(
            turn: runtimeTurn,
            stepRepository: _stepRepository,
            eventRepository: _eventRepository,
            calls: skipped,
            responseId: decisionResponseId,
          );
          continue;
        }

        DecisionToolExecutionSummary? executionSummary;
        final deliveryResults = <ChatEvent>[];
        final sharedStepId = _stepRepository == null ||
                decision.toolCalls.length != 1 ||
                decision.skippedToolCalls.isNotEmpty
            ? null
            : await _stepRepository!.createStep(
                ChatTurnStep(
                  turnId: turnId,
                  stepIndex: steps.length + 1,
                  providerResponseId: decisionResponseId,
                  providerCallId: decision.toolCalls.length == 1
                      ? decision.toolCalls.single.providerCallId
                      : null,
                  toolName: decision.toolCalls.length == 1
                      ? decision.toolCalls.single.toolName
                      : decision.toolCalls.map((c) => c.toolName).join(','),
                  toolArgsJson: decision.toolCalls.length == 1
                      ? decision.toolCalls.single.arguments
                      : const {},
                  status: ChatTurnStepStatus.planned,
                ),
              );
        if (config.run?.isCancellationRequested == true) return;
        await for (final update
            in _decisionToolCallExecutor.executeDecisionToolCalls(
          turn: runtimeTurn,
          decision: decision.copyWith(
            providerState: {
              ...decision.providerState,
              if (decisionResponseId != null) 'response_id': decisionResponseId,
            },
          ),
          config: config,
          consecutiveFailures: failures,
          sharedStepId: sharedStepId,
          hasTimeRemaining: hasTimeRemaining,
        )) {
          if (update.event != null) {
            final event = update.event!;
            if (event.eventType == ChatEventType.toolResult ||
                event.eventType == ChatEventType.toolError) {
              deliveryResults.add(event);
            }
            yield event;
          }
          if (update.summary != null) {
            executionSummary = update.summary!;
          }
        }

        failures = executionSummary?.consecutiveFailures ?? 0;

        if (executionSummary?.shouldStopFurtherExecution == true) {
          if (executionSummary?.enteredAwaitingConfirmation == true ||
              executionSummary?.enteredAwaitingUserInteraction == true) {
            break;
          }
          final refreshedTurn = await _turnRepository.getTurn(turnId) ?? turn;
          if (refreshedTurn.status == ChatTurnStatus.running) {
            continue;
          }
          break;
        }

        if (executionSummary != null &&
            !executionSummary.hasFailedStep &&
            TurnDelivery.requested(decision.toolCalls) &&
            TurnDelivery.verified(
              calls: decision.toolCalls,
              results: deliveryResults,
              steps: await _stepRepository?.listSteps(turnId) ?? const [],
            ) &&
            !_hasWaitingSteer(runtimeTurn.groupId)) {
          if (config.run?.isCancellationRequested == true) return;
          // Final lifecycle event, with no extra assistant bubble or LLM call.
          yield await _eventRepository.appendFinalAnswer(
            turnId: turnId,
            groupId: runtimeTurn.groupId,
            content: '',
            payloadJson: {
              'deliveryOnly': true,
              'resultSequences':
                  deliveryResults.map((e) => e.sequence).toList(),
            },
          );
          await _turnRepository.markCompleted(turnId,
              stopReason: 'visible_deliveries_ready');
          break;
        }
        failures = 0;
        continue;
      }

      if (config.run?.isCancellationRequested == true) return;
      if (decision.isTerminal &&
          (decision.assistantMessage ?? '').trim().isNotEmpty) {
        final reasoningEvent = await _appendVisibleReasoningIfPresent(
          turnId: turnId,
          groupId: runtimeTurn.groupId,
          decision: decision,
          scope: 'final_answer',
        );
        if (reasoningEvent != null) {
          yield reasoningEvent;
        }
        yield await _eventRepository.appendTurnStatus(
          turnId: turnId,
          groupId: runtimeTurn.groupId,
          content: _decisionStatusContent(decision),
          continuedFromMessageId: continuedFromMessageId,
        );
        Logger.i(
          _tag,
          'planner chose final response path for turnId=$turnId responsePreview=${_preview(decision.assistantMessage ?? '')}',
        );

        if (_isPlannerFailure(decision)) {
          Logger.w(
            _tag,
            '${decision.diagnosticCode} ends turnId=$turnId without a successful answer',
          );
          yield await _eventRepository.appendFinalAnswer(
            turnId: turnId,
            groupId: runtimeTurn.groupId,
            content: decision.assistantMessage ?? '规划请求失败',
            payloadJson: _buildFinalAnswerPayload(
              turnId: turnId,
              decision: decision,
            ),
          );
          await _turnRepository.markFailed(
            turnId,
            errorMessage: decision.diagnosticCode,
          );
          break;
        }

        final answerTranscript =
            await _transcriptBuilderService.loadTranscript(turnId);
        final latestAssistantText = decision.assistantMessage ?? '';
        Logger.trace(
          _tag,
          'turn.terminal_response_ready',
          data: {
            'turnId': turnId,
            'responsePreview': _preview(latestAssistantText),
          },
        );
        final verifyResult = await _turnVerifier.verifyCanStop(
          turn: runtimeTurn,
          transcript: answerTranscript,
          steps: _stepRepository == null
              ? const []
              : await _stepRepository!.listSteps(turnId),
          latestAssistantText: latestAssistantText,
          limits: _limits,
        );
        if (config.run?.isCancellationRequested == true) return;

        if (verifyResult.canStop) {
          Logger.trace(
            _tag,
            'turn.done',
            data: {
              'turnId': turnId,
              'reason': verifyResult.reason,
            },
          );
          yield await _eventRepository.appendFinalAnswer(
            turnId: turnId,
            groupId: runtimeTurn.groupId,
            content: latestAssistantText,
            payloadJson: _buildFinalAnswerPayload(
              turnId: turnId,
              decision: decision,
            ),
          );
          await _turnRepository.markCompleted(
            turnId,
            stopReason: verifyResult.reason,
            finalResponseText: latestAssistantText,
          );
          break;
        }

        yield await _eventRepository.appendTurnStatus(
          turnId: turnId,
          groupId: runtimeTurn.groupId,
          content: verifyResult.reason,
        );
        Logger.w(
          _tag,
          'stop verifier requested another iteration for turnId=$turnId reason=${verifyResult.reason}',
        );
        Logger.trace(
          _tag,
          'turn.verifier_retry',
          data: {
            'turnId': turnId,
            'reason': verifyResult.reason,
          },
        );
        await _turnRepository.incrementIteration(turnId);
        continue;
      }

      Logger.trace(
        _tag,
        'turn.failed',
        level: LogLevel.error,
        data: {
          'turnId': turnId,
          'reason': 'planner_no_terminal_decision',
        },
      );
      await _turnRepository.markFailed(
        turnId,
        errorMessage: 'planner_no_terminal_decision',
      );
      yield await _eventRepository.appendTurnStatus(
        turnId: turnId,
        groupId: runtimeTurn.groupId,
        content: 'planner_no_terminal_decision',
      );
      break;
    }
  }

  Future<ChatEvent> _stopForBudget(ChatTurn turn, String reason) async {
    Logger.trace(_tag, 'turn.failed', level: LogLevel.warning, data: {
      'turnId': turn.id,
      'reason': reason,
    });
    await _turnRepository.markFailed(turn.id!, errorMessage: reason);
    return _eventRepository.appendTurnStatus(
      turnId: turn.id!,
      groupId: turn.groupId,
      content: reason,
    );
  }

  bool _hasWaitingSteer(int groupId) =>
      _followUpDispatchQueue?.hasWaitingSteer(groupId) ?? false;

  Future<List<ChatEvent>> _consumeSteerFollowUpsBeforePlanner(
    ChatTurn turn,
  ) async {
    final queue = _followUpDispatchQueue;
    final turnId = turn.id;
    if (queue == null || turnId == null) {
      return const <ChatEvent>[];
    }
    final pending = queue.takeSteerForPlanner(turn.groupId);
    if (pending.isEmpty) {
      return const <ChatEvent>[];
    }
    try {
      final existingEvents = await _eventRepository.listEventsByTurn(turnId);
      final kind = _isStartUserSegment(existingEvents)
          ? ChatEventUserMessageKind.start
          : ChatEventUserMessageKind.followUp;
      final appendedEvents = <ChatEvent>[];
      for (final pendingEntry in pending) {
        for (final request in _flattenPendingRequests(pendingEntry.request)) {
          final active = const SkillInvocationGuard()
              .activeSkills([...existingEvents, ...appendedEvents]);
          final activation = await _explicitSkillParser?.parse(
            request.text,
            activeSkills: active.values
                .map(InvokedSkillContext.tryFromJson)
                .whereType<InvokedSkillContext>(),
          );
          final skill = activation?.invokedSkill;
          SkillReadReceipt? receipt;
          if (skill != null &&
              !const SkillInvocationGuard().wasSkillInvoked(
                events: [...existingEvents, ...appendedEvents],
                skillId: skill.skillId,
                skillName: skill.name,
              )) {
            appendedEvents.add(await _appendExplicitSkill(
              turnId: turnId,
              groupId: turn.groupId,
              skill: skill,
            ));
            receipt = SkillReadReceipt.fromInvocation(skill);
          }
          final cleaned = activation?.cleanedUserText;
          appendedEvents.add(await _eventRepository.appendUserMessage(
            turnId: turnId,
            groupId: turn.groupId,
            content:
                cleaned == null || cleaned.isEmpty ? request.text : cleaned,
            kind: kind,
            attachments: request.attachments,
            // Seeded and queued inputs already have timeline rows. Only these
            // entries first reach the timeline when a planner consumes them.
            extraPayloadJson: {
              'dispatchMode': SendMessageDispatchMode.steer.name,
              if (receipt != null)
                SkillReadReceipt.inputEventKey: receipt.toJson(),
            },
          ));
        }
        queue.acknowledge([pendingEntry]);
      }
      return appendedEvents;
    } catch (_) {
      queue.reject(pending);
      rethrow;
    }
  }

  bool _isStartUserSegment(List<ChatEvent> events) {
    return events
        .every((event) => event.eventType == ChatEventType.userMessage);
  }

  List<SendMessageRequest> _flattenPendingRequests(SendMessageRequest request) {
    return <SendMessageRequest>[
      SendMessageRequest(
        text: request.text,
        attachments: request.attachments,
        allowUnsupportedImageInputAttempt:
            request.allowUnsupportedImageInputAttempt,
        dispatchMode: request.dispatchMode,
      ),
      ...request.additionalStartMessages.expand(_flattenPendingRequests),
    ];
  }

  Future<_AutoCompactionRestartResult> _restartCompactedTurn({
    required ChatTurn turn,
    required ActiveTurnCompactionApplyResult compactionResult,
    required WebLookupBudget budget,
    required ToolFailureGuard toolFailures,
    required List<ChatEvent> transcript,
    required ChatConfig config,
  }) async {
    final continuationTurnId = await _turnRepository.createCompactionContinuation(
      turn.id!,
      ChatTurn(
        groupId: turn.groupId,
        status: ChatTurnStatus.running,
        userInput: compactionResult.continuationUserInput,
        goalSummary: turn.goalSummary,
        iterationCount: turn.iterationCount,
        toolCallCount: turn.toolCallCount,
        providerStyle: turn.providerStyle,
        modelName: turn.modelName,
        providerStateJson: _buildContinuationProviderState(
            turn, compactionResult, budget, toolFailures, transcript),
      ),
    );
    config.run?.bindContinuation(
        previousTurnId: turn.id!, turnId: continuationTurnId);
    final published =
        await _sessionContextService!.publishActiveCompaction(compactionResult);
    final continuationTurn = await _requireTurn(continuationTurnId);
    Logger.i(
      _tag,
      'auto compaction restarted turn ${turn.id} as continuation turn $continuationTurnId',
    );
    return _AutoCompactionRestartResult(
      continuationTurn: continuationTurn,
      boundaryEvent: published.boundaryEvent,
    );
  }

  Map<String, dynamic>? _buildContinuationProviderState(
    ChatTurn turn,
    ActiveTurnCompactionApplyResult result,
    WebLookupBudget budget,
    ToolFailureGuard toolFailures,
    List<ChatEvent> transcript,
  ) {
    final runtimeContext =
        turn.providerStateJson?[SessionRuntimeMarkerService.runtimeContextKey];
    final context = runtimeContext is Map
        ? Map<String, dynamic>.from(runtimeContext)
        : <String, dynamic>{};
    if (budget.used > 0 || budget.refused) {
      context[WebLookupBudget.runtimeKey] = budget.toContinuation();
    } else {
      context.remove(WebLookupBudget.runtimeKey);
    }
    final failures = toolFailures.toContinuation();
    if (failures.isEmpty) {
      context.remove(ToolFailureGuard.runtimeKey);
    } else {
      context[ToolFailureGuard.runtimeKey] = failures;
    }
    final activeSkills = const SkillInvocationGuard().activeSkills(transcript);
    if (activeSkills.isEmpty) {
      context.remove(SkillInvocationGuard.continuationKey);
    } else {
      context[SkillInvocationGuard.continuationKey] =
          activeSkills.values.toList(growable: false);
    }
    // Keep the parent link even when the summary budget admits no updates.
    // A restart can interrupt the continuation before it emits any events.
    context[ActiveTurnCompactionApplyResult.updatesKey] = {
      'turnId': result.coveredUntilTurnId,
      'entries': result.continuationUpdates,
    };
    return {SessionRuntimeMarkerService.runtimeContextKey: context};
  }

  List<PlannerContextCarrier> _fallbackPlannerCarriers(
    List<ChatEvent> transcript,
  ) {
    Logger.w(
      _tag,
      'sessionContextService unavailable, using fallback planner carriers',
    );
    return SessionContextService.transcriptCarriers(transcript);
  }

  @visibleForTesting
  List<PlannerContextCarrier> debugFallbackPlannerCarriersForTest(
    List<ChatEvent> transcript,
  ) {
    return _fallbackPlannerCarriers(transcript);
  }

  Future<void> _persistDecisionRuntimeState({
    required int turnId,
    required ChatTurn turn,
    required ModelTurnDecision decision,
  }) async {
    final nextProviderStyle = decision.providerStyle;
    final nextModelName = decision.modelName;
    // A provider reply can replace its own state, never the host's record of
    // accepted user input. Compaction and draft recovery use the parent link.
    const runtimeKey = SessionRuntimeMarkerService.runtimeContextKey;
    const updatesKey = ActiveTurnCompactionApplyResult.updatesKey;
    final runtime = turn.providerStateJson?[runtimeKey];
    final nextProviderState = decision.providerState.isEmpty
        ? null
        : (Map<String, dynamic>.from(decision.providerState)
          ..remove(runtimeKey));
    if (nextProviderState != null && runtime is Map) {
      final preservedRuntime = <String, dynamic>{
        if (runtime[TurnModelBinding.key] is Map)
          TurnModelBinding.key: runtime[TurnModelBinding.key],
        if (runtime[updatesKey] is Map) updatesKey: runtime[updatesKey],
        if (runtime[updatesKey] is Map &&
            runtime[WebLookupBudget.runtimeKey] is Map)
          WebLookupBudget.runtimeKey: runtime[WebLookupBudget.runtimeKey],
        if (runtime[updatesKey] is Map &&
            runtime[ToolFailureGuard.runtimeKey] is Map)
          ToolFailureGuard.runtimeKey: runtime[ToolFailureGuard.runtimeKey],
        if (runtime['trace_turn_id'] is String &&
            (runtime['trace_turn_id'] as String).trim().isNotEmpty)
          'trace_turn_id': runtime['trace_turn_id'],
        if (runtime['workspace_id'] is String &&
            (runtime['workspace_id'] as String).trim().isNotEmpty)
          'workspace_id': runtime['workspace_id'],
        if (runtime[SessionRuntimeMarkerService.workspaceChangeReminderKey]
                is String &&
            (runtime[SessionRuntimeMarkerService.workspaceChangeReminderKey]
                    as String)
                .trim()
                .isNotEmpty)
          SessionRuntimeMarkerService.workspaceChangeReminderKey:
              runtime[SessionRuntimeMarkerService.workspaceChangeReminderKey],
        if (runtime[SkillInvocationGuard.continuationKey] is List)
          SkillInvocationGuard.continuationKey:
              runtime[SkillInvocationGuard.continuationKey],
      };
      if (preservedRuntime.isNotEmpty) {
        nextProviderState[runtimeKey] = preservedRuntime;
      }
    }
    final hasChanges = nextProviderStyle != null ||
        nextModelName != null ||
        nextProviderState != null;
    if (!hasChanges) {
      return;
    }
    await _turnRepository.updateRuntimeState(
      turnId,
      providerStyle: nextProviderStyle ?? turn.providerStyle,
      modelName: nextModelName ?? turn.modelName,
      providerStateJson: nextProviderState ?? turn.providerStateJson,
    );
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

  Future<ChatEvent?> _appendVisibleReasoningIfPresent({
    required int turnId,
    required int groupId,
    required ModelTurnDecision decision,
    required String scope,
  }) {
    final visibleReasoning = decision.visibleReasoning?.trim();
    if (visibleReasoning == null || visibleReasoning.isEmpty) {
      return Future.value(null);
    }
    return _eventRepository.appendAssistantReasoningDelta(
      turnId: turnId,
      groupId: groupId,
      content: visibleReasoning,
      scope: scope,
      payloadJson: _buildReasoningPayload(
        turnId: turnId,
        decision: decision,
      ),
    );
  }

  Map<String, dynamic>? _buildReasoningPayload({
    required int turnId,
    required ModelTurnDecision decision,
  }) {
    final identity = _readStreamingPreviewIdentity(decision);
    final messageId = identity?['messageId']?.toString().trim();
    final blockId = identity?['reasoningBlockId']?.toString().trim();
    final logicalId = _logicalIdForReasoningDecision(
      turnId: turnId,
      decision: decision,
    );
    if ((messageId == null ||
            messageId.isEmpty ||
            blockId == null ||
            blockId.isEmpty) &&
        logicalId == null) {
      return null;
    }
    return {
      if (messageId != null && messageId.isNotEmpty)
        'previewMessageId': messageId,
      if (blockId != null && blockId.isNotEmpty)
        'previewContentBlockId': blockId,
      if (logicalId != null) 'logicalId': logicalId,
      if (_resolveDecisionResponseId(decision) != null)
        'responseId': _resolveDecisionResponseId(decision),
    };
  }

  bool _isPlannerFailure(ModelTurnDecision decision) =>
      decision.diagnosticCode == 'planner_request_failed' ||
      decision.diagnosticCode ==
          PlannerOutputTruncatedException.diagnosticCode ||
      decision.diagnosticCode == 'planner_unsupported_tool' ||
      decision.diagnosticCode == ToolFailureGuard.terminalCode;

  Map<String, dynamic>? _buildFinalAnswerPayload({
    required int turnId,
    required ModelTurnDecision decision,
  }) {
    final identity = _readStreamingPreviewIdentity(decision);
    final messageId = identity?['messageId']?.toString().trim();
    final blockId = identity?['textBlockId']?.toString().trim();
    final isFailure = _isPlannerFailure(decision);
    final failureKind = decision.providerState['failure_kind'] as String?;
    final suggestsSettingsCheck =
        decision.providerState['suggests_settings_check'] == true;
    final payload = <String, dynamic>{
      'isFinalAnswer': true,
      'logicalId': 'final:$turnId',
      if (isFailure) 'messageStatus': MessageStatus.failed.name,
      if (isFailure && failureKind != null && failureKind.isNotEmpty)
        'failureKind': failureKind,
      if (isFailure && suggestsSettingsCheck) 'suggestsSettingsCheck': true,
      if (_resolveDecisionResponseId(decision) != null)
        'responseId': _resolveDecisionResponseId(decision),
    };
    if (messageId != null &&
        messageId.isNotEmpty &&
        blockId != null &&
        blockId.isNotEmpty) {
      payload['previewMessageId'] = messageId;
      payload['previewContentBlockId'] = blockId;
    }
    return payload;
  }

  String? _logicalIdForReasoningDecision({
    required int turnId,
    required ModelTurnDecision decision,
  }) {
    final responseId = _resolveDecisionResponseId(decision);
    if (decision.toolCalls.isNotEmpty) {
      if (responseId == null || responseId.isEmpty) {
        return null;
      }
      return 'toolReasoning:$responseId';
    }
    return 'finalReasoning:$turnId';
  }

  String? _logicalIdForPlannerMessage(ModelTurnDecision decision) {
    if (decision.toolCalls.isEmpty) {
      return null;
    }
    final responseId = _resolveDecisionResponseId(decision);
    if (responseId == null || responseId.isEmpty) {
      return null;
    }
    return 'toolText:$responseId';
  }

  Map<String, dynamic>? _readStreamingPreviewIdentity(
      ModelTurnDecision decision) {
    final identity = decision.providerState['streaming_preview_identity'];
    if (identity is Map<String, dynamic>) {
      return identity;
    }
    if (identity is Map) {
      return identity.cast<String, dynamic>();
    }
    return null;
  }

  Stream<ChatEvent> _handleToolExecution({
    required ChatTurn turn,
    required ToolInvocation invocation,
    required ToolPreparationResult execution,
    int? stepId,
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
    final toolInvocation = execution.toolInvocation;
    final toolPayload = _buildToolInvocationPayload(
      invocation: toolInvocation ?? invocation,
      toolAccess: execution.toolAccess,
    );

    if (toolInvocation != null && toolInvocation.requiresConfirmation) {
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
        content: toolInvocation?.summary ?? invocation.summary,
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
            toolCallId: invocation.providerCallId,
          )
        : null;
    if (ephemeralVisual != null) {
      _ephemeralVisualBuffer.record(ephemeralVisual);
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
          'toolName': invocation.toolName,
          'error': persistedToolResult.errorMessage ?? 'tool_execution_failed',
        },
      );
      Logger.w(
        _tag,
        'tool execution failed for ${invocation.toolName}: ${persistedToolResult.errorMessage ?? 'tool_execution_failed'}',
      );
      yield await _eventRepository.appendToolError(
        turnId: turnId,
        groupId: groupId,
        content: persistedToolResult.summary,
        errorCode: persistedToolResult.errorMessage,
        payloadJson: {
          ...persistedToolResult.toJson(),
          if (stepId != null) 'stepId': stepId,
          if ((invocation.providerCallId ?? '').trim().isNotEmpty)
            'providerCallId': invocation.providerCallId!.trim(),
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

      final maxConsecutiveFailures = _limits.maxConsecutiveFailures;
      if (maxConsecutiveFailures != null && maxConsecutiveFailures <= 1) {
        await _turnRepository.markFailed(
          turnId,
          errorMessage:
              persistedToolResult.errorMessage ?? 'tool_execution_failed',
        );
        return;
      }
      return;
    }

    Logger.d(
      _tag,
      'tool execution succeeded for ${invocation.toolName}: ${persistedToolResult.summary}',
    );
    await _applyToolRuntimeContextUpdates(
      turnId: turnId,
      workspaceChangeReminder:
          persistedToolResult.data['workspaceChangeReminder'] as String?,
      workspaceId: persistedToolResult.data['workspaceId'] as String?,
    );
    Logger.trace(
      _tag,
      'tool.done',
      data: {
        'turnId': turnId,
        'stepId': stepId,
        'toolName': invocation.toolName,
      },
    );
    yield await _eventRepository.appendToolResult(
      turnId: turnId,
      groupId: groupId,
      content: persistedToolResult.summary,
      payloadJson: {
        ...persistedToolResult.toJson(),
        if (stepId != null) 'stepId': stepId,
        if ((invocation.providerCallId ?? '').trim().isNotEmpty)
          'providerCallId': invocation.providerCallId!.trim(),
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

  Future<void> _applyToolRuntimeContextUpdates({
    required int turnId,
    String? workspaceChangeReminder,
    String? workspaceId,
  }) async {
    if ((workspaceChangeReminder == null ||
            workspaceChangeReminder.trim().isEmpty) &&
        (workspaceId == null || workspaceId.trim().isEmpty)) {
      return;
    }
    final turn = await _turnRepository.getTurn(turnId);
    if (turn == null) {
      return;
    }
    final providerState =
        Map<String, dynamic>.from(turn.providerStateJson ?? const {});
    final runtimeContext = Map<String, dynamic>.from(
      providerState[SessionRuntimeMarkerService.runtimeContextKey] as Map? ??
          const <String, dynamic>{},
    );
    if (workspaceChangeReminder != null &&
        workspaceChangeReminder.trim().isNotEmpty) {
      runtimeContext[SessionRuntimeMarkerService.workspaceChangeReminderKey] =
          workspaceChangeReminder.trim();
    }
    if (workspaceId != null && workspaceId.trim().isNotEmpty) {
      runtimeContext['workspace_id'] = workspaceId.trim();
    }
    providerState[SessionRuntimeMarkerService.runtimeContextKey] =
        runtimeContext;
    await _turnRepository.updateRuntimeState(
      turnId,
      providerStyle: turn.providerStyle,
      modelName: turn.modelName,
      providerStateJson: providerState,
    );
  }

  Future<ChatTurn> _requireTurn(int turnId) async {
    final turn = await _turnRepository.getTurn(turnId);
    if (turn == null) {
      throw StateError('Turn $turnId not found');
    }
    return turn;
  }

  String _summarizeTranscript(List<ChatEvent> transcript) {
    if (transcript.isEmpty) {
      return 'events=0';
    }

    final counts = <String, int>{};
    for (final event in transcript) {
      counts.update(
        event.eventType.name,
        (value) => value + 1,
        ifAbsent: () => 1,
      );
    }
    final parts =
        counts.entries.map((entry) => '${entry.key}:${entry.value}').join(', ');
    return 'events=${transcript.length} [$parts]';
  }

  String _preview(String value) {
    final normalized = value.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (normalized.isEmpty) {
      return '<empty>';
    }
    if (normalized.length <= 160) {
      return normalized;
    }
    return '${normalized.substring(0, 160)}...';
  }

  String _decisionStatusContent(ModelTurnDecision decision) {
    final code = decision.diagnosticCode?.trim();
    if (decision.toolCalls.isNotEmpty) {
      if (code == 'planner_action_call_tool' &&
          decision.toolCalls.length == 1) {
        return '$code:${decision.toolCalls.first.toolName}';
      }
      if (code != null &&
          code.isNotEmpty &&
          code != 'planner_action_call_tools') {
        return code;
      }
      return 'planner_action_call_tools:${decision.toolCalls.map((call) => call.toolName).join(',')}';
    }
    if (code != null && code.isNotEmpty) {
      return code;
    }
    return 'planner_action_respond';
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

  String _formatUserInteractionTranscript(
    AskUserQuestionRequest request,
    AskUserQuestionResponse response,
  ) {
    final lines = <String>['User answered AskUserQuestion:'];
    for (final question in request.questions) {
      if (!response.answersByQuestionId.containsKey(question.id)) {
        continue;
      }
      final answer = response.answersByQuestionId[question.id] ?? '';
      final title =
          question.header.trim().isEmpty ? question.id : question.header;
      final normalizedAnswer =
          answer.trim().isEmpty ? '(skipped)' : answer.trim();
      lines.add('- $title: $normalizedAnswer');
    }
    return lines.join('\n');
  }
}

class _TurnUserMessageSeed {
  const _TurnUserMessageSeed({
    required this.text,
    required this.kind,
    this.messageId,
    this.attachments = const <ChatAttachment>[],
    this.invokedSkill,
  });

  final String text;
  final ChatEventUserMessageKind kind;

  /// Timeline row that starts this input, used as the history search boundary.
  final int? messageId;
  final List<ChatAttachment> attachments;
  final InvokedSkillContext? invokedSkill;

  factory _TurnUserMessageSeed.fromJson(Map<String, dynamic> json) {
    final kindName = json['kind']?.toString().trim();
    final kind = ChatEventUserMessageKind.values.firstWhere(
      (value) => value.name == kindName,
      orElse: () => ChatEventUserMessageKind.start,
    );
    final rawAttachments = json['attachments'];
    final attachments = rawAttachments is! List
        ? const <ChatAttachment>[]
        : rawAttachments
            .whereType<Map>()
            .map(
              (item) => ChatAttachment.fromJson(
                Map<String, dynamic>.from(item),
              ),
            )
            .toList(growable: false);
    return _TurnUserMessageSeed(
      text: json['text']?.toString() ?? '',
      kind: kind,
      messageId: json['messageId'] as int?,
      attachments: attachments,
      invokedSkill: InvokedSkillContext.tryFromJson(
        json[InvokedSkillContext.explicitEventKey],
      ),
    );
  }
}

class _AutoCompactionRestartResult {
  final ChatTurn continuationTurn;
  final ChatEvent? boundaryEvent;

  const _AutoCompactionRestartResult({
    required this.continuationTurn,
    required this.boundaryEvent,
  });
}
