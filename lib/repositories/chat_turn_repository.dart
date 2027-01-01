import 'dart:convert';

import '../database/database_helper.dart';
import '../models/agent/chat_turn_step.dart';
import '../models/chat/chat_attachment.dart';
import '../models/chat/send_message_request.dart';
import '../models/tool/tool_result.dart';
import '../models/chat_event.dart';
import '../models/chat_turn.dart';
import '../models/chat_message.dart';
import '../models/interaction/ask_user_question_request.dart';
import '../models/response/message_content_type.dart';
import '../models/tool/tool_invocation.dart';
import '../services/question_checkpoint.dart';
import '../storage/chat_storage.dart';
import '../storage/local_chat_history.dart';
import '../storage/web_chat_storage.dart';
import 'chat_event_repository.dart';
import 'chat_recovery_repository.dart';

class ChatTurnRepository {
  static final _turnLocksByStorage = Expando<Map<int, Future<void>>>();
  final ChatStorage _storage;

  ChatTurnRepository(this._storage);

  Map<int, Future<void>> get _turnLocks =>
      _turnLocksByStorage[_storage] ??= <int, Future<void>>{};

  Future<T> _withTurnLock<T>(int turnId, Future<T> Function() action) {
    final locks = _turnLocks;
    final previous = locks[turnId] ?? Future<void>.value();
    final result = previous.then((_) => action());
    final tail = result.then<void>((_) {}, onError: (_) {});
    locks[turnId] = tail;
    tail.whenComplete(() {
      if (identical(locks[turnId], tail)) {
        locks.remove(turnId);
      }
    });
    return result;
  }

  /// Settles executions left running by a prior app process at bootstrap.
  Future<List<ChatTurn>> interruptAbandonedTurns({
    ChatRecoveryRepository? recovery,
  }) async {
    final checkpoints = <ChatTurn>[];
    final groups = <int, List<ChatTurn>>{};
    for (final turn in await _unfinishedLocalTurns()) {
      (groups[turn.groupId] ??= []).add(turn);
    }
    for (final MapEntry(key: groupId, value: unfinished) in groups.entries) {
      List<ChatMessage>? messages;
      for (final turn in unfinished) {
        final turnId = turn.id;
        if (turnId == null) continue;
        if (identical(turn, unfinished.last) &&
            turn.status != ChatTurnStatus.running &&
            await _restorePendingInteraction(turn)) {
          checkpoints.add(turn);
          continue;
        }
        messages ??= await _storage.getMessagesByGroup(groupId);
        final owned = messages.where((message) =>
            message.isAssistant &&
            message.payloadJson?['agentTurnId'] == turnId);
        final answer = owned.where(_isFinalAnswer).lastOrNull;
        final terminal = await _persistedTerminalAnswer(groupId, turnId);
        if (terminal != null) {
          final storage = _storage;
          // The terminal projection can already exist outside the first page.
          final existing = answer ??
              (storage is LocalChatHistory && !terminal.isDeliveryOnlyAnswer
                  ? (await storage.interactionMessagesSince(
                          groupId, terminal.createdAt))
                      .where((message) =>
                          message.payloadJson?['agentTurnId'] == turnId &&
                          _isFinalAnswer(message))
                      .lastOrNull
                  : null);
          await _restoreTerminalAnswer(turn, terminal, existing);
          continue;
        }
        if (answer?.status == MessageStatus.completed) {
          await markCompleted(turnId, finalResponseText: answer!.text);
          continue;
        }
        if (answer?.status == MessageStatus.failed) {
          await markFailed(turnId, errorMessage: answer!.text);
          continue;
        }
        if (!owned
            .any((message) => message.status == MessageStatus.interrupted)) {
          final preview = recovery?.read(groupId, 'preview');
          final partial =
              preview?['turn'] == turnId ? (preview?['text']) : null;
          await _storage.insertMessage(
            ChatMessage(
              text: partial is String && partial.trim().isNotEmpty
                  ? '上次运行因应用退出而中断。以下是已生成的部分。\n\n$partial'
                  : '上次运行因应用退出而中断。',
              role: MessageRole.assistant,
              status: MessageStatus.interrupted,
              payloadJson: {
                'agentTurnId': turnId,
                'processInterrupted': true,
              },
            ),
            groupId,
          );
        }
        await markCancelled(turnId, stopReason: 'app_process_interrupted');
      }
      recovery?.write(groupId, 'preview', null);
    }
    return checkpoints;
  }

  bool _isFinalAnswer(ChatMessage message) =>
      message.isAssistant && message.payloadJson?['isFinalAnswer'] == true;

  Future<ChatEvent?> _persistedTerminalAnswer(int groupId, int turnId) async {
    final storage = _storage;
    final event = storage is LocalChatHistory
        ? await storage.latestFinalAnswer(groupId, turnId)
        : (await storage.getEventsByTurn(turnId))
            .where((item) =>
                item.turnId == turnId &&
                item.groupId == groupId &&
                item.eventType == ChatEventType.finalAnswer &&
                item.role == MessageRole.assistant)
            .lastOrNull;
    return event != null &&
            (event.isDeliveryOnlyAnswer ||
                (event.content?.trim().isNotEmpty ?? false))
        ? event
        : null;
  }

  Future<void> _restoreTerminalAnswer(
      ChatTurn turn, ChatEvent event, ChatMessage? existing) async {
    if (!event.isDeliveryOnlyAnswer) {
      final projection = event.projectFinalAnswer(timestamp: event.createdAt);
      final existingId = existing?.id;
      if (existingId == null) {
        await _storage.insertMessage(projection, turn.groupId);
      } else if (existing!.text != projection.text ||
          existing.status != projection.status) {
        await _storage.updateStructuredMessage(
          existingId,
          text: projection.text,
          status: projection.status,
          contentType: projection.contentType,
          payloadJson: jsonEncode({
            ...?existing.payloadJson,
            ...?projection.payloadJson,
          }),
        );
      }
    }
    // Write any missing visible projection first. If startup is interrupted
    // again, the same terminal event can settle the existing row.
    if (event.isFailedAnswer) {
      await markFailed(turn.id!, errorMessage: event.content);
    } else {
      await markCompleted(
        turn.id!,
        stopReason:
            event.isDeliveryOnlyAnswer ? 'visible_deliveries_ready' : null,
        finalResponseText: event.isDeliveryOnlyAnswer ? null : event.content,
      );
    }
  }

  Future<List<ChatTurn>> _unfinishedLocalTurns() async {
    final storage = _storage;
    if (storage is LocalChatHistory) return storage.unfinishedLocalTurns();
    // Other ChatStorage implementations may only expose per-group reads.
    return [
      for (final group in await storage.getAllGroups())
        if (group.id case final int groupId when group.isLocal)
          ...(await storage.getTurnsByGroup(groupId)).where(_isUnfinished),
    ];
  }

  bool _isUnfinished(ChatTurn turn) => switch (turn.status) {
        ChatTurnStatus.running ||
        ChatTurnStatus.awaitingToolConfirmation ||
        ChatTurnStatus.awaitingUserInteraction =>
          true,
        _ => false,
      };

  /// Live actions must match the persisted card as well as the current
  /// unanswered request. A missing card can only be recreated at startup.
  Future<bool> isPendingInteraction({
    required int groupId,
    required int turnId,
    required ChatTurnStatus expected,
    required ChatMessage source,
  }) async {
    if (source.id == null ||
        !source.isAssistant ||
        source.status != MessageStatus.completed ||
        source.payloadJson?['agentTurnId'] != turnId ||
        source.payloadJson?['stepId'] is! int ||
        (expected != ChatTurnStatus.awaitingToolConfirmation &&
            expected != ChatTurnStatus.awaitingUserInteraction)) {
      return false;
    }
    final turn = await _storage.getTurn(turnId);
    if (turn == null ||
        turn.groupId != groupId ||
        turn.status != expected ||
        (await _storage.getGroupById(groupId))?.isLocal != true) {
      return false;
    }
    final card = await _pendingInteraction(turn);
    return card != null &&
        card.id == source.id &&
        card.contentType == source.contentType &&
        jsonEncode(card.payloadJson) == jsonEncode(source.payloadJson);
  }

  /// An interrupted write can leave the turn status ahead of the event or
  /// the timeline behind it. Restore one actionable card from the ledger.
  Future<bool> _restorePendingInteraction(ChatTurn turn) async {
    final card = await _pendingInteraction(turn);
    if (card == null) return false;
    if (card.id == null) await _storage.insertMessage(card, turn.groupId);
    return true;
  }

  /// Returns the authoritative timeline card, or an unsaved replacement if
  /// the ledger is valid and its projection is missing.
  Future<ChatMessage?> _pendingInteraction(ChatTurn turn) async {
    final turnId = turn.id!;
    final isQuestion = turn.status == ChatTurnStatus.awaitingUserInteraction;
    final eventType = isQuestion
        ? ChatEventType.assistantQuestionPrompt
        : ChatEventType.assistantToolConfirmation;
    final contentType = isQuestion
        ? MessageContentType.askUserQuestionPrompt
        : MessageContentType.actionConfirmation;
    final storage = _storage;
    if (storage is! LocalChatHistory) return null;
    final events = await storage.latestInteractionEvents(turn.groupId, turnId);
    final pending = events.firstOrNull;
    final payload = pending?.payloadJson;
    final stepId = payload?['stepId'];
    if (pending == null ||
        pending.groupId != turn.groupId ||
        pending.turnId != turnId ||
        pending.eventType != eventType ||
        payload == null ||
        (payload.containsKey('agentTurnId') &&
            payload['agentTurnId'] != turnId) ||
        stepId is! int) {
      return null;
    }
    final questionSteps =
        isQuestion ? await _storage.getTurnSteps(turnId) : null;
    final step = questionSteps == null
        ? await _storage.getTurnStep(stepId)
        : questionSteps.where((item) => item.id == stepId).singleOrNull;
    final callId = payload['providerCallId'];
    if (step == null ||
        step.turnId != turnId ||
        step.status != ChatTurnStepStatus.planned ||
        (step.providerCallId ?? '') != (callId ?? '')) {
      return null;
    }
    final closed = events.any((item) {
      if (item.sequence <= pending.sequence) return false;
      final resultStep = item.payloadJson?['stepId'];
      return switch (item.eventType) {
        ChatEventType.finalAnswer => true,
        ChatEventType.toolExecutionStarted ||
        ChatEventType.toolResult ||
        ChatEventType.toolError ||
        ChatEventType.userInteractionResult =>
          resultStep != null
              ? resultStep == stepId
              : callId != null && item.payloadJson?['providerCallId'] == callId,
        _ => false,
      };
    });
    if (closed) return null;
    final cardPayload = {
      ...payload,
      'agentTurnId': turnId,
    };
    try {
      if (isQuestion) {
        final request = AskUserQuestionRequest.fromJson(payload);
        if (request.agentTurnId != turnId ||
            step.toolName != 'ask_user_question' ||
            QuestionCheckpoint.restore(request, questionSteps!) == null) {
          return null;
        }
      } else {
        final invocation = ToolInvocation.fromJson(cardPayload);
        // A task proposal created by the previous workflow is never an
        // executable approval or a saved schedule.
        if (invocation.toolName != step.toolName ||
            invocation.toolName == 'create_personal_task' ||
            invocation.status != ToolInvocationStatus.awaitingConfirmation ||
            !invocation.requiresConfirmation) {
          return null;
        }
      }
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
    final messages =
        await storage.interactionMessagesSince(turn.groupId, pending.createdAt);
    ChatMessage? latest;
    for (final message in messages) {
      if (message.isUser ||
          message.status == MessageStatus.interrupted ||
          message.status == MessageStatus.failed ||
          message.payloadJson?['isFinalAnswer'] == true ||
          (isQuestion &&
              message.contentType ==
                  MessageContentType.askUserQuestionResult)) {
        // The opening message can share the request millisecond. A later
        // boundary in timeline order closes the card even on a timestamp tie.
        if (latest != null || message.timestamp.isAfter(pending.createdAt)) {
          return null;
        }
      }
      if (message.contentType == MessageContentType.askUserQuestionPrompt ||
          message.contentType == MessageContentType.actionConfirmation) {
        latest = message;
      }
    }
    final existing = latest?.payloadJson;
    if (latest != null &&
        latest.id != null &&
        latest.isAssistant &&
        latest.contentType == contentType &&
        latest.status == MessageStatus.completed &&
        existing != null &&
        existing['providerCallId'] == callId &&
        (!isQuestion ||
            existing['status'] == null ||
            existing['status'] == 'awaitingResponse') &&
        cardPayload.entries.every((entry) =>
            jsonEncode(existing[entry.key]) == jsonEncode(entry.value))) {
      return latest;
    }
    return ChatMessage(
      text: pending.content ?? (isQuestion ? '请先回答几个问题' : '等待工具确认'),
      role: MessageRole.assistant,
      status: MessageStatus.completed,
      contentType: contentType,
      payloadJson: cardPayload,
    );
  }

  /// Reviewable input for a new turn. Completed steps are evidence only.
  /// Never restart the old executor, replay a tool call or copy tool output
  /// into a user instruction.
  Future<ChatMessage?> continuationDraft(int groupId, int turnId) async {
    final turn = await _storage.getTurn(turnId);
    if (turn == null ||
        turn.groupId != groupId ||
        !(turn.status == ChatTurnStatus.failed ||
            (turn.status == ChatTurnStatus.cancelled &&
                turn.stopReason == 'app_process_interrupted'))) {
      return null;
    }
    final inputs = <String>[];
    var hasStart = false;
    var hasAmendment = false;
    final attachments = <String, ChatAttachment>{};
    final steps = <ChatTurnStep>[];
    for (final id in await taskTurnIds(turn)) {
      final events = await _storage.getEventsByTurn(id);
      Map<String, dynamic>? question;
      for (final event in events) {
        if (event.groupId != groupId || event.turnId != id) continue;
        if (event.eventType == ChatEventType.assistantQuestionPrompt) {
          question = event.payloadJson;
        } else if (event.eventType == ChatEventType.userInteractionResult) {
          for (final answer in _submittedAnswers(question, event)) {
            inputs.add(answer);
            hasAmendment = true;
          }
          question = null;
        } else if (event.eventType == ChatEventType.userMessage &&
            event.userMessageKind != ChatEventUserMessageKind.systemReminder) {
          // A steer at the start of a continuation can also be tagged start.
          final opening =
              event.userMessageKind == ChatEventUserMessageKind.start &&
                  event.payloadJson?['dispatchMode'] !=
                      SendMessageDispatchMode.steer.name;
          final text = event.content?.trim() ?? '';
          if (text.isNotEmpty) inputs.add(text);
          final files = ChatRecoveryRepository.readPhotos({
            'photos': event.payloadJson?['attachments'],
          });
          // An attachment-only correction (or initial prompt) is still a
          // distinct submission. Counting text fragments loses this fact.
          if ((hasStart || !opening) && (text.isNotEmpty || files.isNotEmpty)) {
            hasAmendment = true;
          }
          if (opening) hasStart = true;
          for (final item in files) {
            attachments[item.localId] = item;
          }
        }
      }
      // A persisted turn owns its opening messages before the harness emits
      // their events. Recover any missing suffix only into the editable draft.
      if (id == turnId && turn.stopReason == 'app_process_interrupted') {
        final context = turn.providerStateJson?['runtime_context'];
        final seeds = context is Map ? context['seeded_user_messages'] : null;
        if (seeds is List) {
          final recorded = events
              .where((event) =>
                  event.groupId == groupId &&
                  event.turnId == id &&
                  event.eventType == ChatEventType.userMessage &&
                  event.userMessageKind == ChatEventUserMessageKind.start)
              .map((event) => event.payloadJson?['messageId'])
              .toSet();
          for (final seed in seeds.whereType<Map>()) {
            final messageId = seed['messageId'];
            if (messageId is! int ||
                seed['kind'] != ChatEventUserMessageKind.start.name ||
                !recorded.add(messageId)) {
              continue;
            }
            final text = seed['text'];
            if (text is String && text.trim().isNotEmpty) {
              inputs.add(text.trim());
            }
            for (final file in ChatRecoveryRepository.readPhotos({
              'photos': seed['attachments'],
            })) {
              attachments[file.localId] = file;
            }
            hasStart = true;
          }
        }
      }
      steps.addAll(await _storage.getTurnSteps(id));
    }
    if (!hasStart && turn.userInput.trim().isNotEmpty) {
      inputs.insert(0, turn.userInput);
    }
    final finished = <String>{};
    final uncertain = <String>{};
    final sources = <String>{};
    for (final step in steps) {
      // Submitted answers already appear with the user's amendments above.
      if (step.toolName == 'ask_user_question') continue;
      if (step.status == ChatTurnStepStatus.running ||
          (step.status == ChatTurnStepStatus.failed &&
              step.resultJson?['outcome'] == 'unconfirmed')) {
        uncertain.add(step.toolName);
      }
      if (step.status != ChatTurnStepStatus.completed) continue;
      final result = ToolResult(
          toolName: step.toolName,
          status: ToolExecutionStatus.success,
          data: step.resultJson);
      final action = result.externalActionOutcome;
      if (action != null && action != ExternalActionOutcome.created) {
        uncertain.add(step.toolName);
        continue;
      }
      finished.add(step.toolName);
      final data = result.data;
      final path = switch (step.toolName) {
        'create_visualization' || 'create_application' => data['sourcePath'],
        'Write' || 'Edit' || 'Read' => data['filePath'],
        _ => null,
      };
      if (path is String && path.startsWith('/') && path.length <= 512) {
        sources.add(jsonEncode(path));
      }
      if (step.toolName == 'fetch_webpage') {
        final url = data['finalUrl'] ?? data['url'];
        final uri = url is String ? Uri.tryParse(url) : null;
        if (uri != null &&
            (uri.scheme == 'https' || uri.scheme == 'http') &&
            uri.host.isNotEmpty &&
            uri.userInfo.isEmpty &&
            !uri.hasQuery &&
            !uri.hasFragment &&
            uri.path.length <= 512) {
          sources.add(jsonEncode(uri.toString()));
        }
      }
    }
    if (turn.status == ChatTurnStatus.failed &&
        finished.isEmpty &&
        uncertain.isEmpty &&
        !hasAmendment) {
      return null;
    }
    return ChatMessage(
      role: MessageRole.user,
      text: [
        '请继续上次中断的任务。',
        if (inputs.length > 1) '以下是原要求和后续补充，有变更时以最后一次为准。',
        ...inputs,
        if (finished.isNotEmpty) '上次已有返回的步骤为 ${finished.join('、')}。',
        if (sources.isNotEmpty) '可核对的来源为 ${sources.take(8).join('、')}。',
        if (uncertain.isNotEmpty) '上次未能确认结果的步骤为 ${uncertain.join('、')}。',
        if (steps.isNotEmpty) '请先核对进度，不要重复执行。涉及外部改动时请先向我确认。',
      ].join('\n'),
      attachments: attachments.values.toList(),
    );
  }

  /// Follows the host's explicit compaction links, newest first when applying
  /// the limit, and returns the selected IDs in chronological order.
  Future<Iterable<int>> taskTurnIds(ChatTurn turn, {int? limit}) async {
    final ids = [turn.id!];
    while (limit == null || ids.length < limit) {
      final runtime = turn.providerStateJson?['runtime_context'];
      final link = runtime is Map ? runtime['compacted_user_updates'] : null;
      final parentId = link is Map ? link['turnId'] : null;
      if (parentId is! int || parentId <= 0 || parentId >= ids.last) break;
      final parent = await _storage.getTurn(parentId);
      if (parent == null ||
          parent.groupId != turn.groupId ||
          parent.status != ChatTurnStatus.completed ||
          parent.stopReason != ChatTurn.compactionContinuationReason ||
          parent.userInput != turn.userInput) {
        break;
      }
      ids.add(parentId);
      turn = parent;
    }
    return ids.reversed;
  }

  // The question supplies labels only. Never copy unselected options,
  // provider identifiers, permission prompts or tool output into user text.
  Iterable<String> _submittedAnswers(
    Map<String, dynamic>? question,
    ChatEvent event,
  ) sync* {
    final submitted = event.payloadJson?['answersByQuestionId'];
    if (submitted is! Map) return;
    final questions = question?['questions'];
    final labels = <String, String>{};
    if (question?['providerCallId'] == event.payloadJson?['providerCallId'] &&
        questions is List) {
      for (final item in questions.whereType<Map>()) {
        final id = item['id'];
        final header = item['header'];
        if (id is String && header is String) labels[id] = header.trim();
      }
    }
    for (final entry in submitted.entries) {
      final value = entry.value;
      if (value is! String || value.trim().isEmpty) continue;
      final label = labels[entry.key] ?? '';
      yield '上次我对「${label.isEmpty ? '补充问题' : label}」的答复是「${value.trim()}」。';
    }
  }

  Future<int> createTurn(ChatTurn turn) {
    return _storage.insertTurn(turn);
  }

  /// Moves one running segment to a fresh continuation without an orphan gap.
  Future<int> createCompactionContinuation(
      int parentTurnId, ChatTurn continuation) {
    final storage = _storage;
    if (storage is! LocalChatHistory ||
        continuation.id != null ||
        continuation.status != ChatTurnStatus.running) {
      throw StateError('Compaction requires a durable local continuation');
    }
    return storage.commitCompactionContinuation(parentTurnId, continuation);
  }

  Future<ChatTurn?> getTurn(int id) {
    return _storage.getTurn(id);
  }

  Future<List<ChatTurn>> getTurnsByGroup(int groupId) {
    return _storage.getTurnsByGroup(groupId);
  }

  Future<void> incrementIteration(int turnId) => _withTurnLock(turnId, () async {
        final now = DateTime.now();
        final storage = _storage;
        if (storage is DatabaseHelper) {
          await storage.incrementTurnCounters(
            turnId,
            iterationDelta: 1,
            updatedAt: now,
          );
          return;
        }
        if (storage is WebChatStorage) {
          await storage.updateTurnAtomically(
            turnId,
            (turn) => turn.copyWith(
              iterationCount: turn.iterationCount + 1,
              updatedAt: now,
            ),
          );
          return;
        }
        final turn = await _requireTurn(turnId);
        await storage.updateTurn(
          turn.copyWith(
            iterationCount: turn.iterationCount + 1,
            updatedAt: now,
          ),
        );
      });

  Future<void> incrementToolCallCount(int turnId, {int by = 1}) =>
      _withTurnLock(turnId, () async {
        final now = DateTime.now();
        final storage = _storage;
        if (storage is DatabaseHelper) {
          await storage.incrementTurnCounters(
            turnId,
            toolCallDelta: by,
            updatedAt: now,
          );
          return;
        }
        if (storage is WebChatStorage) {
          await storage.updateTurnAtomically(
            turnId,
            (turn) => turn.copyWith(
              toolCallCount: turn.toolCallCount + by,
              updatedAt: now,
            ),
          );
          return;
        }
        final turn = await _requireTurn(turnId);
        await storage.updateTurn(
          turn.copyWith(
            toolCallCount: turn.toolCallCount + by,
            updatedAt: now,
          ),
        );
      });

  Future<void> updateRuntimeState(
    int turnId, {
    ChatTurnProviderStyle? providerStyle,
    String? modelName,
    Map<String, dynamic>? providerStateJson,
  }) =>
      _withTurnLock(turnId, () async {
        final now = DateTime.now();
        final storage = _storage;
        if (storage is DatabaseHelper) {
          await storage.updateTurnColumns(turnId, {
            if (providerStyle != null) 'provider_style': providerStyle.name,
            if (modelName != null) 'model_name': modelName,
            if (providerStateJson != null)
              'provider_state_json': providerStateJson,
            'updated_at': now.millisecondsSinceEpoch,
          });
          return;
        }
        if (storage is WebChatStorage) {
          await storage.updateTurnAtomically(
            turnId,
            (turn) => turn.copyWith(
              providerStyle: providerStyle ?? turn.providerStyle,
              modelName: modelName ?? turn.modelName,
              providerStateJson: providerStateJson ?? turn.providerStateJson,
              updatedAt: now,
            ),
          );
          return;
        }
        final turn = await _requireTurn(turnId);
        await storage.updateTurn(
          turn.copyWith(
            providerStyle: providerStyle ?? turn.providerStyle,
            modelName: modelName ?? turn.modelName,
            providerStateJson: providerStateJson ?? turn.providerStateJson,
            updatedAt: now,
          ),
        );
      });

  Future<void> markAwaitingToolConfirmation(int turnId) =>
      _updateStatus(turnId, ChatTurnStatus.awaitingToolConfirmation);

  Future<void> markAwaitingUserInteraction(int turnId) =>
      _updateStatus(turnId, ChatTurnStatus.awaitingUserInteraction);

  Future<void> markRunning(int turnId) =>
      _updateStatus(turnId, ChatTurnStatus.running);

  Future<void> _updateStatus(int turnId, ChatTurnStatus status) =>
      _withTurnLock(turnId, () async {
        final now = DateTime.now();
        final storage = _storage;
        if (storage is DatabaseHelper) {
          await storage.updateTurnColumns(turnId, {
            'status': status.name,
            'updated_at': now.millisecondsSinceEpoch,
          });
          return;
        }
        if (storage is WebChatStorage) {
          await storage.updateTurnAtomically(
            turnId,
            (turn) => turn.copyWith(status: status, updatedAt: now),
          );
          return;
        }
        final turn = await _requireTurn(turnId);
        await storage.updateTurn(
          turn.copyWith(status: status, updatedAt: now),
        );
      });

  Future<void> markCancelled(int turnId, {String? stopReason}) =>
      _withTurnLock(turnId, () async {
        final now = DateTime.now();
        final storage = _storage;
        if (storage is DatabaseHelper) {
          final nowMs = now.millisecondsSinceEpoch;
          await storage.updateTurnColumns(turnId, {
            'status': ChatTurnStatus.cancelled.name,
            if (stopReason != null) 'stop_reason': stopReason,
            'completed_at': nowMs,
            'updated_at': nowMs,
          });
          return;
        }
        if (storage is WebChatStorage) {
          await storage.updateTurnAtomically(
            turnId,
            (turn) => turn.copyWith(
              status: ChatTurnStatus.cancelled,
              stopReason: stopReason ?? turn.stopReason,
              completedAt: now,
              updatedAt: now,
            ),
          );
          return;
        }
        final turn = await _requireTurn(turnId);
        await storage.updateTurn(
          turn.copyWith(
            status: ChatTurnStatus.cancelled,
            stopReason: stopReason ?? turn.stopReason,
            completedAt: now,
            updatedAt: now,
          ),
        );
      });

  Future<void> incrementIterationAndToolCount(int turnId) =>
      _withTurnLock(turnId, () async {
        final now = DateTime.now();
        final storage = _storage;
        if (storage is DatabaseHelper) {
          await storage.incrementTurnCounters(
            turnId,
            iterationDelta: 1,
            toolCallDelta: 1,
            updatedAt: now,
          );
          return;
        }
        if (storage is WebChatStorage) {
          await storage.updateTurnAtomically(
            turnId,
            (turn) => turn.copyWith(
              iterationCount: turn.iterationCount + 1,
              toolCallCount: turn.toolCallCount + 1,
              updatedAt: now,
            ),
          );
          return;
        }
        final turn = await _requireTurn(turnId);
        await storage.updateTurn(
          turn.copyWith(
            iterationCount: turn.iterationCount + 1,
            toolCallCount: turn.toolCallCount + 1,
            updatedAt: now,
          ),
        );
      });

  Future<void> markCompleted(
    int turnId, {
    String? stopReason,
    String? finalResponseText,
  }) =>
      _withTurnLock(turnId, () async {
        final now = DateTime.now();
        final storage = _storage;
        if (storage is DatabaseHelper) {
          final nowMs = now.millisecondsSinceEpoch;
          await storage.updateTurnColumns(turnId, {
            'status': ChatTurnStatus.completed.name,
            if (stopReason != null) 'stop_reason': stopReason,
            if (finalResponseText != null)
              'final_response_text': finalResponseText,
            'completed_at': nowMs,
            'updated_at': nowMs,
          });
          return;
        }
        if (storage is WebChatStorage) {
          await storage.updateTurnAtomically(
            turnId,
            (turn) => turn.copyWith(
              status: ChatTurnStatus.completed,
              stopReason: stopReason ?? turn.stopReason,
              finalResponseText: finalResponseText ?? turn.finalResponseText,
              completedAt: now,
              updatedAt: now,
            ),
          );
          return;
        }
        final turn = await _requireTurn(turnId);
        await storage.updateTurn(
          turn.copyWith(
            status: ChatTurnStatus.completed,
            stopReason: stopReason ?? turn.stopReason,
            finalResponseText: finalResponseText ?? turn.finalResponseText,
            completedAt: now,
            updatedAt: now,
          ),
        );
      });

  Future<void> markFailed(int turnId, {String? errorMessage}) =>
      _withTurnLock(turnId, () async {
        final now = DateTime.now();
        final storage = _storage;
        if (storage is DatabaseHelper) {
          await storage.updateTurnColumns(turnId, {
            'status': ChatTurnStatus.failed.name,
            if (errorMessage != null) 'error_message': errorMessage,
            'updated_at': now.millisecondsSinceEpoch,
          });
          return;
        }
        if (storage is WebChatStorage) {
          await storage.updateTurnAtomically(
            turnId,
            (turn) => turn.copyWith(
              status: ChatTurnStatus.failed,
              errorMessage: errorMessage ?? turn.errorMessage,
              updatedAt: now,
            ),
          );
          return;
        }
        final turn = await _requireTurn(turnId);
        await storage.updateTurn(
          turn.copyWith(
            status: ChatTurnStatus.failed,
            errorMessage: errorMessage ?? turn.errorMessage,
            updatedAt: now,
          ),
        );
      });

  /// Settles a suspended confirmation or question turn: resolves pending steps,
  /// appends `tool_cancelled` transcript event(s), updates any persisted prompt
  /// card, and marks the turn cancelled. Returns the updated card if found.
  Future<ChatMessage?> cancelSuspendedInteractionTurn(
    int turnId, {
    ChatEventRepository? eventRepository,
  }) async {
    final turn = await _storage.getTurn(turnId);
    if (turn == null) return null;
    final isQuestion = turn.status == ChatTurnStatus.awaitingUserInteraction;
    final isConfirmation =
        turn.status == ChatTurnStatus.awaitingToolConfirmation;
    if (!isQuestion && !isConfirmation) return null;

    final card =
        await _findSuspendedInteractionCard(turn, isQuestion: isQuestion);
    final events = eventRepository ?? ChatEventRepository(_storage);
    final steps = await _storage.getTurnSteps(turnId);
    final pendingSteps = steps
        .where((step) =>
            step.status == ChatTurnStepStatus.planned ||
            step.status == ChatTurnStepStatus.running)
        .toList(growable: false);
    final now = DateTime.now();
    final summaryText = isQuestion ? '已结束本轮问答' : '已取消工具执行';
    int? lastCheckpointStepId;
    for (final step in pendingSteps) {
      if (step.id != null) {
        lastCheckpointStepId = step.id;
        await _storage.updateTurnStep(
          step.copyWith(
            status: ChatTurnStepStatus.skipped,
            errorCode: 'tool_cancelled',
            resultSummary: summaryText,
            updatedAt: now,
            completedAt: now,
          ),
        );
      }
      final result = ToolResult(
        toolName: step.toolName,
        status: ToolExecutionStatus.failure,
        summary: summaryText,
        errorMessage: 'tool_cancelled',
        providerCallId: step.providerCallId,
      );
      await events.appendToolError(
        turnId: turnId,
        groupId: turn.groupId,
        content: result.summary,
        errorCode: 'tool_cancelled',
        payloadJson: {
          ...result.toJson(),
          if (step.id != null) 'stepId': step.id,
          if ((step.providerCallId ?? '').trim().isNotEmpty)
            'providerCallId': step.providerCallId!.trim(),
        },
      );
    }
    if (pendingSteps.isEmpty) {
      final result = ToolResult(
        toolName: isQuestion ? 'ask_user_question' : 'tool',
        status: ToolExecutionStatus.failure,
        summary: summaryText,
        errorMessage: 'tool_cancelled',
      );
      await events.appendToolError(
        turnId: turnId,
        groupId: turn.groupId,
        content: result.summary,
        errorCode: 'tool_cancelled',
        payloadJson: result.toJson(),
      );
    } else if (lastCheckpointStepId != null) {
      final checkpointIndex =
          steps.indexWhere((step) => step.id == lastCheckpointStepId);
      if (checkpointIndex >= 0) {
        for (final step in steps.skip(checkpointIndex + 1)) {
          if (step.status != ChatTurnStepStatus.skipped ||
              step.errorCode != 'tool_not_executed') {
            break;
          }
          final deferred = ToolResult(
            toolName: step.toolName,
            status: ToolExecutionStatus.failure,
            summary: step.resultSummary,
            errorMessage: step.errorCode,
            data: step.resultJson,
            providerCallId: step.providerCallId,
          );
          await events.appendToolError(
            turnId: turnId,
            groupId: turn.groupId,
            content: deferred.summary,
            errorCode: deferred.errorMessage,
            payloadJson: {
              ...deferred.toJson(),
              if (step.id != null) 'stepId': step.id,
            },
          );
        }
      }
    }

    ChatMessage? updatedCard;
    if (card?.id != null) {
      if (isQuestion) {
        updatedCard = card!.copyWith(
          text: '已结束本轮问答',
          status: MessageStatus.interrupted,
          contentType: MessageContentType.plainText,
          payloadJson: {
            'agentTurnId': turnId,
            'status': 'cancelled',
          },
        );
      } else {
        final payload = card!.payloadJson ?? const <String, dynamic>{};
        updatedCard = card.copyWith(
          text: '已取消工具执行',
          contentType: MessageContentType.toolInvocation,
          payloadJson: {
            ...payload,
            'status': ToolInvocationStatus.cancelled.name,
            'requiresConfirmation': false,
            'summary': '已取消工具执行',
          },
        );
      }
      await _storage.updateStructuredMessage(
        card.id!,
        text: updatedCard.text,
        status: updatedCard.status,
        contentType: updatedCard.contentType,
        payloadJson: jsonEncode(updatedCard.payloadJson),
      );
    }

    await markCancelled(turnId, stopReason: 'cancelled_by_user');
    return updatedCard;
  }

  Future<ChatMessage?> _findSuspendedInteractionCard(
    ChatTurn turn, {
    required bool isQuestion,
  }) async {
    final pending = await _pendingInteraction(turn);
    if (pending?.id != null) return pending;
    final messages = await _storage.getMessagesByGroup(turn.groupId);
    for (final message in messages.reversed) {
      final payload = message.payloadJson;
      if (message.id == null ||
          !message.isAssistant ||
          payload?['agentTurnId'] != turn.id) {
        continue;
      }
      if (isQuestion) {
        if (message.contentType == MessageContentType.askUserQuestionPrompt &&
            payload?['status'] != 'cancelled' &&
            payload?['status'] != 'submitted') {
          return message;
        }
      } else {
        if ((message.contentType == MessageContentType.actionConfirmation ||
                message.contentType == MessageContentType.toolInvocation) &&
            payload?['status'] ==
                ToolInvocationStatus.awaitingConfirmation.name) {
          return message;
        }
      }
    }
    return null;
  }

  Future<ChatTurn> _requireTurn(int turnId) async {
    final turn = await _storage.getTurn(turnId);
    if (turn == null) {
      throw StateError('Turn $turnId not found');
    }
    return turn;
  }
}
