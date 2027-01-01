import 'dart:async';
import 'dart:convert';

import 'package:ai_chat/providers/task_notifications.dart';
import 'package:ai_chat/providers/assistant_task_providers.dart';

import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/agent/chat_turn_step.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/models/chat/send_message_request.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/debug/streaming_trace_snapshot.dart';
import 'package:ai_chat/models/llm/streaming_message_event.dart';
import 'package:ai_chat/models/interaction/ask_user_question_request.dart';
import 'package:ai_chat/models/interaction/ask_user_question_response.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/models/skill/invoked_skill_context.dart';
import 'package:ai_chat/models/trace/chat_trace_event.dart';
import 'package:ai_chat/models/tool/tool_invocation.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/models/llm/base_llm.dart';
import 'package:ai_chat/models/llm/llm_config.dart';
import 'package:ai_chat/models/llm/llm_network_error.dart';
import 'package:ai_chat/providers/chat_collection_providers.dart';
import 'package:ai_chat/providers/chat_dependency_providers.dart';
import 'package:ai_chat/providers/chat_interaction_providers.dart';
import 'package:ai_chat/providers/chat_send_state_providers.dart';
import 'package:ai_chat/providers/chat_ui_providers.dart';
import 'package:ai_chat/providers/memory_providers.dart';
import 'package:ai_chat/providers/streaming_trace_providers.dart';
import 'package:ai_chat/repositories/chat_turn_step_repository.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/decision_tool_call_executor.dart';
import 'package:ai_chat/services/follow_up_dispatch_queue.dart';
import 'package:ai_chat/services/agent_run_manager.dart';
import 'package:ai_chat/services/assistant_task_service.dart';
import 'package:ai_chat/services/chat_trace_recorder.dart';
import 'package:ai_chat/services/debug/streaming_trace_recorder.dart';
import 'package:ai_chat/services/agent_planner_service.dart'
    show PlannerRequestTraceEvent, PlannerRequestTraceStage;
import 'package:ai_chat/services/session_runtime_marker_service.dart';
import 'package:ai_chat/models/session/session_runtime_config.dart';
import 'package:ai_chat/models/session/turn_model_binding.dart';
import 'package:ai_chat/models/llm/api_protocol_resolver.dart';
import 'package:ai_chat/services/skills/explicit_skill_invocation_parser.dart';
import 'package:ai_chat/services/prompt/assistant_profile_prompt.dart';
import 'package:ai_chat/services/prompt/prompt_locale.dart';
import 'package:ai_chat/services/turn_harness.dart';
import 'package:ai_chat/services/turn_delivery.dart';
import 'package:ai_chat/utils/logger.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'agent_event_processor.dart';

const String traceTurnIdPayloadKey = 'traceTurnId';
const String traceTurnIdRuntimeContextKey = 'trace_turn_id';

abstract class ChatSendCoordinator {
  Future<void> sendMessageRequest(
    SendMessageRequest request, {
    required VoidCallback scheduleAutoSummary,
    required VoidCallback cancelActiveStream,
  });

  Future<void> sendMessage(
    String text, {
    required VoidCallback scheduleAutoSummary,
    required VoidCallback cancelActiveStream,
  });

  Future<void> confirmToolInvocation(
    ChatMessage message, {
    bool trustTool = false,
  });

  Future<void> submitQuestionAnswers(
    ChatMessage message, {
    required AskUserQuestionResponse response,
  });

  Future<void> cancelToolInvocation(ChatMessage message);
}

class DefaultChatSendCoordinator implements ChatSendCoordinator {
  static const String _tag = 'ChatSendCoordinator';

  final Ref _ref;
  final ValueChanged<int>? _onTurnCompleted;
  final _draftFollowUps = <DateTime, FollowUpDispatchQueue>{};
  final _interactionClaims = <int>{};
  AssistantTaskService? _hookedAssistantService;
  VoidCallback? _detachAssistantHooks;

  AgentRunManager get _runs => _ref.read(agentRunManagerProvider);
  ChatSendStateNotifier _sendState(int? groupId) =>
      _ref.read(chatSendStateForGroupProvider(groupId).notifier);
  MessagesNotifier _messages(int groupId) =>
      _ref.read(messagesForGroupProvider(groupId).notifier);

  DefaultChatSendCoordinator(this._ref, {ValueChanged<int>? onTurnCompleted})
      : _onTurnCompleted = onTurnCompleted {
    _ref.listen<AssistantTaskService?>(
      assistantTaskServiceProvider,
      (_, next) => _attachAssistantHooks(next),
      fireImmediately: true,
    );
    _ref.onDispose(() {
      _detachAssistantHooks?.call();
      _detachAssistantHooks = null;
      _hookedAssistantService = null;
    });
  }

  void _attachAssistantHooks(AssistantTaskService? service) {
    if (identical(_hookedAssistantService, service)) return;
    _detachAssistantHooks?.call();
    _detachAssistantHooks = null;
    _hookedAssistantService = service;
    if (service == null) return;
    _detachAssistantHooks = service.registerCancellationHooks(
      onSuspendedTurnCancelled: ({
        required groupId,
        required turnId,
        updatedCard,
      }) {
        if (updatedCard != null) {
          _messages(groupId).replaceMessage(updatedCard);
          if (updatedCard.id != null &&
              updatedCard.payloadJson?['status'] == 'cancelled') {
            _ref
                .read(questionCardDraftsProvider.notifier)
                .clearDraft(updatedCard.id!);
          }
        }
        _ref.read(inAppTaskNoticesProvider.notifier).retainCurrentInteraction(
              groupId,
              null,
              throughTurnId: turnId,
            );
        _sendState(groupId).update(
          phase: ChatSendPhase.idle,
          isGenerating: false,
          clearStatusText: true,
        );
      },
      onQueuedRequestCancelled: ({
        required groupId,
        required requestId,
      }) {
        final queue = _ref.read(followUpDispatchQueueProvider(groupId));
        for (final entry in queue.entriesForGroup(groupId)) {
          if (entry.request.assistantRequestId == requestId &&
              entry.canWithdraw) {
            queue.withdraw(entry);
          }
        }
      },
    );
  }

  @override
  Future<void> sendMessage(
    String text, {
    required VoidCallback scheduleAutoSummary,
    required VoidCallback cancelActiveStream,
  }) async {
    await sendMessageRequest(
      SendMessageRequest(text: text),
      scheduleAutoSummary: scheduleAutoSummary,
      cancelActiveStream: cancelActiveStream,
    );
  }

  void recordPlannerRequestTrace(PlannerRequestTraceEvent event) {
    final traceRecorder = _ref
        .read(streamingTraceRecorderForGroupProvider(event.groupId).notifier);
    final persistentTraceRecorder = _ref.read(traceRecorderProvider);
    final traceId = streamingTraceIdForTurn(event.turnId);
    final details = <String, dynamic>{
      'agentTurnId': event.turnId,
      'requestId': event.requestId,
      if ((event.phase ?? '').trim().isNotEmpty) 'phase': event.phase!.trim(),
      if ((event.toolName ?? '').trim().isNotEmpty)
        'toolName': event.toolName!.trim(),
    };
    switch (event.stage) {
      case PlannerRequestTraceStage.requestStarted:
        traceRecorder.recordStage(
          traceId: traceId,
          turnId: event.turnId.toString(),
          stage: StreamingTraceStage.modelRequestStarted,
          timestamp: event.timestamp,
          details: details,
        );
        _recordPersistentPlannerTrace(
          recorder: persistentTraceRecorder,
          event: event,
          stage: ChatTraceStage.llmRequestStart,
          status: ChatTraceStatus.started,
          summary: 'planner request started',
          details: details,
        );
        break;
      case PlannerRequestTraceStage.firstChunk:
        traceRecorder.recordStage(
          traceId: traceId,
          turnId: event.turnId.toString(),
          stage: StreamingTraceStage.modelFirstChunk,
          timestamp: event.timestamp,
          details: details,
        );
        _recordPersistentPlannerTrace(
          recorder: persistentTraceRecorder,
          event: event,
          stage: ChatTraceStage.llmFirstToken,
          status: ChatTraceStatus.success,
          summary: 'planner first chunk received',
          details: details,
        );
        break;
      case PlannerRequestTraceStage.requestCompleted:
        traceRecorder.recordStage(
          traceId: traceId,
          turnId: event.turnId.toString(),
          stage: StreamingTraceStage.modelRequestCompleted,
          timestamp: event.timestamp,
          details: details,
        );
        _recordPersistentPlannerTrace(
          recorder: persistentTraceRecorder,
          event: event,
          stage: ChatTraceStage.llmDone,
          status: ChatTraceStatus.success,
          summary: 'planner request completed',
          details: details,
        );
        break;
    }
  }

  @override
  Future<void> sendMessageRequest(
    SendMessageRequest request, {
    required VoidCallback scheduleAutoSummary,
    required VoidCallback cancelActiveStream,
  }) async {
    var group = _ref.read(currentGroupProvider);
    if (group == null) {
      group = ChatGroup(
          title: '新对话', systemPrompt: _ref.read(systemPromptProvider));
      _ref.read(currentGroupProvider.notifier).state = group;
    }
    if (!group.isLocal) throw StateError('当前会话不属于本地 Agent');
    if (_flattenSendRequests(request).every(
      (input) => input.text.trim().isEmpty && input.attachments.isEmpty,
    )) {
      return;
    }
    var runtime = _ref.read(currentSessionRuntimeConfigProvider);
    final prompt = _ref.read(systemPromptProvider);
    var groupId = group.id;
    if (runtime == null &&
        groupId != null &&
        _ref.read(assistantTaskServiceProvider)?.homeGroupId == groupId) {
      final selected = await _ref
          .read(sessionRuntimeConfigServiceProvider)
          .createDraftRuntimeIfConfigured();
      runtime = selected?.copyWith(groupId: groupId);
    }
    PendingFollowUpRequest? opening;
    if (groupId == null) {
      final pending = _draftFollowUps[group.createdAt];
      if (pending != null) {
        pending.enqueue(
          groupId: null,
          request: request,
          runtime: (runtime: runtime, prompt: prompt),
        );
        return;
      }
      final draft =
          _ref.read(draftFollowUpDispatchQueueProvider(group.createdAt));
      _draftFollowUps[group.createdAt] = draft;
      final primary = draft.trackPrimarySend(null, request);
      _ref.read(focusNodeProvider).unfocus();
      _sendState(null).setPhase(ChatSendPhase.preparing);
      try {
        final db = _ref.read(databaseProvider);
        final persisted = group.copyWith(title: request.text);
        groupId = await db.insertGroup(persisted);
        if (runtime != null) {
          runtime = runtime.copyWith(groupId: groupId);
          await db.insertSessionRuntimeConfig(runtime);
        }
        if (identical(_ref.read(currentGroupProvider), group)) {
          _ref.read(currentSessionRuntimeConfigProvider.notifier).state =
              runtime;
          _ref.read(currentGroupProvider.notifier).state =
              persisted.copyWith(id: groupId);
        }
        opening = draft.promoteDraft(
          groupId: groupId,
          destination: _ref.read(followUpDispatchQueueProvider(groupId)),
          primary: primary,
        );
        unawaited(_loadGroups());
      } catch (_) {
        draft.reject([primary]);
        draft.endPending(null, cancelled: false);
        rethrow;
      } finally {
        _draftFollowUps.remove(group.createdAt);
        _sendState(null).setPhase(ChatSendPhase.idle);
      }
    }
    await _dispatchToGroup(
      request,
      groupId: groupId,
      opening: opening,
      runtime: runtime,
      prompt: prompt,
      scheduleAutoSummary: scheduleAutoSummary,
    );
  }

  Future<void> _dispatchToGroup(
    SendMessageRequest request, {
    required int groupId,
    required SessionRuntimeConfig? runtime,
    required String? prompt,
    required VoidCallback scheduleAutoSummary,
    PendingFollowUpRequest? opening,
    List<PendingFollowUpRequest> batch = const [],
  }) async {
    final pending = _ref.read(followUpDispatchQueueProvider(groupId));
    if (_interactionClaims.contains(groupId) ||
        _runs.mainTurnForGroup(groupId) != null) {
      // Draining already claimed a batch. Never enqueue its merged copy.
      if (opening != null) {
        pending.reject([opening]);
        return;
      }
      if (batch.isNotEmpty) {
        pending.reject(batch);
        return;
      }
      pending.enqueue(
        groupId: groupId,
        request: request,
        runtime: (runtime: runtime, prompt: prompt),
      );
      return;
    }
    final receipts = [...batch];
    final run = _runs.start(
        groupId: groupId,
        execute: (run) async {
          _sendState(groupId).setPhase(ChatSendPhase.preparing);
          await _executeSend(request, run: run, onTurnStarted: (turnId) async {
            await _settleAssistantInputs(receipts, turnId: turnId);
            pending.acknowledge(receipts);
          },
              onSavedCancellation:
                  batch.isEmpty ? () => pending.acknowledge(receipts) : null,
              runtime: runtime,
              prompt: prompt,
              scheduleAutoSummary: scheduleAutoSummary);
          return _runOutcome(run);
        })!;
    if (batch.isEmpty) {
      // The scheduler starts executors in a microtask after reservation.
      receipts.add(opening ?? pending.trackPrimarySend(groupId, request));
      // Never dismiss a new editor when a queued executor finally gets a slot.
      if (opening == null &&
          request.assistantRequestId == null &&
          _ref.read(currentGroupProvider)?.id == groupId) {
        _ref.read(focusNodeProvider).unfocus();
      }
    }
    _sendState(groupId).setPhase(ChatSendPhase.queued);
    final AgentRunOutcome outcome;
    try {
      outcome = await run.done;
    } catch (_) {
      pending.reject(receipts, cancelled: run.isCancellationRequested);
      await _abandonPendingInputs(pending, groupId,
          cancelled: run.isCancellationRequested, claimed: receipts);
      _sendState(groupId)
          .update(phase: ChatSendPhase.idle, isGenerating: false);
      rethrow;
    }
    if (outcome != AgentRunOutcome.suspended) {
      // Validation can fail before a turn exists. A queued attempt can also
      // be stopped before its executor gets a slot.
      final cancelled = outcome == AgentRunOutcome.cancelled;
      pending.reject(receipts, cancelled: cancelled);
      _sendState(groupId)
          .update(phase: ChatSendPhase.idle, isGenerating: false);
      if (cancelled || run.turnId == null) {
        await _abandonPendingInputs(pending, groupId,
            cancelled: cancelled, claimed: receipts);
        return;
      }
      await _startQueuedNextTurnIfNeeded(
        groupId: groupId,
        runtime: runtime,
        prompt: prompt,
        scheduleAutoSummary: scheduleAutoSummary,
      );
    }
  }

  /// Starts or queues an already persisted assistant request on its work group.
  Future<void> sendAssistantTask({
    required int groupId,
    required int requestId,
    required String prompt,
    List<ChatAttachment> attachments = const <ChatAttachment>[],
  }) async {
    final assistant = _ref.read(assistantTaskServiceProvider);
    if (assistant?.isRequestCancelled(requestId) == true) {
      return;
    }
    final db = _ref.read(databaseProvider);
    final group = await db.getGroupById(groupId);
    if (assistant?.isRequestCancelled(requestId) == true) {
      return;
    }
    if (assistant?.isWorkerGroup(groupId) != true || group?.isLocal != true) {
      throw StateError('Assistant task conversation is no longer available');
    }
    final runtime = await db.getSessionRuntimeConfigByGroup(groupId);
    if (assistant?.isRequestCancelled(requestId) == true) {
      return;
    }
    await _dispatchToGroup(
      SendMessageRequest(
        text: prompt,
        attachments: attachments,
        dispatchMode: SendMessageDispatchMode.queue,
        assistantRequestId: requestId,
      ),
      groupId: groupId,
      runtime: runtime,
      prompt: group!.systemPrompt,
      scheduleAutoSummary: () => _onTurnCompleted?.call(groupId),
    );
  }

  Future<void> _abandonPendingInputs(
    FollowUpDispatchQueue pending,
    int groupId, {
    required bool cancelled,
    Iterable<PendingFollowUpRequest> claimed = const [],
  }) async {
    final abandoned = [
      ...claimed,
      ...pending.entriesForGroup(groupId).where((entry) => entry.canWithdraw),
    ];
    pending.endPending(groupId, cancelled: cancelled);
    try {
      await _settleAssistantInputs(abandoned);
    } catch (_) {
      Logger.w('AssistantTask', 'task.receipt_update_failed');
    }
    try {
      _ref.read(assistantTaskServiceProvider)?.reportGroupChange(groupId);
    } on StateError {
      // Container already disposed during shutdown/cancellation cleanup.
    }
  }

  Future<void> _settleAssistantInputs(
    Iterable<PendingFollowUpRequest> entries, {
    int? turnId,
  }) async {
    final ids = entries
        .map((entry) => entry.request.assistantRequestId)
        .whereType<int>()
        .toSet();
    if (ids.isEmpty) return;
    final assistant = _ref.read(assistantTaskServiceProvider);
    if (assistant == null) {
      throw StateError('Assistant task runtime is unavailable');
    }
    for (final id in ids) {
      if (turnId == null) {
        await assistant.markInterrupted(id);
      } else {
        await assistant.markDispatched(id, turnId);
      }
    }
  }

  Future<AgentRunOutcome> _runOutcome(AgentRun run) async {
    final turnId = run.turnId;
    if (turnId == null) return AgentRunOutcome.completed;
    final stored = await _ref.read(chatTurnRepositoryProvider).getTurn(turnId);
    if (stored?.status == ChatTurnStatus.completed &&
        stored?.id == turnId &&
        stored?.groupId == run.groupId &&
        identical(_runs.mainTurnForGroup(run.groupId), run) &&
        !run.isCancellationRequested) {
      _sendState(run.groupId).recordCompletedTurn(turnId);
    }
    if (stored != null && !run.isCancellationRequested) {
      unawaited(_ref
          .read(taskNotificationsProvider.notifier)
          .report(run.groupId, stored.status));
    }
    if (stored != null && stored.groupId == run.groupId) {
      _publishInAppOutcome(stored, cancelled: run.isCancellationRequested);
    }
    _ref.read(assistantTaskServiceProvider)?.reportGroupChange(run.groupId);
    return switch (stored?.status) {
      ChatTurnStatus.awaitingToolConfirmation ||
      ChatTurnStatus.awaitingUserInteraction =>
        AgentRunOutcome.suspended,
      ChatTurnStatus.cancelled => AgentRunOutcome.cancelled,
      _ => AgentRunOutcome.completed,
    };
  }

  void _publishInAppOutcome(ChatTurn turn, {required bool cancelled}) {
    final turnId = turn.id;
    if (turnId == null) return;
    final notices = _ref.read(inAppTaskNoticesProvider.notifier);
    final notice = cancelled ? null : _noticeForOutcome(turn, turnId);
    notices.retainCurrentInteraction(
      turn.groupId,
      notice?.kind.requiresInput == true ? notice!.key : null,
      throughTurnId: turnId,
    );
    if (notice != null) notices.record(notice);
  }

  InAppTaskNotice? _noticeForOutcome(ChatTurn turn, int turnId) {
    final kind = switch (turn.status) {
      ChatTurnStatus.completed => InAppTaskNoticeKind.chatCompleted,
      ChatTurnStatus.failed => InAppTaskNoticeKind.chatFailed,
      ChatTurnStatus.awaitingToolConfirmation =>
        InAppTaskNoticeKind.awaitingConfirmation,
      ChatTurnStatus.awaitingUserInteraction =>
        InAppTaskNoticeKind.awaitingAnswer,
      _ => null,
    };
    if (kind == null) return null;
    final messages = _ref.read(messagesForGroupProvider(turn.groupId));
    final target = messages.reversed.where((message) {
      final payload = message.payloadJson;
      if (message.id == null ||
          !message.isAssistant ||
          payload?['agentTurnId'] != turnId) {
        return false;
      }
      if (kind == InAppTaskNoticeKind.chatFailed) {
        return message.status == MessageStatus.failed;
      }
      if (message.status != MessageStatus.completed) return false;
      return switch (kind) {
        InAppTaskNoticeKind.chatCompleted =>
          payload?['isFinalAnswer'] == true ||
              (message.contentType == MessageContentType.toolResult &&
                  TurnDelivery.hasDisplayableResult(
                      ToolResult.fromJson(payload!))),
        InAppTaskNoticeKind.awaitingConfirmation =>
          message.contentType == MessageContentType.actionConfirmation,
        InAppTaskNoticeKind.awaitingAnswer =>
          message.contentType == MessageContentType.askUserQuestionPrompt,
        _ => false,
      };
    }).firstOrNull;
    if (kind.requiresInput && target == null) return null;
    return InAppTaskNotice(
      groupId: turn.groupId,
      turnId: turnId,
      kind: kind,
      createdAt: target?.timestamp ?? turn.completedAt ?? turn.updatedAt,
      messageId: target?.id,
    );
  }

  Future<void> _executeSend(
    SendMessageRequest request, {
    required AgentRun run,
    required Future<void> Function(int turnId) onTurnStarted,
    required VoidCallback? onSavedCancellation,
    required SessionRuntimeConfig? runtime,
    required String? prompt,
    required VoidCallback scheduleAutoSummary,
  }) async {
    final currentGroupId = run.groupId;
    Logger.i(
      _tag,
      'sendMessageRequest entered',
    );
    final assistant = _ref.read(assistantTaskServiceProvider);
    final outboundRequests = _flattenSendRequests(request).where((candidate) {
      final requestId = candidate.assistantRequestId;
      return requestId == null || assistant?.isRequestCancelled(requestId) != true;
    }).toList(growable: false);
    if (outboundRequests.isEmpty) {
      _sendState(currentGroupId).update(
        isGenerating: false,
        phase: ChatSendPhase.idle,
      );
      return;
    }
    final text = outboundRequests.first.text;
    final attachments =
        outboundRequests.expand((candidate) => candidate.attachments).toList();
    final allowUnsupportedImageInputAttempt = outboundRequests.any(
      (candidate) => candidate.allowUnsupportedImageInputAttempt,
    );
    Logger.runtime(
      _tag,
      'sendMessageRequest payload received',
      data: {
        'textLength': text.length,
        'attachmentCount': attachments.length,
        'allowUnsupportedImageInputAttempt': allowUnsupportedImageInputAttempt,
        'attachmentKinds':
            attachments.map((attachment) => attachment.kind.name).join(','),
        'attachmentStatuses':
            attachments.map((attachment) => attachment.status.name).join(','),
      },
    );
    if (outboundRequests.every(
      (candidate) =>
          candidate.text.trim().isEmpty && candidate.attachments.isEmpty,
    )) {
      return;
    }

    for (final outboundRequest in outboundRequests) {
      final imageSupportFailure = await _validateAttachmentSupport(
        attachments: outboundRequest.attachments,
        runtime: runtime,
        llm: _ref.read(chatServiceProvider).llm,
        allowUnsupportedImageInputAttempt:
            outboundRequest.allowUnsupportedImageInputAttempt,
      );
      if (imageSupportFailure != null) {
        Logger.w(
          _tag,
          'image support validation rejected request: $imageSupportFailure',
        );
        await _appendVisibleSendFailureMessage(
          run: run,
          error: Exception(imageSupportFailure),
        );
        _sendState(currentGroupId).update(
          isGenerating: false,
          phase: ChatSendPhase.idle,
        );
        return;
      }
    }
    final delegated =
        outboundRequests.any((entry) => entry.assistantRequestId != null);
    if (!delegated) {
      Logger.d(
        _tag,
        '准备发送新消息: ${text.substring(0, text.length.clamp(0, 50))}...',
      );
    }

    final traceRecorder = _ref.read(traceRecorderProvider);
    final turnId = traceRecorder.newTurnId();
    traceRecorder.record(
      turnId: turnId,
      stage: ChatTraceStage.sendStart,
      status: ChatTraceStatus.started,
      summary: '开始发送消息',
      data: {
        'groupId': currentGroupId,
        if (!delegated)
          'userMessagePreview': text.substring(0, text.length.clamp(0, 80)),
        'attachmentCount': attachments.length,
      },
    );

    final explicitSkillParser = ExplicitSkillInvocationParser(
      skillRuntimeService: _ref.read(skillRuntimeServiceProvider),
    );
    final preparedInputs = <_PreparedOutboundUserMessage>[];
    final activeSkills = <String, InvokedSkillContext>{};
    for (final outboundRequest in outboundRequests) {
      final explicitSkill = await explicitSkillParser.parse(
        outboundRequest.text,
        activeSkills: activeSkills.values,
      );
      if (explicitSkill.invokedSkill case final skill?) {
        activeSkills.putIfAbsent(skill.skillId, () => skill);
      }
      final sanitizedText = explicitSkill.cleanedUserText.trim().isEmpty
          ? outboundRequest.text
          : explicitSkill.cleanedUserText;
      final userMessage = ChatMessage(
        text: sanitizedText,
        role: MessageRole.user,
        status: MessageStatus.completed,
        attachments: outboundRequest.attachments,
        referenceJson: outboundRequest.attachments.isEmpty
            ? null
            : {
                'attachments': outboundRequest.attachments
                    .map((attachment) => attachment.toJson())
                    .toList(),
              },
      );
      preparedInputs.add(
        _PreparedOutboundUserMessage(
          request: outboundRequest,
          text: sanitizedText,
          userMessage: userMessage,
          invokedSkill: explicitSkill.invokedSkill,
        ),
      );
      if (_ref.read(currentGroupProvider)?.id == currentGroupId) {
        _ref.read(pendingPinnedUserMessageStableKeyProvider.notifier).state =
            'user-${userMessage.timestamp.microsecondsSinceEpoch}';
      }
      _messages(currentGroupId).addMessage(userMessage);
      Logger.runtime(
        _tag,
        'user message added to in-memory timeline',
        data: {
          'textLength': sanitizedText.length,
          'attachmentCount': outboundRequest.attachments.length,
        },
      );
    }
    await Future.delayed(const Duration(milliseconds: 1));

    try {
      final dbHelper = _ref.read(databaseProvider);
      final runtimeMarkerService =
          _ref.read(sessionRuntimeMarkerServiceProvider);
      final runtimeMarkerPreparation =
          await runtimeMarkerService.prepareForUserMessage(
        groupId: currentGroupId,
      );
      for (final preparedInput in preparedInputs) {
        // An image-only message also needs a row to own its attachments.
        Logger.d(_tag, '保存用户消息到数据库...');
        final userMessageId = await dbHelper.insertMessage(
          preparedInput.userMessage,
          currentGroupId,
        );
        preparedInput.userMessage.id = userMessageId;
        Logger.runtime(
          _tag,
          'user message persisted',
          data: {
            'messageId': userMessageId,
            'groupId': currentGroupId,
            'attachmentCount': preparedInput.userMessage.attachments.length,
          },
        );
        if (preparedInput.userMessage.attachments.isNotEmpty) {
          await dbHelper.insertMessageAttachments(
            userMessageId,
            preparedInput.userMessage.attachments,
          );
          Logger.runtime(
            _tag,
            'user attachments persisted',
            data: {
              'messageId': userMessageId,
              'attachmentCount': preparedInput.userMessage.attachments.length,
              'attachmentPaths': preparedInput.userMessage.attachments
                  .map((attachment) => attachment.localPath ?? '')
                  .join(','),
            },
          );
        }
      }

      if (run.isCancellationRequested) {
        await _projectCancelledTurnOutcome(
          groupId: currentGroupId,
          assistantMessageId: null,
        );
        // An explicit stop is terminal once the original input and its stop
        // marker are visible. Unsent additions still need their own receipts.
        onSavedCancellation?.call();
        _sendState(currentGroupId).update(
          isGenerating: false,
          phase: ChatSendPhase.idle,
        );
        return;
      }

      final turnHarness =
          _ref.read(turnHarnessFactoryProvider)?.call(currentGroupId);
      if (turnHarness == null) {
        throw StateError('turnHarnessFactoryProvider is required');
      }
      await _sendMessageWithAgentLoop(
        onTurnStarted: onTurnStarted,
        text: preparedInputs.first.text,
        currentGroupId: currentGroupId,
        preparedInputs: preparedInputs,
        turnId: turnId,
        harness: turnHarness,
        runtimeMarkerPreparation: runtimeMarkerPreparation,
        runtimeMarkerService: runtimeMarkerService,
        scheduleAutoSummary: scheduleAutoSummary,
        run: run,
        runtime: runtime,
        prompt: prompt,
      );
      if (!run.isCancellationRequested &&
          attachments.any((item) => item.kind == ChatAttachmentKind.image) &&
          (await _ref.read(chatTurnRepositoryProvider).getTurn(run.turnId!))
                  ?.status ==
              ChatTurnStatus.completed) {
        await _recordRuntimeImageInputSupportSuccessIfNeeded(
            attachments, runtime);
      }
    } catch (rawError, stackTrace) {
      Logger.e(_tag, '发送消息过程中出错', rawError);
      Logger.e(_tag, '堆栈跟踪', stackTrace);
      traceRecorder.record(
        turnId: turnId,
        stage: ChatTraceStage.sendFailed,
        status: ChatTraceStatus.failure,
        summary: '发送消息过程中出错',
        data: {
          'error': rawError.toString(),
        },
      );
      await _appendVisibleSendFailureMessage(
        run: run,
        error: rawError,
      );
      _sendState(currentGroupId).update(
        isGenerating: false,
        phase: ChatSendPhase.idle,
      );
    }
  }

  Future<void> _sendMessageWithAgentLoop({
    required Future<void> Function(int turnId) onTurnStarted,
    required String text,
    required int currentGroupId,
    required List<_PreparedOutboundUserMessage> preparedInputs,
    required String turnId,
    required TurnHarness harness,
    required SessionRuntimeMarkerPreparation runtimeMarkerPreparation,
    required SessionRuntimeMarkerService runtimeMarkerService,
    required VoidCallback scheduleAutoSummary,
    required AgentRun run,
    required SessionRuntimeConfig? runtime,
    required String? prompt,
  }) async {
    final traceRecorder = _ref.read(traceRecorderProvider);
    final turnRepository = _ref.read(chatTurnRepositoryProvider);
    final createdTurn = ChatTurn(
      groupId: currentGroupId,
      status: ChatTurnStatus.running,
      userInput: text,
      providerStyle: runtime?.providerStyle,
      modelName: runtime?.modelId,
      providerStateJson: _buildTurnRuntimeContext(
        runtimeMarkerService: runtimeMarkerService,
        runtimeMarkerPreparation: runtimeMarkerPreparation,
        preparedInputs: preparedInputs,
        traceTurnId: turnId,
      ),
    );
    final turnRecordId = await turnRepository.createTurn(createdTurn);
    run.bindTurn(turnRecordId);
    await onTurnStarted(turnRecordId);
    var persistedTurn = createdTurn.copyWith(id: turnRecordId);
    _ref
        .read(streamingTraceRecorderForGroupProvider(currentGroupId).notifier)
        .recordStage(
      traceId: streamingTraceIdForTurn(turnRecordId),
      turnId: turnRecordId.toString(),
      stage: StreamingTraceStage.turnStarted,
      timestamp: preparedInputs.first.userMessage.timestamp,
      details: {
        if (preparedInputs
            .every((entry) => entry.request.assistantRequestId == null))
          'userMessagePreview': text.substring(0, text.length.clamp(0, 80)),
      },
    );
    await runtimeMarkerService.persistInjectedDate(
      groupId: currentGroupId,
      currentDate: runtimeMarkerPreparation.currentDate,
    );
    final config =
        await _buildChatConfig(runtime: runtime, prompt: prompt, run: run);
    final primary =
        TurnModelBinding.capture(config.runtimeConfigOverride, primary: true);
    if (primary != null) {
      final side = TurnModelBinding.capture(config.sideRuntimeConfigOverride);
      final state = persistedTurn.providerStateJson!;
      const contextKey = SessionRuntimeMarkerService.runtimeContextKey;
      final boundState = {
        ...state,
        contextKey: {
          ...state[contextKey] as Map<String, dynamic>,
          TurnModelBinding.key: {
            'primary': primary.toJson(),
            'side': side?.toJson(),
          },
        },
      };
      final style = primary.style.toChatTurnProviderStyle();
      await turnRepository.updateRuntimeState(
        turnRecordId,
        providerStyle: style,
        modelName: primary.modelId,
        providerStateJson: boundState,
      );
      persistedTurn = persistedTurn.copyWith(
        providerStyle: style,
        modelName: primary.modelId,
        providerStateJson: boundState,
      );
    }
    final processor = AgentEventProcessor(
      ref: _ref,
      groupId: currentGroupId,
      traceTurnId: turnId,
      agentTurnId: turnRecordId,
      run: run,
      hooks: AgentEventHooks(
        onAssistantToolConfirmation: (event) {
          traceRecorder.record(
            turnId: turnId,
            stage: ChatTraceStage.sendDone,
            status: ChatTraceStatus.success,
            summary: '发送进入确认态',
            data: {
              'phase': ChatSendPhase.awaitingConfirmation.name,
              'toolName': event.payloadJson?['toolName'],
            },
          );
        },
        onFinalAnswer: (event) {
          traceRecorder.record(
            turnId: turnId,
            stage: ChatTraceStage.sendDone,
            status: event.isFailedAnswer
                ? ChatTraceStatus.failure
                : ChatTraceStatus.success,
            summary: event.isFailedAnswer ? '模型请求失败' : '发送完成',
            data: {
              'turnRecordId': turnRecordId,
            },
          );
          if (!event.isFailedAnswer &&
              _onTurnCompleted == null &&
              _ref.read(currentGroupProvider)?.id == currentGroupId) {
            scheduleAutoSummary();
          }
        },
      ),
    );
    await _runAgentEventStream(
      run: run,
      stream: harness.runTurn(
        turn: persistedTurn,
        config: config,
      ),
      processor: processor,
      onError: (error, stackTrace, completion) {
        traceRecorder.record(
          turnId: turnId,
          stage: ChatTraceStage.sendFailed,
          status: ChatTraceStatus.failure,
          summary: 'agent loop 发送失败',
          data: {
            'error': error.toString(),
          },
        );
        if (!completion.isCompleted) {
          completion.completeError(error, stackTrace);
        }
      },
      onSuccess: () async {
        await _finalizeTurnOutcome(
          config: config,
          groupId: currentGroupId,
          turnId: run.turnId!,
          processor: processor,
        );
      },
    );
  }

  Map<String, dynamic> _buildTurnRuntimeContext({
    required SessionRuntimeMarkerService runtimeMarkerService,
    required SessionRuntimeMarkerPreparation runtimeMarkerPreparation,
    required List<_PreparedOutboundUserMessage> preparedInputs,
    required String traceTurnId,
  }) {
    final context = runtimeMarkerService.buildTurnRuntimeContext(
      runtimeMarkerPreparation,
    );
    final runtimeContext = Map<String, dynamic>.from(
      context[SessionRuntimeMarkerService.runtimeContextKey] as Map,
    );
    runtimeContext[traceTurnIdRuntimeContextKey] = traceTurnId;
    runtimeContext['seeded_user_messages'] = preparedInputs
        .map(
          (input) => {
            'text': input.text,
            'kind': ChatEventUserMessageKind.start.name,
            'messageId': input.userMessage.id,
            if (input.invokedSkill case final skill?)
              InvokedSkillContext.explicitEventKey: skill.toJson(),
            if (input.userMessage.attachments.isNotEmpty)
              'attachments': input.userMessage.attachments
                  .map((attachment) => attachment.toJson())
                  .toList(),
          },
        )
        .toList(growable: false);
    final attachments = preparedInputs
        .expand((input) => input.userMessage.attachments)
        .toList(growable: false);
    if (attachments.isNotEmpty) {
      runtimeContext['user_attachments'] =
          attachments.map((attachment) => attachment.toJson()).toList();
      Logger.temp(
        _tag,
        'attachments.runtime_context_staged',
        reason: 'diagnose_image_attachment_context_chain',
        data: {
          'attachmentCount': attachments.length,
          'localIds':
              attachments.map((attachment) => attachment.localId).toList(),
          'statuses':
              attachments.map((attachment) => attachment.status.name).toList(),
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
    }
    return {
      ...context,
      SessionRuntimeMarkerService.runtimeContextKey: runtimeContext,
    };
  }

  Future<void> _appendVisibleSendFailureMessage({
    required AgentRun run,
    required Object error,
  }) async {
    final groupId = run.groupId;
    final turnId = run.turnId;
    if (turnId != null) {
      // A transport error can end the stream without yielding a terminal
      // event. Settle only its own running turn, before exposing recovery.
      final repository = _ref.read(chatTurnRepositoryProvider);
      final turn = await repository.getTurn(turnId);
      if (turn == null || turn.groupId != groupId) return;
      if (turn.status == ChatTurnStatus.running) {
        if (run.isCancellationRequested) {
          await repository.markCancelled(turnId,
              stopReason: 'cancelled_by_user');
          await _projectCancelledTurnOutcome(
              groupId: groupId, assistantMessageId: null);
          return;
        }
        await repository.markFailed(turnId,
            errorMessage: 'agent_stream_failed');
      } else if (turn.status != ChatTurnStatus.failed) {
        return;
      }
    }
    await _insertAssistantStatusMessage(
      groupId: groupId,
      turnId: turnId,
      text: _formatSendFailureText(error),
      status: MessageStatus.failed,
    );
    if (turnId != null && !run.isCancellationRequested) {
      final settled =
          await _ref.read(chatTurnRepositoryProvider).getTurn(turnId);
      if (settled != null &&
          settled.groupId == groupId &&
          settled.status == ChatTurnStatus.failed) {
        _publishInAppOutcome(settled, cancelled: run.isCancellationRequested);
      }
    }
  }

  Future<void> _runAgentEventStream({
    required AgentRun run,
    required Stream<ChatEvent> stream,
    required AgentEventProcessor processor,
    required void Function(
      Object error,
      StackTrace stackTrace,
      Completer<void> completion,
    ) onError,
    required Future<void> Function() onSuccess,
  }) async {
    final completion = Completer<void>();
    final subscription = stream.asyncMap((event) async {
      if (!run.isCancellationRequested ||
          event.eventType == ChatEventType.userMessage ||
          event.eventType == ChatEventType.toolResult ||
          event.eventType == ChatEventType.toolError) {
        await processor.handle(event);
      }
    }).listen(
      (_) {},
      onError: (Object error, StackTrace stackTrace) {
        onError(error, stackTrace, completion);
      },
      onDone: () {
        if (!completion.isCompleted) {
          completion.complete();
        }
      },
      cancelOnError: true,
    );

    try {
      await completion.future;
      final turnId = run.turnId;
      if (run.isCancellationRequested &&
          turnId != null &&
          !processor.receivedFinalAnswer) {
        final repository = _ref.read(chatTurnRepositoryProvider);
        final stored = await repository.getTurn(turnId);
        if (stored?.status != ChatTurnStatus.failed) {
          await repository.markCancelled(turnId,
              stopReason: 'cancelled_by_user');
          await _projectCancelledTurnOutcome(
              groupId: run.groupId,
              assistantMessageId: processor.assistantMessageId);
        }
      }
      await onSuccess();
    } finally {
      await subscription.cancel();
      await processor.dispose();
    }
  }

  Future<ChatConfig> _buildChatConfig({
    required SessionRuntimeConfig? runtime,
    required String? prompt,
    required AgentRun run,
    ChatTurn? resumeTurn,
  }) async {
    LLMConfig? runtimeConfigOverride;
    LLMConfig? sideRuntimeConfigOverride;
    var runtimeConfig = runtime;
    final runtimeContext = resumeTurn
        ?.providerStateJson?[SessionRuntimeMarkerService.runtimeContextKey];
    final binding =
        runtimeContext is Map ? runtimeContext[TurnModelBinding.key] : null;
    final primary =
        binding is Map ? TurnModelBinding.fromJson(binding['primary']) : null;
    final side =
        binding is Map ? TurnModelBinding.fromJson(binding['side']) : null;
    const unavailable = PendingTurnModelUnavailable(
      '这轮使用的原模型已不可用。恢复原提供方和模型后重试，或结束本轮后重新发送。',
    );
    if (primary != null) {
      runtimeConfig = SessionRuntimeConfig(
        groupId: run.groupId,
        providerId: primary.providerId,
        modelId: primary.modelId,
        providerStyle: primary.style.toChatTurnProviderStyle(),
        reasoningEffort: primary.reasoningEffort,
        sideProviderId: side?.providerId,
        sideModelId: side?.modelId,
        sideProviderStyle: side?.style.toChatTurnProviderStyle(),
      );
    } else if (resumeTurn != null &&
        (binding != null ||
            resumeTurn.modelName != runtime?.modelId ||
            resumeTurn.providerStyle != runtime?.providerStyle ||
            runtime?.updatedAt.isAfter(resumeTurn.createdAt) == true)) {
      throw unavailable;
    }
    if (runtimeConfig != null) {
      final resolver = _ref.read(sessionLlmConfigResolverProvider);
      try {
        runtimeConfigOverride = await resolver.resolve(runtimeConfig);
      } catch (_) {
        if (resumeTurn != null) throw unavailable;
        rethrow;
      }
      if (resumeTurn != null) {
        final endpoint = Uri.tryParse(runtimeConfigOverride.apiUrl.trim());
        if (runtimeConfigOverride.apiKey.trim().isEmpty ||
            endpoint == null ||
            !endpoint.hasScheme ||
            !endpoint.hasAuthority) {
          throw unavailable;
        }
      }
      if (primary != null && !primary.matches(runtimeConfigOverride)) {
        throw unavailable;
      }
      if (primary == null &&
          resumeTurn?.providerStyle != null &&
          runtimeConfigOverride.apiStyle?.toChatTurnProviderStyle() !=
              resumeTurn!.providerStyle) {
        throw unavailable;
      }
      if (binding == null || side != null) {
        final resolvedSide =
            await resolver.resolveSideIfAvailable(runtimeConfig);
        if (resolvedSide != null &&
            (side == null || side.matches(resolvedSide))) {
          sideRuntimeConfigOverride = resolvedSide;
        }
      }
    }
    final userPrompt = <String>[if (prompt?.trim().isNotEmpty == true) prompt!];
    final assistant = _ref.read(assistantTaskServiceProvider);
    if (assistant?.homeGroupId == run.groupId) {
      var personality = '';
      try {
        final profile = await _ref
            .read(assistantProfileStoreProvider)
            ?.readForPlanning(run);
        personality = profile?.text ?? '';
      } catch (_) {
        Logger.w('AssistantProfile', 'profile.read_failed');
      }
      userPrompt.add(buildAssistantProfilePrompt(
        PromptLocale.english,
        personality,
        displayName: _ref.read(assistantDisplayNameProvider),
      ));
    }
    final isWorkerGroup = assistant?.isWorkerGroup(run.groupId) == true;
    return ChatConfig(
      systemPrompt: '',
      userSystemPrompt: userPrompt.join('\n\n'),
      runtimeConfigOverride: runtimeConfigOverride,
      sideRuntimeConfigOverride: sideRuntimeConfigOverride,
      sideModelUnavailable:
          runtimeConfig != null && sideRuntimeConfigOverride == null,
      memory: isWorkerGroup
          ? createMemorySession(
              _ref,
              sideRuntimeConfigOverride,
              groupId: run.groupId,
              readOnly: true,
              inheritedPauseGroupId: assistant?.homeGroupId,
            )
          : createMemorySession(
              _ref,
              sideRuntimeConfigOverride,
              groupId: run.groupId,
            ),
      run: run,
      onPlannerInterrupted: () async {
        await _ref
            .read(turnProjectionDispatcherProvider(run.groupId))
            .discardPlannerPreview(run.runId);
        _ref.read(chatRecoveryRepositoryProvider).write(
              run.groupId,
              'preview',
              null,
            );
        _sendState(run.groupId).setStatusText(null);
      },
      onPlannerRetryScheduled: (progress) {
        if (run.isCancellationRequested) return;
        final reason =
            LlmFailureClassifier.classify(progress.error).retryStatusLabel;
        _sendState(run.groupId).setStatusText(
          '$reason，正在重试 ${progress.attempt}/${progress.maxAttempts}',
        );
      },
    );
  }

  Future<void> _finalizeTurnOutcome({
    required ChatConfig config,
    required int groupId,
    required int turnId,
    required AgentEventProcessor processor,
  }) async {
    if (processor.hasPendingConfirmation) {
      _sendState(groupId).update(
        isGenerating: false,
        phase: ChatSendPhase.awaitingConfirmation,
      );
      return;
    }

    final turnRepository = _ref.read(chatTurnRepositoryProvider);
    final turn = await turnRepository.getTurn(turnId);
    if (turn == null) {
      _sendState(groupId).update(
        isGenerating: false,
        phase: ChatSendPhase.idle,
      );
      return;
    }

    if (processor.receivedFinalAnswer &&
        turn.status == ChatTurnStatus.completed) {
      _onTurnCompleted?.call(groupId);
      unawaited(config.memory?.complete());
    }
    if (turn.status == ChatTurnStatus.failed &&
        !processor.receivedFinalAnswer) {
      await _persistInterruptedPartialContextIfNeeded(
        turn: turn,
        assistantMessageId: processor.assistantMessageId,
      );
      await _insertAssistantStatusMessage(
        groupId: groupId,
        turnId: turnId,
        text: _formatTurnFailureText(turn),
        status: MessageStatus.failed,
      );
    }
    if (turn.status == ChatTurnStatus.cancelled &&
        !processor.receivedFinalAnswer) {
      await _persistInterruptedPartialContextIfNeeded(
        turn: turn,
        assistantMessageId: processor.assistantMessageId,
      );
    }
  }

  /// Releases normal chat inputs submitted while a scheduled task owned it.
  Future<void> resumeQueuedAfterScheduledTask(int groupId) async {
    final group = await _ref.read(databaseProvider).getGroupById(groupId);
    if (group?.isLocal != true) return;
    await _startQueuedNextTurnIfNeeded(
      groupId: groupId,
      runtime: null,
      prompt: null,
      scheduleAutoSummary: () => _onTurnCompleted?.call(groupId),
    );
  }

  Future<void> _startQueuedNextTurnIfNeeded({
    required int groupId,
    required SessionRuntimeConfig? runtime,
    required String? prompt,
    required VoidCallback scheduleAutoSummary,
  }) async {
    if (_runs.mainTurnForGroup(groupId) != null ||
        _interactionClaims.contains(groupId)) {
      return;
    }
    final pending =
        _ref.read(followUpDispatchQueueProvider(groupId)).takeNextTurn(groupId);
    if (pending.isEmpty) {
      return;
    }
    final requests = pending
        .expand((entry) => _flattenSendRequests(entry.request))
        .toList(growable: false);
    if (requests.isEmpty) {
      return;
    }
    final queuedRuntime =
        pending.first.runtime ?? (runtime: runtime, prompt: prompt);
    await _dispatchToGroup(
      SendMessageRequest(
        text: requests.first.text,
        attachments: requests.first.attachments,
        allowUnsupportedImageInputAttempt:
            requests.first.allowUnsupportedImageInputAttempt,
        dispatchMode: SendMessageDispatchMode.queue,
        assistantRequestId: requests.first.assistantRequestId,
        additionalStartMessages: requests.skip(1).toList(growable: false),
      ),
      groupId: groupId,
      batch: pending,
      runtime: queuedRuntime.runtime,
      prompt: queuedRuntime.prompt,
      scheduleAutoSummary: scheduleAutoSummary,
    );
  }

  Future<void> _projectCancelledTurnOutcome({
    required int groupId,
    required int? assistantMessageId,
  }) async {
    final activeToolMessage =
        _resolveLatestActiveToolMessageInCurrentTurn(groupId);
    if (activeToolMessage != null) {
      await _markToolMessageCancelled(groupId, activeToolMessage);
    }

    if (_hasVisibleInterruptedAssistantText(groupId, assistantMessageId) ||
        activeToolMessage != null) {
      return;
    }

    final runtimePreviewText =
        _resolveLatestRuntimePreviewResponseText(groupId);
    if (runtimePreviewText != null) {
      await _insertAssistantStatusMessage(
        groupId: groupId,
        text: runtimePreviewText,
        status: MessageStatus.interrupted,
      );
      return;
    }

    await _upsertAssistantCancelledMessage(
      groupId: groupId,
      assistantMessageId: assistantMessageId,
      text: _cancelledTurnSummaryText(),
    );
  }

  Future<void> _persistInterruptedPartialContextIfNeeded({
    required ChatTurn turn,
    required int? assistantMessageId,
  }) async {
    final partialText =
        _resolveInterruptedAssistantText(turn.groupId, assistantMessageId);
    if (partialText == null || partialText.trim().isEmpty) {
      return;
    }
    final turnId = turn.id;
    if (turnId == null) {
      return;
    }
    final eventRepository = _ref.read(chatEventRepositoryProvider);
    final existingEvents = await eventRepository.listEventsByTurn(turnId);
    if (existingEvents.any(
      (event) =>
          event.eventType == ChatEventType.assistantTurnSnapshot &&
          event.payloadJson?['rawAssistantMessage'] is Map &&
          (event.payloadJson?['rawAssistantMessage']
                  as Map)['interruptedPartialRecovery'] ==
              true,
    )) {
      return;
    }
    await eventRepository.appendAssistantTurnSnapshot(
      turnId: turnId,
      groupId: turn.groupId,
      apiStyle: turn.providerStyle ?? ChatTurnProviderStyle.openaiResponses,
      rawAssistantMessageJson: _buildInterruptedAssistantSnapshot(
        text: partialText,
        providerStyle:
            turn.providerStyle ?? ChatTurnProviderStyle.openaiResponses,
      ),
    );
    await eventRepository.appendUserMessage(
      turnId: turnId,
      groupId: turn.groupId,
      content: _buildInterruptedReminderText(turn.status),
      kind: ChatEventUserMessageKind.systemReminder,
      extraPayloadJson: const {
        'interruptedPreviousResponse': true,
      },
    );
  }

  String? _resolveInterruptedAssistantText(
      int groupId, int? assistantMessageId) {
    final visibleAssistantMessage = assistantMessageId == null
        ? null
        : _findMessageById(groupId, assistantMessageId);
    final visibleText = visibleAssistantMessage?.text.trim();
    if (visibleText != null && visibleText.isNotEmpty) {
      return visibleAssistantMessage!.text;
    }
    return _resolveLatestRuntimePreviewResponseText(groupId);
  }

  String _buildInterruptedReminderText(ChatTurnStatus status) {
    if (status == ChatTurnStatus.cancelled) {
      return 'User interrupted the previous response before it completed.';
    }
    return 'The previous response was interrupted before it completed.';
  }

  Map<String, dynamic> _buildInterruptedAssistantSnapshot({
    required String text,
    required ChatTurnProviderStyle providerStyle,
  }) {
    return switch (providerStyle) {
      ChatTurnProviderStyle.openaiChatCompletions => {
          'role': 'assistant',
          'content': text,
          'interruptedPartialRecovery': true,
        },
      ChatTurnProviderStyle.openaiResponses => {
          'interruptedPartialRecovery': true,
          'output': [
            {
              'type': 'message',
              'role': 'assistant',
              'content': [
                {
                  'type': 'output_text',
                  'text': text,
                  'annotations': const [],
                },
              ],
            },
          ],
        },
      ChatTurnProviderStyle.anthropicMessages => {
          'role': 'assistant',
          'content': [
            {
              'type': 'text',
              'text': text,
            },
          ],
          'interruptedPartialRecovery': true,
        },
      ChatTurnProviderStyle.geminiGenerateContent => {
          'role': 'model',
          'parts': [
            {
              'text': text,
            },
          ],
          'interruptedPartialRecovery': true,
        },
    };
  }

  Future<void> _upsertAssistantCancelledMessage({
    required int groupId,
    required int? assistantMessageId,
    required String text,
  }) async {
    final currentMessage = assistantMessageId == null
        ? null
        : _findMessageById(groupId, assistantMessageId);
    if (currentMessage != null &&
        currentMessage.contentType == MessageContentType.plainText &&
        currentMessage.text.trim().isEmpty) {
      await _updateAssistantStatusMessage(
        groupId: groupId,
        assistantMessageId: assistantMessageId!,
        text: text,
        status: MessageStatus.interrupted,
      );
      return;
    }

    await _insertAssistantStatusMessage(
      groupId: groupId,
      text: text,
      status: MessageStatus.interrupted,
    );
  }

  bool _hasVisibleInterruptedAssistantText(
    int groupId,
    int? assistantMessageId,
  ) {
    if (assistantMessageId == null) {
      return false;
    }

    final message = _findMessageById(groupId, assistantMessageId);
    return message != null &&
        message.status == MessageStatus.interrupted &&
        message.text.trim().isNotEmpty;
  }

  String? _resolveLatestRuntimePreviewResponseText(int groupId) {
    // Read straight from the preview state rather than from the timeline
    // projection: once per-entity preview takeover dedup hides preview blocks
    // whose truth counterpart has landed, the projection alone can no longer
    // surface the streamed text we need for interruption recovery.
    final previewState =
        _ref.read(runtimeStreamingPreviewForGroupProvider(groupId));
    for (final message in previewState.messages.reversed) {
      for (final block in message.blocks.reversed) {
        if (block.blockType != StreamingContentBlockType.text) {
          continue;
        }
        final text = block.text.trim();
        if (text.isEmpty) {
          continue;
        }
        return block.text;
      }
    }
    return null;
  }

  Future<void> _insertAssistantStatusMessage({
    required int groupId,
    int? turnId,
    required String text,
    required MessageStatus status,
  }) async {
    final message = ChatMessage(
      text: text,
      role: MessageRole.assistant,
      status: status,
      payloadJson: turnId == null ? null : {'agentTurnId': turnId},
    );
    final messageId = await _ref.read(databaseProvider).insertMessage(
          message,
          groupId,
        );
    message.id = messageId;
    _messages(groupId).addMessage(message);
  }

  Future<void> _updateAssistantStatusMessage({
    required int groupId,
    required int assistantMessageId,
    required String text,
    required MessageStatus status,
  }) async {
    _messages(groupId).updateMessage(
      assistantMessageId,
      text,
    );
    _messages(groupId).updateMessageStatus(
      assistantMessageId,
      status,
    );
    await _ref.read(databaseProvider).updateMessage(assistantMessageId, text);
    await _ref
        .read(databaseProvider)
        .updateMessageStatus(assistantMessageId, status);
  }

  ChatMessage? _findMessageById(int groupId, int messageId) {
    return _ref
        .read(messagesForGroupProvider(groupId))
        .where((candidate) => candidate.id == messageId)
        .firstOrNull;
  }

  ChatMessage? _resolveLatestActiveToolMessageInCurrentTurn(int groupId) {
    final messages = _ref.read(messagesForGroupProvider(groupId));
    final lastUserIndex = messages.lastIndexWhere((message) => message.isUser);
    final currentTurnMessages =
        lastUserIndex == -1 ? messages : messages.sublist(lastUserIndex + 1);

    for (final message in currentTurnMessages.reversed) {
      if (!message.isAssistant) {
        continue;
      }
      if (message.contentType != MessageContentType.toolInvocation &&
          message.contentType != MessageContentType.actionConfirmation) {
        continue;
      }
      final payload = message.payloadJson;
      if (payload == null) {
        continue;
      }
      ToolInvocation invocation;
      try {
        invocation = ToolInvocation.fromJson(payload);
      } catch (_) {
        continue;
      }
      if (invocation.status == ToolInvocationStatus.awaitingConfirmation ||
          invocation.status == ToolInvocationStatus.running) {
        return message;
      }
    }

    return null;
  }

  Future<void> _markToolMessageCancelled(
      int groupId, ChatMessage message) async {
    final messageId = message.id;
    final payload = message.payloadJson;
    if (messageId == null || payload == null) {
      return;
    }

    final cancelledPayload = {
      ...payload,
      'status': ToolInvocationStatus.cancelled.name,
    };
    final cancelledMessage = message.copyWith(
      text: '已取消工具执行',
      payloadJson: cancelledPayload,
    );
    _messages(groupId).replaceMessage(cancelledMessage);
    await _ref.read(databaseProvider).updateStructuredMessage(
          messageId,
          text: cancelledMessage.text,
          status: cancelledMessage.status,
          contentType: cancelledMessage.contentType,
          payloadJson: jsonEncode(cancelledPayload),
        );
  }

  String _cancelledTurnSummaryText() {
    return '已停止本轮回答。你可以继续提问，或让我基于当前结果继续整理。';
  }

  String _formatSendFailureText(Object error) {
    final rawMessage = error.toString().trim();
    final compactMessage = rawMessage
        .replaceFirst(RegExp(r'^Exception:\s*'), '')
        .replaceFirst(RegExp(r'^发送消息失败:\s*'), '')
        .replaceFirst(RegExp(r'^Exception:\s*'), '')
        .trim();
    if (compactMessage.isEmpty) {
      return '发送失败，请稍后重试。';
    }
    return '发送失败：$compactMessage';
  }

  Future<String?> _validateAttachmentSupport({
    required List<ChatAttachment> attachments,
    required SessionRuntimeConfig? runtime,
    required BaseLLM llm,
    required bool allowUnsupportedImageInputAttempt,
  }) async {
    if (!attachments.any((a) => a.kind == ChatAttachmentKind.image)) {
      return null;
    }

    if (allowUnsupportedImageInputAttempt) {
      Logger.runtime(
        _tag,
        'attachment support overridden by user confirmation',
      );
      return null;
    }

    final runtimeSupport =
        await _resolveRuntimeSelectedModelImageSupport(runtime);
    if (runtimeSupport != null) {
      Logger.runtime(
        _tag,
        'attachment support resolved from runtime model capability',
        data: {
          'supportsImageInput': runtimeSupport,
        },
      );
      return runtimeSupport ? null : '当前模型不支持图片输入，请切换到支持多模态图片输入的模型后重试。';
    }

    final explicitSupport = llm.config['supportsImageInput'];
    if (explicitSupport is bool) {
      Logger.runtime(
        _tag,
        'attachment support resolved from llm.config',
        data: {
          'supportsImageInput': explicitSupport,
        },
      );
      return explicitSupport ? null : '当前模型不支持图片输入，请切换到支持多模态图片输入的模型后重试。';
    }

    final selectedModelSupport =
        await _resolveSelectedModelImageSupport(runtime);
    if (selectedModelSupport != null) {
      Logger.runtime(
        _tag,
        'attachment support resolved from selected model capability',
        data: {
          'supportsImageInput': selectedModelSupport,
        },
      );
      return selectedModelSupport ? null : '当前模型不支持图片输入，请切换到支持多模态图片输入的模型后重试。';
    }

    return null;
  }

  Future<bool?> _resolveSelectedModelImageSupport(
      SessionRuntimeConfig? runtime) async {
    try {
      if (runtime == null) {
        return null;
      }
      final config =
          await _ref.read(sessionLlmConfigResolverProvider).resolve(runtime);
      final raw =
          config.additionalConfig['llm.selected_model_supports_image_input'];
      if (raw is bool) {
        return raw;
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  Future<bool?> _resolveRuntimeSelectedModelImageSupport(
      SessionRuntimeConfig? runtime) async {
    try {
      if (runtime == null) {
        return null;
      }
      final config =
          await _ref.read(sessionLlmConfigResolverProvider).resolve(runtime);
      final raw = config
          .additionalConfig['llm.runtime_selected_model_supports_image_input'];
      if (raw is bool) {
        return raw;
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  Future<void> _recordRuntimeImageInputSupportSuccessIfNeeded(
    List<ChatAttachment> attachments,
    SessionRuntimeConfig? runtime,
  ) async {
    if (!attachments.any((a) => a.kind == ChatAttachmentKind.image)) {
      return;
    }
    try {
      final repository = _ref.read(appSettingsRepositoryProvider);
      final providerId = runtime?.providerId;
      final modelId = runtime?.modelId;
      if (providerId == null || modelId == null) {
        return;
      }
      await repository.saveRuntimeImageInputSupport(
        providerId: providerId,
        modelId: modelId,
        supportsImageInput: true,
      );
      Logger.runtime(
        _tag,
        'recorded runtime image support success',
        data: {
          'providerId': providerId,
          'modelId': modelId,
        },
      );
    } catch (error) {
      Logger.w(
        _tag,
        'failed to record runtime image support success: $error',
      );
    }
  }

  String _formatTurnFailureText(ChatTurn turn) {
    switch (turn.errorMessage) {
      case 'max_iterations_reached':
        return '本轮已达到工具探索上限，已停止继续执行。当前收集到了一些中间结果，但模型还没来得及整理出最终答复。你可以让我基于现有结果继续总结，或缩小问题范围后再试一次。';
      case 'max_tool_calls_reached':
        return '本轮已达到工具调用上限，已停止继续执行。当前保留了部分中间结果，但还没有整理成最终答复。你可以让我基于现有结果继续总结，或把问题范围收窄一些再试。';
      case 'max_duration_reached':
        return '本轮工具执行耗时过长，已自动停止。当前保留了部分中间结果，但还没有形成最终答复。你可以稍后重试，或缩小任务范围后继续。';
      case 'planner_no_terminal_decision':
        return '这轮工具执行已经结束，但模型没有产出最终答复，所以我先停在这里。你可以让我基于当前结果继续总结，或换一种更聚焦的问法再试一次。';
      default:
        final code = turn.errorMessage?.trim();
        if (code == null || code.isEmpty) {
          return '这轮工具执行未能正常完成，已停止继续执行。你可以稍后重试，或把问题说得更具体一些。';
        }
        return '这轮工具执行未能正常完成，已停止继续执行。失败原因：$code。你可以稍后重试，或调整问题后继续。';
    }
  }

  @override
  Future<void> cancelToolInvocation(ChatMessage message) async {
    if (message.id == null ||
        _ref.read(currentGroupProvider)?.isLocal != true) {
      return;
    }

    final payload = message.payloadJson;
    final question =
        message.contentType == MessageContentType.askUserQuestionPrompt;
    final expected = question
        ? ChatTurnStatus.awaitingUserInteraction
        : ChatTurnStatus.awaitingToolConfirmation;
    final traceRecorder = _ref.read(traceRecorderProvider);
    final traceTurnId = _resolveTraceTurnId(payload, traceRecorder);
    final toolName =
        question ? 'ask_user_question' : payload?['toolName'] as String?;
    final agentTurnId = payload == null ? null : payload['agentTurnId'] as int?;
    final groupId = _ref.read(currentGroupProvider)?.id;
    if (groupId == null ||
        agentTurnId == null ||
        !_interactionClaims.add(groupId)) {
      return;
    }
    try {
      if (!await _isPendingInteraction(
        groupId,
        agentTurnId,
        message,
        expected,
      )) {
        return;
      }
      final dbHelper = _ref.read(databaseProvider);
      final turnRepository = _ref.read(chatTurnRepositoryProvider);
      final turn = await turnRepository.getTurn(agentTurnId);
      if (turn == null || turn.status != expected) {
        return;
      }
      final steps = ChatTurnStepRepository(dbHelper);
      final ChatMessage cancelledMessage;
      if (question) {
        for (final step in await steps.listSteps(agentTurnId)) {
          if (step.id != null &&
              step.toolName == 'ask_user_question' &&
              (step.status == ChatTurnStepStatus.planned ||
                  step.status == ChatTurnStepStatus.running)) {
            await steps.markFailed(step.id!, errorCode: 'cancelled_by_user');
          }
        }
        cancelledMessage = message.copyWith(
          text: '已结束本轮问答',
          status: MessageStatus.interrupted,
          contentType: MessageContentType.plainText,
          payloadJson: {
            'agentTurnId': agentTurnId,
            'status': 'cancelled',
          },
        );
      } else {
        final invocation = ToolInvocation.fromJson(payload!).copyWith(
          status: ToolInvocationStatus.cancelled,
          requiresConfirmation: false,
          summary: '已取消工具执行',
        );
        await recordCancelledToolCall(
          stepRepository: steps,
          eventRepository: _ref.read(chatEventRepositoryProvider),
          turn: turn,
          invocation: invocation,
        );
        cancelledMessage = message.copyWith(
          text: '已取消工具执行',
          contentType: MessageContentType.toolInvocation,
          payloadJson: {...payload, ...invocation.toJson()},
        );
      }
      await dbHelper.updateStructuredMessage(
        message.id!,
        text: cancelledMessage.text,
        status: cancelledMessage.status,
        contentType: cancelledMessage.contentType,
        payloadJson: jsonEncode(cancelledMessage.payloadJson),
      );
      await turnRepository.markCancelled(
        agentTurnId,
        stopReason: 'cancelled_by_user',
      );
      _ref
          .read(inAppTaskNoticesProvider.notifier)
          .retainCurrentInteraction(groupId, null, throughTurnId: agentTurnId);
      _messages(groupId).replaceMessage(cancelledMessage);
      if (question) {
        _ref.read(questionCardDraftsProvider.notifier).clearDraft(message.id!);
      }
      _runs.releaseSuspendedTurn(groupId: groupId, turnId: agentTurnId);
      await _abandonPendingInputs(
          _ref.read(followUpDispatchQueueProvider(groupId)), groupId,
          cancelled: true);
      _sendState(groupId).setPhase(ChatSendPhase.idle);

      traceRecorder.record(
        turnId: traceTurnId,
        stage: ChatTraceStage.toolConfirmationAction,
        status: ChatTraceStatus.success,
        summary: '用户取消工具执行',
        data: {
          'action': 'cancel',
          'messageId': message.id,
          if (toolName != null) 'toolName': toolName,
        },
      );
    } finally {
      _interactionClaims.remove(groupId);
    }
  }

  @override
  Future<void> confirmToolInvocation(
    ChatMessage message, {
    bool trustTool = false,
  }) async {
    final latestMessage = _resolveLatestMessageById(message);
    final effectiveMessage = latestMessage ?? message;
    final payload = effectiveMessage.payloadJson;
    final currentGroup = _ref.read(currentGroupProvider);
    if (effectiveMessage.id == null ||
        payload == null ||
        currentGroup?.isLocal != true ||
        currentGroup?.id == null) {
      return;
    }

    final invocation = ToolInvocation.fromJson(payload);
    if (invocation.status != ToolInvocationStatus.awaitingConfirmation ||
        !invocation.requiresConfirmation) {
      Logger.w(
        _tag,
        'ignore stale tool confirmation tap messageId=${effectiveMessage.id} tool=${invocation.toolName} status=${invocation.status.name}',
      );
      return;
    }

    final traceRecorder = _ref.read(traceRecorderProvider);
    final traceTurnId = _resolveTraceTurnId(payload, traceRecorder);
    final agentTurnId = payload['agentTurnId'] as int?;
    traceRecorder.record(
      turnId: traceTurnId,
      stage: ChatTraceStage.toolConfirmationAction,
      status: ChatTraceStatus.success,
      summary: '用户确认继续执行工具',
      data: {
        'action': 'confirm',
        'messageId': effectiveMessage.id,
        'toolName': invocation.toolName,
        'trustTool': trustTool,
      },
    );
    if (agentTurnId != null) {
      await _resumeAgentLoopConfirmation(
        turnId: agentTurnId,
        invocation: invocation,
        traceTurnId: traceTurnId,
        trustTool: trustTool,
        sourceMessage: effectiveMessage,
      );
      return;
    }
  }

  @override
  Future<void> submitQuestionAnswers(
    ChatMessage message, {
    required AskUserQuestionResponse response,
  }) async {
    final payload = message.payloadJson;
    final currentGroup = _ref.read(currentGroupProvider);
    if (message.id == null ||
        payload == null ||
        currentGroup?.isLocal != true ||
        currentGroup?.id == null) {
      return;
    }
    final turnId = payload['agentTurnId'] as int?;
    if (turnId == null) {
      return;
    }
    final request = AskUserQuestionRequest.fromJson(payload);
    final groupId = currentGroup!.id!;
    await _resumeInteraction(
      groupId: groupId,
      turnId: turnId,
      sourceMessage: message,
      expectedStatus: ChatTurnStatus.awaitingUserInteraction,
      buildProcessor: (run) => _buildQuestionResumeProcessor(
        run: run,
        groupId: groupId,
        traceTurnId:
            _resolveTraceTurnId(payload, _ref.read(traceRecorderProvider)),
        turnId: turnId,
        sourceMessage: message,
        response: response,
        dbHelper: _ref.read(databaseProvider),
      ),
      stream: (harness, config) => harness.resumeAfterQuestionAnswered(
        turnId: turnId,
        request: request,
        response: response,
        config: config,
      ),
    );
  }

  Future<void> _resumeAgentLoopConfirmation({
    required int turnId,
    required ToolInvocation invocation,
    required String traceTurnId,
    required bool trustTool,
    required ChatMessage sourceMessage,
  }) async {
    final groupId = _ref.read(currentGroupProvider)?.id;
    if (groupId == null || sourceMessage.id == null) return;
    await _resumeInteraction(
      groupId: groupId,
      turnId: turnId,
      sourceMessage: sourceMessage,
      expectedStatus: ChatTurnStatus.awaitingToolConfirmation,
      buildProcessor: (run) => _buildConfirmationResumeProcessor(
        run: run,
        groupId: groupId,
        traceTurnId: traceTurnId,
        turnId: turnId,
        invocation: invocation,
        sourceMessage: sourceMessage,
        sourceMessageId: sourceMessage.id!,
        dbHelper: _ref.read(databaseProvider),
      ),
      stream: (harness, config) => harness.resumeAfterConfirmation(
        turnId: turnId,
        invocation: invocation,
        config: config,
        trustTool: trustTool,
      ),
    );
  }

  Future<void> _resumeInteraction({
    required int groupId,
    required int turnId,
    required ChatMessage sourceMessage,
    required ChatTurnStatus expectedStatus,
    required AgentEventProcessor Function(AgentRun run) buildProcessor,
    required Stream<ChatEvent> Function(TurnHarness harness, ChatConfig config)
        stream,
  }) async {
    final createHarness = _ref.read(turnHarnessFactoryProvider);
    if (createHarness == null) return;
    final runtime = _ref.read(currentSessionRuntimeConfigProvider);
    final prompt = _ref.read(systemPromptProvider);
    if (!_interactionClaims.add(groupId)) return;
    AgentRun? run;
    PendingTurnModelUnavailable? blocked;
    try {
      if (!await _isPendingInteraction(
          groupId, turnId, sourceMessage, expectedStatus)) {
        return;
      }
      run = _runs.resume(
          groupId: groupId,
          turnId: turnId,
          execute: (run) async {
            _sendState(groupId).setPhase(ChatSendPhase.preparing);
            final waiting =
                await _ref.read(chatTurnRepositoryProvider).getTurn(turnId);
            if (waiting?.groupId != groupId ||
                waiting?.status != expectedStatus) {
              return AgentRunOutcome.completed;
            }
            final ChatConfig config;
            try {
              config = await _buildChatConfig(
                  runtime: runtime,
                  prompt: prompt,
                  run: run,
                  resumeTurn: waiting);
            } on PendingTurnModelUnavailable catch (error) {
              blocked = error;
              return AgentRunOutcome.suspended;
            }
            final processor = buildProcessor(run);
            await _runAgentEventStream(
              run: run,
              stream: stream(createHarness(groupId), config),
              processor: processor,
              onError: (error, stack, completion) =>
                  completion.completeError(error, stack),
              onSuccess: () => _finalizeTurnOutcome(
                  config: config,
                  groupId: groupId,
                  turnId: run.turnId!,
                  processor: processor),
            );
            return _runOutcome(run);
          });
    } finally {
      _interactionClaims.remove(groupId);
    }
    if (run == null) return;
    _sendState(groupId).setPhase(ChatSendPhase.queued);
    final pending = _ref.read(followUpDispatchQueueProvider(groupId));
    try {
      final outcome = await run.done;
      if (blocked case final error?) {
        _sendState(groupId).setPhase(
            expectedStatus == ChatTurnStatus.awaitingToolConfirmation
                ? ChatSendPhase.awaitingConfirmation
                : ChatSendPhase.idle);
        throw error;
      }
      if (outcome == AgentRunOutcome.suspended) return;
      if (outcome == AgentRunOutcome.cancelled) {
        await _abandonPendingInputs(pending, groupId, cancelled: true);
      }
      final activeTurnId = run.turnId ?? turnId;
      final latest =
          await _ref.read(chatTurnRepositoryProvider).getTurn(activeTurnId);
      if (latest?.status == expectedStatus &&
          _runs.mainTurnForGroup(groupId)?.phase == AgentRunPhase.suspended) {
        _sendState(groupId).setPhase(
            expectedStatus == ChatTurnStatus.awaitingToolConfirmation
                ? ChatSendPhase.awaitingConfirmation
                : ChatSendPhase.idle);
        return;
      }
      _sendState(groupId)
          .update(phase: ChatSendPhase.idle, isGenerating: false);
      if (outcome == AgentRunOutcome.cancelled) return;
      await _startQueuedNextTurnIfNeeded(
          groupId: groupId,
          runtime: runtime,
          prompt: prompt,
          scheduleAutoSummary: () {});
    } on PendingTurnModelUnavailable {
      rethrow;
    } catch (error) {
      await _abandonPendingInputs(pending, groupId,
          cancelled: run.isCancellationRequested);
      _sendState(groupId).setPhase(ChatSendPhase.idle);
      await _appendVisibleSendFailureMessage(
        run: run,
        error: error,
      );
      rethrow;
    }
  }

  Future<bool> _isPendingInteraction(
    int groupId,
    int turnId,
    ChatMessage source,
    ChatTurnStatus expected,
  ) async {
    bool canResume() {
      final active = _runs.mainTurnForGroup(groupId);
      return active == null ||
          (active.phase == AgentRunPhase.suspended && active.turnId == turnId);
    }

    if (!canResume()) return false;
    final repository = _ref.read(chatTurnRepositoryProvider);
    final pending = await repository.isPendingInteraction(
      groupId: groupId,
      turnId: turnId,
      expected: expected,
      source: source,
    );
    final current = _ref.read(currentGroupProvider);
    return pending &&
        current?.id == groupId &&
        current?.isLocal == true &&
        canResume();
  }

  AgentEventProcessor _buildQuestionResumeProcessor({
    required AgentRun run,
    required int groupId,
    required String traceTurnId,
    required int turnId,
    required ChatMessage sourceMessage,
    required AskUserQuestionResponse response,
    required dynamic dbHelper,
  }) {
    final summaries = <String>[];
    return AgentEventProcessor(
      ref: _ref,
      groupId: groupId,
      traceTurnId: traceTurnId,
      agentTurnId: turnId,
      run: run,
      hooks: AgentEventHooks(
        onUserInteractionResult: (event) async {
          summaries.add(event.content ?? sourceMessage.text);
          final resultMessage = sourceMessage.copyWith(
            text: summaries.join('\n'),
            contentType: MessageContentType.askUserQuestionResult,
            payloadJson: {
              'type': 'result',
              ...?sourceMessage.payloadJson,
              'submittedAnswers': response.toJson(),
              'status': 'submitted',
              traceTurnIdPayloadKey: traceTurnId,
            },
          );
          await _replaceStructuredMessage(
            groupId: groupId,
            messageId: sourceMessage.id!,
            message: resultMessage,
            dbHelper: dbHelper,
          );
          _ref
              .read(questionCardDraftsProvider.notifier)
              .clearDraft(sourceMessage.id!);
          return true;
        },
      ),
    );
  }

  AgentEventProcessor _buildConfirmationResumeProcessor({
    required AgentRun run,
    required int groupId,
    required String traceTurnId,
    required int turnId,
    required ToolInvocation invocation,
    required ChatMessage sourceMessage,
    required int sourceMessageId,
    required dynamic dbHelper,
  }) {
    var firstToolExecutionConsumed = false;
    return AgentEventProcessor(
      ref: _ref,
      groupId: groupId,
      traceTurnId: traceTurnId,
      agentTurnId: turnId,
      run: run,
      hooks: AgentEventHooks(
        transformFirstToolExecution: (event) async {
          if (firstToolExecutionConsumed) {
            return false;
          }
          firstToolExecutionConsumed = true;
          final runningPayload = {
            ...?event.payloadJson,
            'agentTurnId': turnId,
            traceTurnIdPayloadKey: traceTurnId,
          };
          final runningMessage = sourceMessage.copyWith(
            text: event.content ?? invocation.summary,
            contentType: MessageContentType.toolInvocation,
            payloadJson: runningPayload,
          );
          await _replaceStructuredMessage(
            groupId: groupId,
            messageId: sourceMessageId,
            message: runningMessage,
            dbHelper: dbHelper,
          );
          return true;
        },
      ),
    );
  }

  Future<void> _replaceStructuredMessage({
    required int groupId,
    required int messageId,
    required ChatMessage message,
    required dynamic dbHelper,
  }) async {
    _messages(groupId).replaceMessage(message);
    await dbHelper.updateStructuredMessage(
      messageId,
      text: message.text,
      status: message.status,
      contentType: message.contentType,
      payloadJson: jsonEncode(message.payloadJson),
    );
  }

  String _resolveTraceTurnId(
    Map<String, dynamic>? payload,
    ChatTraceRecorder traceRecorder,
  ) {
    final rawTurnId = payload?[traceTurnIdPayloadKey];
    if (rawTurnId is String && rawTurnId.isNotEmpty) {
      return rawTurnId;
    }
    return traceRecorder.newTurnId();
  }

  void _recordPersistentPlannerTrace({
    required ChatTraceRecorder recorder,
    required PlannerRequestTraceEvent event,
    required ChatTraceStage stage,
    required ChatTraceStatus status,
    required String summary,
    required Map<String, dynamic> details,
  }) {
    unawaited(
      _resolvePersistentTraceTurnId(event.turnId).then((traceTurnId) {
        recorder.record(
          turnId: traceTurnId,
          stage: stage,
          status: status,
          summary: summary,
          data: details,
          timestamp: event.timestamp,
        );
      }),
    );
  }

  Future<String> _resolvePersistentTraceTurnId(int agentTurnId) async {
    final turn =
        await _ref.read(chatTurnRepositoryProvider).getTurn(agentTurnId);
    return _readTraceTurnIdFromTurn(turn) ?? 'turn_$agentTurnId';
  }

  String? _readTraceTurnIdFromTurn(ChatTurn? turn) {
    final runtimeContext =
        turn?.providerStateJson?[SessionRuntimeMarkerService.runtimeContextKey];
    if (runtimeContext is! Map) {
      return null;
    }
    final raw = runtimeContext[traceTurnIdRuntimeContextKey];
    final value = raw?.toString().trim();
    if (value == null || value.isEmpty) {
      return null;
    }
    return value;
  }

  ChatMessage? _resolveLatestMessageById(ChatMessage message) {
    final messageId = message.id;
    if (messageId == null) {
      return null;
    }
    final messages = _ref.read(messagesProvider);
    for (final candidate in messages) {
      if (candidate.id == messageId) {
        return candidate;
      }
    }
    return null;
  }

  Future<void> _loadGroups() async {
    try {
      final dbHelper = _ref.read(databaseProvider);
      final groups = await dbHelper.getAllGroups();
      _ref.read(groupsProvider.notifier).setGroups(groups);
    } catch (e) {
      Logger.e(_tag, '加载分组失败', e);
    }
  }
}

class _PreparedOutboundUserMessage {
  const _PreparedOutboundUserMessage({
    required this.request,
    required this.text,
    required this.userMessage,
    this.invokedSkill,
  });

  final SendMessageRequest request;
  final String text;
  final ChatMessage userMessage;
  final InvokedSkillContext? invokedSkill;
}

List<SendMessageRequest> _flattenSendRequests(SendMessageRequest request) {
  return <SendMessageRequest>[
    SendMessageRequest(
      text: request.text,
      attachments: request.attachments,
      allowUnsupportedImageInputAttempt:
          request.allowUnsupportedImageInputAttempt,
      dispatchMode: request.dispatchMode,
      assistantRequestId: request.assistantRequestId,
    ),
    ...request.additionalStartMessages.expand(_flattenSendRequests),
  ];
}
