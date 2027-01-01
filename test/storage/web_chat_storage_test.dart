import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/session/session_context_snapshot.dart';
import 'package:ai_chat/models/session/session_runtime_config.dart';
import 'package:ai_chat/models/session/session_runtime_marker.dart';
import 'package:ai_chat/repositories/chat_event_repository.dart';
import 'package:ai_chat/repositories/chat_turn_repository.dart';
import 'package:ai_chat/storage/web_chat_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('concurrent session writes retain distinct IDs and messages', () async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final a = WebChatStorage(preferences);
    final b = WebChatStorage(preferences);
    final groups = await Future.wait([
      a.insertGroup(ChatGroup(title: 'A')),
      b.insertGroup(ChatGroup(title: 'B')),
    ]);
    expect(groups.toSet(), hasLength(2));
    final messages = await Future.wait([
      a.insertMessage(
          ChatMessage(text: 'A', role: MessageRole.user), groups[0]),
      b.insertMessage(
          ChatMessage(text: 'B', role: MessageRole.user), groups[1]),
    ]);
    expect(messages.toSet(), hasLength(2));
    expect((await a.getMessagesByGroup(groups[0])).single.text, 'A');
    expect((await b.getMessagesByGroup(groups[1])).single.text, 'B');
  });

  test('web storage uses latest-first pagination windows', () async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final storage = WebChatStorage(preferences);
    final groupId = await storage.insertGroup(
      ChatGroup(title: 'group'),
    );

    for (var index = 0; index < 45; index += 1) {
      await storage.insertMessage(
        ChatMessage(
          text: 'Message $index',
          role: index.isEven ? MessageRole.user : MessageRole.assistant,
          timestamp: DateTime(2026, 1, 1, 10, index),
        ),
        groupId,
      );
    }

    final initialMessages = await storage.getMessagesByGroup(groupId);
    final olderMessages = await storage.getMessagesByGroupWithPagination(
      groupId: groupId,
      limit: 20,
      offset: initialMessages.length,
    );

    expect(initialMessages.map((message) => message.text).toList(), [
      for (var index = 25; index < 45; index += 1) 'Message $index',
    ]);
    expect(olderMessages.map((message) => message.text).toList(), [
      for (var index = 5; index < 25; index += 1) 'Message $index',
    ]);
  });

  test('web storage persists and reloads session runtime config by group',
      () async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final storage = WebChatStorage(preferences);
    final groupId = await storage.insertGroup(ChatGroup(title: 'group'));

    final configId = await storage.insertSessionRuntimeConfig(
      SessionRuntimeConfig(
        groupId: groupId,
        providerId: 'openai',
        modelId: 'gpt-5.4',
        providerStyle: ChatTurnProviderStyle.openaiResponses,
        sideProviderId: 'anthropic',
        sideModelId: 'claude-haiku',
        sideProviderStyle: ChatTurnProviderStyle.anthropicMessages,
      ),
    );

    final created = await storage.getSessionRuntimeConfigByGroup(groupId);
    expect(created, isNotNull);
    expect(created!.id, configId);
    expect(created.providerId, 'openai');
    expect(created.sideProviderId, 'anthropic');

    await storage.updateSessionRuntimeConfig(
      created.copyWith(
        providerId: 'anthropic',
        modelId: 'claude-sonnet-4-5',
        providerStyle: ChatTurnProviderStyle.anthropicMessages,
        clearSideProviderId: true,
        clearSideModelId: true,
        clearSideProviderStyle: true,
      ),
    );

    final updated = await storage.getSessionRuntimeConfigByGroup(groupId);
    expect(updated, isNotNull);
    expect(updated!.providerId, 'anthropic');
    expect(updated.modelId, 'claude-sonnet-4-5');
    expect(updated.sideProviderId, isNull);
  });

  test('breaks timestamp ties by id and hydrates attachments for paginated web messages',
      () async {
    final storage = WebChatStorage.inMemory();
    final groupId = await storage.insertGroup(ChatGroup(title: 'ties'));
    final sameTime = DateTime(2026, 6, 1, 12, 0, 0);

    final ids = <int>[];
    for (var i = 0; i < 4; i++) {
      final id = await storage.insertMessage(
        ChatMessage(
          text: 'msg-$i',
          role: i.isEven ? MessageRole.user : MessageRole.assistant,
          timestamp: sameTime,
        ),
        groupId,
      );
      ids.add(id);
      await storage.insertMessageAttachments(id, [
        ChatAttachment.image(
          localId: 'att-$i',
          fileName: 'img-$i.png',
          mimeType: 'image/png',
          status: ChatAttachmentStatus.ready,
        ),
      ]);
    }

    final page1 = await storage.getMessagesByGroupWithPagination(
      groupId: groupId,
      limit: 2,
      offset: 0,
    );
    expect(page1.map((m) => m.id).toList(), [ids[2], ids[3]]);
    expect(page1.map((m) => m.attachments.single.localId), ['att-2', 'att-3']);

    final page2 = await storage.getMessagesByGroupWithPagination(
      groupId: groupId,
      limit: 2,
      offset: 2,
    );
    expect(page2.map((m) => m.id).toList(), [ids[0], ids[1]]);
    expect(page2.map((m) => m.attachments.single.localId), ['att-0', 'att-1']);
  });

  test('breaks equal updated_at ties by id for snapshots, runtime configs, and markers',
      () async {
    final storage = WebChatStorage.inMemory();
    final groupId = await storage.insertGroup(ChatGroup(title: 'tie-breakers'));
    final sameUpdatedAt = DateTime(2026, 6, 1, 12, 0, 0);

    await storage.insertSessionContextSnapshot(SessionContextSnapshot(
      groupId: groupId,
      summaryText: 'older-id',
      coveredUntilTurnId: 1,
      createdAt: sameUpdatedAt,
      updatedAt: sameUpdatedAt,
    ));
    final newerSnapshotId =
        await storage.insertSessionContextSnapshot(SessionContextSnapshot(
      groupId: groupId,
      summaryText: 'newer-id',
      coveredUntilTurnId: 2,
      createdAt: sameUpdatedAt,
      updatedAt: sameUpdatedAt,
    ));
    final latestSnapshot =
        await storage.getLatestSessionContextSnapshotByGroup(groupId);
    expect(latestSnapshot?.id, newerSnapshotId);
    expect(latestSnapshot?.summaryText, 'newer-id');

    await storage.insertSessionRuntimeMarker(SessionRuntimeMarker(
      groupId: groupId,
      lastInjectedDate: '2026-06-01',
      updatedAt: sameUpdatedAt,
    ));
    final newerMarkerId =
        await storage.insertSessionRuntimeMarker(SessionRuntimeMarker(
      groupId: groupId,
      lastInjectedDate: '2026-06-02',
      updatedAt: sameUpdatedAt,
    ));
    final latestMarker =
        await storage.getLatestSessionRuntimeMarkerByGroup(groupId);
    expect(latestMarker?.id, newerMarkerId);
    expect(latestMarker?.lastInjectedDate, '2026-06-02');
  });

  test('concurrent turn and event repositories on shared WebChatStorage stay atomic',
      () async {
    final storage = WebChatStorage.inMemory();
    final groupId = await storage.insertGroup(ChatGroup(title: 'atomic-web'));
    final turnsA = ChatTurnRepository(storage);
    final turnsB = ChatTurnRepository(storage);
    final eventsA = ChatEventRepository(storage);
    final eventsB = ChatEventRepository(storage);

    final turnId = await turnsA.createTurn(ChatTurn(
      groupId: groupId,
      status: ChatTurnStatus.running,
      userInput: 'parallel web batch',
    ));

    await Future.wait([
      turnsA.incrementToolCallCount(turnId),
      turnsB.incrementToolCallCount(turnId),
      turnsA.incrementToolCallCount(turnId),
      turnsB.markAwaitingToolConfirmation(turnId),
      eventsA.appendToolResult(
          turnId: turnId, groupId: groupId, content: 'r1'),
      eventsB.appendToolResult(
          turnId: turnId, groupId: groupId, content: 'r2'),
      eventsA.appendToolResult(
          turnId: turnId, groupId: groupId, content: 'r3'),
    ]);

    final updated = (await turnsA.getTurn(turnId))!;
    expect(updated.toolCallCount, 3);
    expect(updated.status, ChatTurnStatus.awaitingToolConfirmation);
    final events = await eventsA.listEventsByTurn(turnId);
    expect(events.map((e) => e.sequence).toList(), [1, 2, 3]);
  });
}
