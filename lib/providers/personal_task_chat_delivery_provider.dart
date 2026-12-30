import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/chat_event.dart';
import '../models/chat_message.dart';
import '../models/chat_turn.dart';
import '../storage/local_chat_history.dart';
import 'chat_collection_providers.dart';
import 'chat_dependency_providers.dart';
import 'chat_reading_position_providers.dart';

/// Projects durable background-task results into their owning conversation.
final personalTaskChatDeliveryProvider =
    Provider<PersonalTaskChatDelivery>(PersonalTaskChatDelivery.new);

/// Refreshes only the receipt for a task whose answer was just published.
final personalTaskPublishedTurnProvider =
    StateProvider.autoDispose.family<int?, int>((ref, taskId) => null);

class PersonalTaskChatDelivery {
  PersonalTaskChatDelivery(this._ref);

  final Ref _ref;

  /// Merges one committed text turn without changing the current reading page.
  Future<void> publish({required int groupId, required int turnId}) async {
    final storage = _ref.read(databaseProvider);
    if (storage is! LocalChatHistory) return;
    final turn = await storage.getTurn(turnId);
    if (turn?.groupId != groupId || turn?.status != ChatTurnStatus.completed) {
      return;
    }
    final events = await storage.getEventsByTurn(turnId);
    final inputId = ChatEvent.firstInputMessageId(events, groupId);
    if (inputId == null) return;
    final window = await storage.historyWindow(groupId,
        aroundMessageId: inputId, limit: 2);
    final rows = window?.messages;
    if (rows == null) return;
    final input =
        rows.where((row) => row.id == inputId && row.isUser).singleOrNull;
    final answer = rows
        .where((row) =>
            row.isAssistant &&
            row.status == MessageStatus.completed &&
            row.payloadJson?['agentTurnId'] == turnId &&
            row.payloadJson?['isFinalAnswer'] == true)
        .singleOrNull;
    if (input == null || answer == null) return;

    final group = await storage.getGroupById(groupId);
    if (group == null || !group.isLocal) return;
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
}
