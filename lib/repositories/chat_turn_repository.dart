import 'dart:convert';

import '../models/agent/chat_turn_step.dart';
import '../models/tool/tool_result.dart';
import '../models/chat_event.dart';
import '../models/chat_turn.dart';
import '../models/chat_message.dart';
import '../storage/chat_storage.dart';
import 'chat_recovery_repository.dart';

class ChatTurnRepository {
  final ChatStorage _storage;

  ChatTurnRepository(this._storage);

  /// Settles executions left running by a prior app process at bootstrap.
  Future<List<ChatTurn>> interruptAbandonedTurns({
    ChatRecoveryRepository? recovery,
  }) async {
    final checkpoints = <ChatTurn>[];
    for (final group in await _storage.getAllGroups()) {
      final groupId = group.id;
      if (groupId == null) continue;
      final turns = await _storage.getTurnsByGroup(groupId);
      final waiting = turns.where((turn) =>
          turn.id != null &&
          (turn.status == ChatTurnStatus.awaitingToolConfirmation ||
              turn.status == ChatTurnStatus.awaitingUserInteraction));
      if (waiting.isNotEmpty) checkpoints.add(waiting.last);
      for (final turn in turns) {
        final turnId = turn.id;
        if (turnId == null || turn.status != ChatTurnStatus.running) continue;
        final messages = await _storage.getMessagesByGroup(groupId);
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
    final inputs = (await _storage.getEventsByTurn(turnId)).where((event) =>
        event.groupId == groupId &&
        event.eventType == ChatEventType.userMessage &&
        event.userMessageKind != ChatEventUserMessageKind.systemReminder);
    final steps = await _storage.getTurnSteps(turnId);
    final finished = <String>[];
    final uncertain = <String>[];
    final sources = <String>{};
    for (final step in steps) {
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
        'create_artifact' => data['sourcePath'],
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
        uncertain.isEmpty) {
      return null;
    }
    return ChatMessage(
      role: MessageRole.user,
      text: [
        '请继续上次中断的任务。',
        if (inputs.isEmpty) turn.userInput,
        for (final input in inputs)
          if (input.content?.isNotEmpty == true) input.content!,
        if (finished.isNotEmpty) '上次已有返回的步骤为 ${finished.join('、')}。',
        if (sources.isNotEmpty) '可核对的来源为 ${sources.take(8).join('、')}。',
        if (uncertain.isNotEmpty) '上次未能确认结果的步骤为 ${uncertain.join('、')}。',
        if (steps.isNotEmpty) '请先核对进度，不要重复执行。涉及外部改动时请先向我确认。',
      ].join('\n'),
      attachments: [
        for (final input in inputs)
          ...ChatRecoveryRepository.readPhotos({
            'photos': input.payloadJson?['attachments'],
          }),
      ],
    );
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
