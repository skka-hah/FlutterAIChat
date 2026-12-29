import 'dart:convert';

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
import 'chat_recovery_repository.dart';

class ChatTurnRepository {
  final ChatStorage _storage;

  ChatTurnRepository(this._storage);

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
      final messages = await _storage.getMessagesByGroup(groupId);
      for (final turn in unfinished) {
        final turnId = turn.id;
        if (turnId == null) continue;
        if (identical(turn, unfinished.last) &&
            turn.status != ChatTurnStatus.running &&
            await _restorePendingInteraction(turn, messages)) {
          checkpoints.add(turn);
          continue;
        }
        final owned = messages.where((message) =>
            message.isAssistant &&
            message.payloadJson?['agentTurnId'] == turnId);
        final answer = owned
            .where((message) => message.payloadJson?['isFinalAnswer'] == true)
            .lastOrNull;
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

  /// An interrupted write can leave the turn status ahead of the event or
  /// the timeline behind it. Restore one actionable card from the ledger.
  Future<bool> _restorePendingInteraction(
    ChatTurn turn,
    List<ChatMessage> messages,
  ) async {
    final turnId = turn.id!;
    final isQuestion = turn.status == ChatTurnStatus.awaitingUserInteraction;
    final eventType = isQuestion
        ? ChatEventType.assistantQuestionPrompt
        : ChatEventType.assistantToolConfirmation;
    final contentType = isQuestion
        ? MessageContentType.askUserQuestionPrompt
        : MessageContentType.actionConfirmation;
    final events = (await _storage.getEventsByTurn(turnId))
        .where((item) => item.groupId == turn.groupId && item.turnId == turnId)
        .toList(growable: false);
    final pending = events
        .where((item) =>
            item.eventType == ChatEventType.assistantQuestionPrompt ||
            item.eventType == ChatEventType.assistantToolConfirmation)
        .lastOrNull;
    final payload = pending?.payloadJson;
    final stepId = payload?['stepId'];
    if (pending == null ||
        pending.eventType != eventType ||
        payload == null ||
        (payload.containsKey('agentTurnId') &&
            payload['agentTurnId'] != turnId) ||
        stepId is! int) {
      return false;
    }
    if (messages.any((message) =>
        (message.isUser || message.payloadJson?['isFinalAnswer'] == true) &&
        message.timestamp.isAfter(pending.createdAt))) {
      return false;
    }
    final step = await _storage.getTurnStep(stepId);
    final callId = payload['providerCallId'];
    if (step == null ||
        step.turnId != turnId ||
        step.status != ChatTurnStepStatus.planned ||
        (step.providerCallId ?? '') != (callId ?? '')) {
      return false;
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
    if (closed) return false;
    final cardPayload = {
      ...payload,
      'agentTurnId': turnId,
    };
    try {
      if (isQuestion) {
        final request = AskUserQuestionRequest.fromJson(payload);
        if (request.agentTurnId != turnId ||
            step.toolName != 'ask_user_question' ||
            QuestionCheckpoint.restore(
                    request, await _storage.getTurnSteps(turnId)) ==
                null) {
          return false;
        }
      } else {
        final invocation = ToolInvocation.fromJson(cardPayload);
        if (invocation.toolName != step.toolName ||
            invocation.status != ToolInvocationStatus.awaitingConfirmation ||
            !invocation.requiresConfirmation) {
          return false;
        }
      }
    } on FormatException {
      return false;
    } on TypeError {
      return false;
    }
    // Only reuse a card still on the live edge of the timeline.
    for (final message in messages.reversed) {
      if (message.isUser ||
          message.status == MessageStatus.interrupted ||
          message.status == MessageStatus.failed ||
          message.payloadJson?['isFinalAnswer'] == true ||
          (isQuestion &&
              message.contentType ==
                  MessageContentType.askUserQuestionResult)) {
        break;
      }
      if (message.contentType != contentType) continue;
      final existing = message.payloadJson;
      if (message.id != null &&
          existing != null &&
          cardPayload.entries.every((entry) =>
              jsonEncode(existing[entry.key]) == jsonEncode(entry.value))) {
        return true;
      }
      break;
    }
    await _storage.insertMessage(
      ChatMessage(
        text: pending.content ?? (isQuestion ? '请先回答几个问题' : '等待工具确认'),
        role: MessageRole.assistant,
        status: MessageStatus.completed,
        contentType: contentType,
        payloadJson: cardPayload,
      ),
      turn.groupId,
    );
    return true;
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
    for (final id in await _taskTurnIds(turn)) {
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

  // Follow only the host's explicit compaction links. Identical prompts or
  // adjacent turns do not establish that two requests belong to one task.
  Future<Iterable<int>> _taskTurnIds(ChatTurn turn) async {
    final ids = [turn.id!];
    while (true) {
      final runtime = turn.providerStateJson?['runtime_context'];
      final link = runtime is Map ? runtime['compacted_user_updates'] : null;
      final parentId = link is Map ? link['turnId'] : null;
      if (parentId is! int || parentId <= 0 || parentId >= ids.last) break;
      final parent = await _storage.getTurn(parentId);
      if (parent == null ||
          parent.groupId != turn.groupId ||
          parent.status != ChatTurnStatus.completed ||
          parent.stopReason != 'auto_compacted_continue' ||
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

  Future<ChatTurn?> getTurn(int id) {
    return _storage.getTurn(id);
  }

  Future<List<ChatTurn>> getTurnsByGroup(int groupId) {
    return _storage.getTurnsByGroup(groupId);
  }

  Future<void> incrementIteration(int turnId) async {
    final turn = await _requireTurn(turnId);
    await _storage.updateTurn(
      turn.copyWith(
        iterationCount: turn.iterationCount + 1,
        updatedAt: DateTime.now(),
      ),
    );
  }

  Future<void> incrementToolCallCount(int turnId, {int by = 1}) async {
    final turn = await _requireTurn(turnId);
    await _storage.updateTurn(
      turn.copyWith(
        toolCallCount: turn.toolCallCount + by,
        updatedAt: DateTime.now(),
      ),
    );
  }

  Future<void> updateRuntimeState(
    int turnId, {
    ChatTurnProviderStyle? providerStyle,
    String? modelName,
    Map<String, dynamic>? providerStateJson,
  }) async {
    final turn = await _requireTurn(turnId);
    await _storage.updateTurn(
      turn.copyWith(
        providerStyle: providerStyle ?? turn.providerStyle,
        modelName: modelName ?? turn.modelName,
        providerStateJson: providerStateJson ?? turn.providerStateJson,
        updatedAt: DateTime.now(),
      ),
    );
  }

  Future<void> markAwaitingToolConfirmation(int turnId) async {
    final turn = await _requireTurn(turnId);
    await _storage.updateTurn(
      turn.copyWith(
        status: ChatTurnStatus.awaitingToolConfirmation,
        updatedAt: DateTime.now(),
      ),
    );
  }

  Future<void> markAwaitingUserInteraction(int turnId) async {
    final turn = await _requireTurn(turnId);
    await _storage.updateTurn(
      turn.copyWith(
        status: ChatTurnStatus.awaitingUserInteraction,
        updatedAt: DateTime.now(),
      ),
    );
  }

  Future<void> markRunning(int turnId) async {
    final turn = await _requireTurn(turnId);
    await _storage.updateTurn(
      turn.copyWith(
        status: ChatTurnStatus.running,
        updatedAt: DateTime.now(),
      ),
    );
  }

  Future<void> markCancelled(int turnId, {String? stopReason}) async {
    final turn = await _requireTurn(turnId);
    await _storage.updateTurn(
      turn.copyWith(
        status: ChatTurnStatus.cancelled,
        stopReason: stopReason ?? turn.stopReason,
        completedAt: DateTime.now(),
        updatedAt: DateTime.now(),
      ),
    );
  }

  Future<void> incrementIterationAndToolCount(int turnId) async {
    final turn = await _requireTurn(turnId);
    await _storage.updateTurn(
      turn.copyWith(
        iterationCount: turn.iterationCount + 1,
        toolCallCount: turn.toolCallCount + 1,
        updatedAt: DateTime.now(),
      ),
    );
  }

  Future<void> markCompleted(
    int turnId, {
    String? stopReason,
    String? finalResponseText,
  }) async {
    final turn = await _requireTurn(turnId);
    await _storage.updateTurn(
      turn.copyWith(
        status: ChatTurnStatus.completed,
        stopReason: stopReason ?? turn.stopReason,
        finalResponseText: finalResponseText ?? turn.finalResponseText,
        completedAt: DateTime.now(),
        updatedAt: DateTime.now(),
      ),
    );
  }

  Future<void> markFailed(int turnId, {String? errorMessage}) async {
    final turn = await _requireTurn(turnId);
    await _storage.updateTurn(
      turn.copyWith(
        status: ChatTurnStatus.failed,
        errorMessage: errorMessage ?? turn.errorMessage,
        updatedAt: DateTime.now(),
      ),
    );
  }

  Future<ChatTurn> _requireTurn(int turnId) async {
    final turn = await _storage.getTurn(turnId);
    if (turn == null) {
      throw StateError('Turn $turnId not found');
    }
    return turn;
  }
}
