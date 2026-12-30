import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/chat_event.dart';
import '../models/chat_group.dart';
import '../models/chat_message.dart';
import '../models/chat_turn.dart';
import '../storage/local_chat_history.dart';
import '../utils/logger.dart';
import '../utils/serial_operations.dart';
import 'chat_collection_providers.dart';
import 'chat_dependency_providers.dart';
import 'chat_reading_position_providers.dart';
import 'task_notifications.dart';

/// Projects durable background-task results into their owning conversation.
final personalTaskChatDeliveryProvider =
    Provider<PersonalTaskChatDelivery>(PersonalTaskChatDelivery.new);

/// Refreshes only the receipt for a task whose answer was just published.
final personalTaskPublishedTurnProvider =
    StateProvider.autoDispose.family<int?, int>((ref, taskId) => null);

class PersonalTaskChatDelivery {
  PersonalTaskChatDelivery(this._ref) {
    _ref.onDispose(() => _disposed = true);
  }

  final Ref _ref;
  final _restoreReads = SerialOperations();
  bool _disposed = false;

  /// Merges one committed text turn without changing the current reading page.
  Future<void> publish({required int groupId, required int turnId}) async {
    final published = await _readPublishedResult(groupId, turnId);
    if (_disposed || published == null) return;
    final (:group, :input, :answer) = published;
    final provider = messagesForGroupProvider(groupId);
    final existing = _ref.read(provider);
    final messageIds = existing.map((row) => row.id).toSet();
    final appended =
        [input, answer].where((row) => !messageIds.contains(row.id));
    if (appended.isNotEmpty) {
      _ref.read(provider.notifier).setMessages([...existing, ...appended]);
    }
    if (!messageIds.contains(answer.id)) {
      _ref
          .read(chatReadingPositionProvider)
          .noteDeliveredResult(groupId, answer);
      final taskId = input.payloadJson?['personalTaskId'];
      if (taskId is int && taskId > 0) {
        _ref.read(personalTaskPublishedTurnProvider(taskId).notifier).state =
            turnId;
      }
    }
    _ref.read(inAppTaskNoticesProvider.notifier).record(
        _notice(groupId, turnId, answer),
        allowVisibleSuppression:
            _ref.read(provider).lastOrNull?.id == answer.id);

    final groups = _ref.read(groupsProvider);
    final catalog = groups.where((item) => item.id == groupId).singleOrNull;
    if (catalog != null && group.lastMessageAt.isAfter(catalog.lastMessageAt)) {
      final refreshed = [
        for (final item in groups)
          if (item.id == groupId)
            item.copyWith(lastMessageAt: group.lastMessageAt)
          else
            item,
      ]..sort((a, b) => b.lastMessageAt.compareTo(a.lastMessageAt));
      _ref.read(groupsProvider.notifier).setGroups(refreshed);
    }
  }

  /// Collects already-delivered tasks missed by the app without reopening them.
  Future<void> restoreRecentResults() => _restoreReads.run(() async {
        if (_disposed) return;
        final service = _ref.read(personalTaskChatServiceProvider);
        if (service == null) return;
        final inbox = _ref.read(inAppTaskNoticesProvider.notifier);
        try {
          final batch = await service.recentChatResults(
            afterTurnId: inbox.personalTaskRecoveryTurnId,
            initialCutoff: DateTime.now().subtract(const Duration(hours: 24)),
          );
          for (final result in batch.results.reversed) {
            if (_disposed) return;
            final published =
                await _readPublishedResult(result.groupId, result.turnId);
            if (_disposed) return;
            if (published == null) continue;
            final latest =
                _ref.read(messagesForGroupProvider(result.groupId)).lastOrNull;
            final added = inbox.record(
              _notice(result.groupId, result.turnId, published.answer),
              allowVisibleSuppression: latest?.id == published.answer.id,
              announce: false,
            );
            if (added) {
              _ref.read(chatReadingPositionProvider).noteDeliveredResult(
                    result.groupId,
                    published.answer,
                  );
            }
          }
          if (!_disposed) {
            inbox.advancePersonalTaskRecovery(batch.throughTurnId);
          }
        } catch (_) {
          Logger.w('PersonalTask', 'Could not recover delivered task notices');
        }
      });

  InAppTaskNotice _notice(int groupId, int turnId, ChatMessage answer) =>
      InAppTaskNotice(
        groupId: groupId,
        turnId: turnId,
        kind: InAppTaskNoticeKind.personalTaskCompleted,
        createdAt: answer.timestamp,
        messageId: answer.id,
      );

  Future<({ChatGroup group, ChatMessage input, ChatMessage answer})?>
      _readPublishedResult(int groupId, int turnId) async {
    final storage = _ref.read(databaseProvider);
    if (storage is! LocalChatHistory) return null;
    final turn = await storage.getTurn(turnId);
    if (turn?.groupId != groupId || turn?.status != ChatTurnStatus.completed) {
      return null;
    }
    final events = await storage.getEventsByTurn(turnId);
    final inputId = ChatEvent.firstInputMessageId(events, groupId);
    if (inputId == null) return null;
    final window = await storage.historyWindow(groupId,
        aroundMessageId: inputId, limit: 2);
    final rows = window?.messages;
    if (rows == null) return null;
    final input =
        rows.where((row) => row.id == inputId && row.isUser).singleOrNull;
    final answer = rows
        .where((row) =>
            row.isAssistant &&
            row.status == MessageStatus.completed &&
            row.payloadJson?['agentTurnId'] == turnId &&
            row.payloadJson?['isFinalAnswer'] == true)
        .singleOrNull;
    if (input == null || answer == null) return null;

    final group = await storage.getGroupById(groupId);
    if (group == null || !group.isLocal) return null;
    return (group: group, input: input, answer: answer);
  }
}
