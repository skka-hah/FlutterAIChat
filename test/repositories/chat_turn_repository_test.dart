import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/models/agent/chat_turn_step.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/repositories/chat_turn_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('ChatTurnRepository', () {
    test('failed task reuses source references without replaying actions',
        () async {
      final storage = DatabaseHelper(databaseName: 'failed_task_review.db');
      final repo = ChatTurnRepository(storage);
      final group = await storage.insertGroup(ChatGroup(title: 'review'));
      final turn = await repo.createTurn(ChatTurn(
          groupId: group, status: ChatTurnStatus.failed, userInput: '整理记录'));
      expect(await repo.continuationDraft(group, turn), isNull);
      var index = 0;
      Future<int> add(String tool, ChatTurnStepStatus status,
              Map<String, dynamic> result) =>
          storage.insertTurnStep(ChatTurnStep(
            turnId: turn,
            stepIndex: index++,
            toolName: tool,
            toolArgsJson: const {'secret': 'private'},
            resultJson: result,
            status: status,
          ));
      await add('Write', ChatTurnStepStatus.completed,
          {'filePath': '/workspaces/notes/report.md', 'content': 'private'});
      await add('create_calendar_event', ChatTurnStepStatus.completed,
          {'launchStatus': 'launched'});
      await add('fetch_webpage', ChatTurnStepStatus.completed,
          {'url': 'https://example.org/record', 'processedContent': 'private'});
      await add('fetch_webpage', ChatTurnStepStatus.completed,
          {'url': 'https://example.org/?token=private'});
      await add('Delete', ChatTurnStepStatus.skipped, {});
      expect(await repo.continuationDraft(group + 1, turn), isNull);
      final draft = (await repo.continuationDraft(group, turn))!;
      expect(draft.text, contains('/workspaces/notes/report.md'));
      expect(draft.text, contains('https://example.org/record'));
      expect(draft.text, contains('未能确认结果的步骤为 create_calendar_event'));
      expect(draft.text, isNot(contains('Delete')));
      expect(draft.text, isNot(contains('private')));
      expect((await repo.getTurn(turn))!.status, ChatTurnStatus.failed);
      await storage.deleteGroup(group);
    });
    test('create and load turn, then update status and counters', () async {
      final storage =
          DatabaseHelper(databaseName: 'chat_turn_repository_test_v8.db');
      final repository = ChatTurnRepository(storage);
      final groupId =
          await storage.insertGroup(ChatGroup(title: 'turn repo group'));

      final turn = ChatTurn(
        groupId: groupId,
        status: ChatTurnStatus.running,
        userInput: '帮我查一下文档',
        goalSummary: '先搜索再回答',
        providerStyle: ChatTurnProviderStyle.openaiChatCompletions,
        modelName: 'gpt-5.4',
        providerStateJson: const {'response_id': 'resp_1'},
      );

      final turnId = await repository.createTurn(turn);
      final created = await repository.getTurn(turnId);

      expect(created, isNotNull);
      expect(created!.status, ChatTurnStatus.running);
      expect(created.iterationCount, 0);
      expect(created.toolCallCount, 0);
      expect(created.goalSummary, '先搜索再回答');
      expect(
        created.providerStyle,
        ChatTurnProviderStyle.openaiChatCompletions,
      );
      expect(created.modelName, 'gpt-5.4');
      expect(created.providerStateJson, containsPair('response_id', 'resp_1'));

      await repository.markAwaitingToolConfirmation(turnId);
      await repository.incrementIterationAndToolCount(turnId);

      final updated = await repository.getTurn(turnId);
      expect(updated, isNotNull);
      expect(updated!.status, ChatTurnStatus.awaitingToolConfirmation);
      expect(updated.iterationCount, 1);
      expect(updated.toolCallCount, 1);

      await storage.deleteGroup(groupId);
    });

    test('can mark turn cancelled', () async {
      final storage = DatabaseHelper(
          databaseName: 'chat_turn_repository_cancel_test_v8.db');
      final repository = ChatTurnRepository(storage);
      final groupId =
          await storage.insertGroup(ChatGroup(title: 'turn repo group'));

      final turn = ChatTurn(
        groupId: groupId,
        status: ChatTurnStatus.awaitingToolConfirmation,
        userInput: '提醒我交周报',
      );

      final turnId = await repository.createTurn(turn);
      await repository.markCancelled(
        turnId,
        stopReason: 'cancelled_by_user',
      );

      final updated = await repository.getTurn(turnId);
      expect(updated, isNotNull);
      expect(updated!.status, ChatTurnStatus.cancelled);
      expect(updated.stopReason, 'cancelled_by_user');

      await storage.deleteGroup(groupId);
    });

    test('can resume awaiting confirmation turn back to running', () async {
      final storage = DatabaseHelper(
          databaseName: 'chat_turn_repository_running_test_v8.db');
      final repository = ChatTurnRepository(storage);
      final groupId =
          await storage.insertGroup(ChatGroup(title: 'turn repo group'));

      final turnId = await repository.createTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.awaitingToolConfirmation,
          userInput: '确认后继续执行',
        ),
      );

      await repository.markRunning(turnId);

      final updated = await repository.getTurn(turnId);
      expect(updated, isNotNull);
      expect(updated!.status, ChatTurnStatus.running);

      await storage.deleteGroup(groupId);
    });

    test('can persist awaiting user interaction turn status', () async {
      final storage = DatabaseHelper(
          databaseName: 'chat_turn_repository_user_interaction_test_v8.db');
      final repository = ChatTurnRepository(storage);
      final groupId =
          await storage.insertGroup(ChatGroup(title: 'turn repo group'));

      final turnId = await repository.createTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.awaitingUserInteraction,
          userInput: '请先回答几个问题',
        ),
      );

      final restored = await repository.getTurn(turnId);

      expect(restored, isNotNull);
      expect(restored!.status, ChatTurnStatus.awaitingUserInteraction);

      await storage.deleteGroup(groupId);
    });

    test('can update runtime provider state for an existing turn', () async {
      final storage = DatabaseHelper(
          databaseName: 'chat_turn_repository_runtime_state_test_v8.db');
      final repository = ChatTurnRepository(storage);
      final groupId =
          await storage.insertGroup(ChatGroup(title: 'turn repo group'));

      final turnId = await repository.createTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.running,
          userInput: '继续执行 tool loop',
        ),
      );

      await repository.updateRuntimeState(
        turnId,
        providerStyle: ChatTurnProviderStyle.openaiResponses,
        modelName: 'gpt-5.4',
        providerStateJson: const {'response_id': 'resp_2'},
      );

      final updated = await repository.getTurn(turnId);
      expect(updated, isNotNull);
      expect(updated!.providerStyle, ChatTurnProviderStyle.openaiResponses);
      expect(updated.modelName, 'gpt-5.4');
      expect(updated.providerStateJson, containsPair('response_id', 'resp_2'));

      await storage.deleteGroup(groupId);
    });
  });
}
