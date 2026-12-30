import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/providers/chat_collection_providers.dart';
import 'package:ai_chat/providers/chat_dependency_providers.dart';
import 'package:ai_chat/providers/chat_reading_position_providers.dart';
import 'package:ai_chat/providers/personal_task_chat_delivery_provider.dart';
import 'package:ai_chat/providers/task_notifications.dart';
import 'package:ai_chat/storage/local_chat_history.dart';
import 'package:ai_chat/storage/web_chat_storage.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('background result extends only its live tail and preserves reading',
      () async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final storage = WebChatStorage.inMemory();
    final past = DateTime(2026, 4, 24);
    final group = ChatGroup(title: 'Origin', lastMessageAt: past);
    final groupId = await storage.insertGroup(group);
    final otherId = await storage.insertGroup(ChatGroup(title: 'Other'));
    final older = ChatMessage(
        text: 'Earlier request', role: MessageRole.user, timestamp: past);
    older.id = await storage.insertMessage(older, groupId);
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(preferences),
      databaseProvider.overrideWithValue(storage),
    ]);
    addTearDown(container.dispose);
    container
        .read(groupsProvider.notifier)
        .setGroups(await storage.getAllGroups());
    container.read(currentGroupProvider.notifier).state =
        group.copyWith(id: groupId);
    container
        .read(messagesForGroupProvider(groupId).notifier)
        .setMessages([older]);
    final HistoryWindow reading =
        (messages: [older], hasOlder: false, hasNewer: true);
    container.read(readingWindowProvider.notifier).state = reading;
    final position = container.read(chatReadingPositionProvider);
    position.save(groupId, older.id);
    final turnId = await storage.insertTurn(ChatTurn(
      groupId: groupId,
      status: ChatTurnStatus.completed,
      userInput: 'Scheduled request',
      finalResponseText: 'Scheduled answer',
    ));
    final now = past.add(const Duration(days: 1));
    final inputId = await storage.insertMessage(
        ChatMessage(
          text: 'Scheduled request',
          role: MessageRole.user,
          status: MessageStatus.completed,
          timestamp: now,
          payloadJson: {'personalTaskId': 42},
        ),
        groupId);
    final answerId = await storage.insertMessage(
        ChatMessage(
          text: 'Scheduled answer',
          role: MessageRole.assistant,
          status: MessageStatus.completed,
          timestamp: now,
          payloadJson: {'agentTurnId': turnId, 'isFinalAnswer': true},
        ),
        groupId);
    await storage.insertEvent(ChatEvent(
      turnId: turnId,
      groupId: groupId,
      sequence: 1,
      eventType: ChatEventType.userMessage,
      role: MessageRole.user,
      content: 'Scheduled request',
      payloadJson: {
        'messageId': inputId,
        'userMessageKind': ChatEventUserMessageKind.start.name,
      },
    ));
    await storage.updateGroupLastMessageTime(groupId);

    final delivery = container.read(personalTaskChatDeliveryProvider);
    final refreshed = <int?>[];
    final listener = container.listen(personalTaskPublishedTurnProvider(42),
        (_, next) => refreshed.add(next));
    addTearDown(listener.close);
    await delivery.publish(groupId: otherId, turnId: turnId);
    expect(container.read(messagesForGroupProvider(otherId)), isEmpty);
    expect(container.read(messagesProvider), [older]);

    await delivery.publish(groupId: groupId, turnId: turnId);
    expect(container.read(messagesProvider).map((row) => row.id),
        [older.id, inputId, answerId]);
    expect(container.read(visibleMessagesProvider), [older]);
    expect(container.read(readingWindowProvider), same(reading));
    expect(position.get(groupId), older.id);
    final unread = unreadConversationResultIdProvider(groupId);
    expect(container.read(unread), answerId);
    expect(container.read(unreadConversationResultIdProvider(otherId)), isNull);
    expect(refreshed, [turnId]);
    expect(container.read(personalTaskPublishedTurnProvider(43)), isNull);
    final notice = container.read(inAppTaskNoticesProvider).single;
    expect(notice.groupId, groupId);
    expect(notice.turnId, turnId);
    expect(notice.messageId, answerId);
    expect(notice.kind, InAppTaskNoticeKind.personalTaskCompleted);
    position.acknowledgeResult(groupId, answerId);
    await delivery.publish(groupId: groupId, turnId: turnId);
    expect(container.read(unread), isNull);
    expect(refreshed, [turnId]);
    expect(container.read(messagesProvider), hasLength(3));
    final settled = container.read(inAppTaskNoticesProvider).single;
    expect(settled.key, notice.key);
    expect(settled.isRead, isTrue);
  });
}
