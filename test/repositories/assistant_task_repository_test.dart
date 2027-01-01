import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/models/agent/chat_turn_step.dart';
import 'package:ai_chat/models/assistant_task.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/session/session_runtime_config.dart';
import 'package:ai_chat/repositories/assistant_task_repository.dart';
import 'package:ai_chat/storage/chat_storage.dart';
import 'package:ai_chat/storage/web_chat_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

typedef _Source = ({int turnId, String callId});
const _continueToolName = 'continue_assistant_task';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('SQLite schema upgrades', () {
    late String filename;
    late DatabaseHelper storage;
    late Database db;
    late AssistantTaskRepository repository;

    setUp(() async {
      filename = 'assistant-task-${DateTime.now().microsecondsSinceEpoch}.db';
      storage = DatabaseHelper(databaseName: filename);
      db = await storage.database;
      repository = AssistantTaskRepository(storage);
    });

    tearDown(() async {
      if (db.isOpen) await db.close();
      await databaseFactory
          .deleteDatabase(p.join(await getDatabasesPath(), filename));
    });

    Future<_Source> source(int groupId) async {
      final turnId = await storage.insertTurn(ChatTurn(
        groupId: groupId,
        status: ChatTurnStatus.running,
        userInput: 'Delegate the reading',
      ));
      final stepId = await storage.insertTurnStep(ChatTurnStep(
        turnId: turnId,
        stepIndex: 0,
        toolName: 'delegate_assistant_task',
        toolArgsJson: const {},
        status: ChatTurnStepStatus.running,
      ));
      return (turnId: turnId, callId: '$turnId:$stepId');
    }

    test('upgrades a version 23 database with its existing conversation intact',
        () async {
      final original = await storage.insertGroup(ChatGroup(title: 'Original'));
      await db.execute('DROP TABLE assistant_task_requests');
      await db.execute('DROP TABLE assistant_tasks');
      await db.execute('DROP TABLE assistant_home');
      await db.setVersion(23);
      await db.close();

      storage = DatabaseHelper(databaseName: filename);
      db = await storage.database;
      repository = AssistantTaskRepository(storage);

      expect(await db.getVersion(), DatabaseHelper.schemaVersion);
      expect((await storage.getGroupById(original))?.title, 'Original');
      expect(await repository.findHome(), isNull);
      final homes =
          await Future.wait([repository.openHome(), repository.openHome()]);
      expect(homes.first.id, homes.last.id);
      expect(homes.first.title, '个人助手');
      expect((await repository.findHome())?.id, homes.first.id);
      expect(await storage.getAllGroups(), hasLength(2));
    });

    test('upgrades version 23 when assistant tables already hold queued work',
        () async {
      final home = await repository.openHome();
      final homeId = home.id!;
      final origin = await source(homeId);
      final accepted = await repository.enqueue(
        assistantGroupId: homeId,
        sourceTurnId: origin.turnId,
        callId: origin.callId,
        prompt: 'Read the document',
        title: 'Document notes',
        isActive: () => true,
      );
      final task = accepted.task;

      // Preserve the real assistant tables and rows from the previous build.
      await db.setVersion(23);
      await db.close();
      storage = DatabaseHelper(databaseName: filename);
      db = await storage.database;
      repository = AssistantTaskRepository(storage);

      expect(await db.getVersion(), DatabaseHelper.schemaVersion);
      expect((await repository.findHome())?.id, homeId);
      expect((await storage.getTurn(origin.turnId))?.groupId, homeId);
      final step = (await storage.getTurnSteps(origin.turnId)).single;
      expect('${step.turnId}:${step.id}', origin.callId);
      final recovered = (await repository.listTasks(homeId)).single;
      expect(recovered.id, task.id);
      expect(recovered.groupId, task.groupId);
      expect(await repository.listExecutionGroupIds(homeId), {task.groupId});
      expect((await storage.getGroupById(task.groupId))?.title, task.title);
      expect(recovered.latestRequestId, accepted.requestId);
      expect(recovered.latestPrompt, task.latestPrompt);
      expect(recovered.requestState, AssistantTaskRequestState.queued);
      expect(await storage.getTurnsByGroup(task.groupId), isEmpty);

      final duplicate = await repository.enqueue(
        assistantGroupId: homeId,
        sourceTurnId: origin.turnId,
        callId: origin.callId,
        prompt: 'Read the document',
        title: 'Document notes',
        isActive: () => true,
      );
      expect(duplicate.created, isFalse);
      expect(duplicate.requestId, accepted.requestId);
      expect(await storage.getAllGroups(), hasLength(2));
    });
  });

  for (final web in [false, true]) {
    group(web ? 'Web AssistantTaskRepository' : 'SQLite AssistantTaskRepository',
        () {
      late ChatStorage storage;
      late AssistantTaskRepository repository;

      setUp(() async {
        if (web) {
          SharedPreferences.setMockInitialValues({});
          final webStorage =
              WebChatStorage(await SharedPreferences.getInstance());
          storage = webStorage;
          repository = AssistantTaskRepository.web(webStorage);
        } else {
          final filename =
              'assistant-task-${DateTime.now().microsecondsSinceEpoch}.db';
          final sqlite = DatabaseHelper(databaseName: filename);
          final db = await sqlite.database;
          addTearDown(() async {
            if (db.isOpen) await db.close();
            await databaseFactory
                .deleteDatabase(p.join(await getDatabasesPath(), filename));
          });
          storage = sqlite;
          repository = AssistantTaskRepository(sqlite);
        }
      });

      Future<_Source> source(
        int groupId, {
        String tool = 'delegate_assistant_task',
        ChatTurnStepStatus status = ChatTurnStepStatus.running,
      }) async {
        final turnId = await storage.insertTurn(ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.running,
          userInput: 'Delegate the reading',
        ));
        final stepId = await storage.insertTurnStep(ChatTurnStep(
          turnId: turnId,
          stepIndex: 0,
          toolName: tool,
          toolArgsJson: const {},
          status: status,
        ));
        return (turnId: turnId, callId: '$turnId:$stepId');
      }

      Future<({AssistantTask task, int requestId, bool created})> enqueue(
        int home,
        _Source origin, {
        int? taskId,
        String prompt = 'Read the document',
        SessionRuntimeConfig? runtime,
        bool Function()? active,
      }) =>
          repository.enqueue(
            assistantGroupId: home,
            sourceTurnId: origin.turnId,
            callId: origin.callId,
            prompt: prompt,
            title: taskId == null ? 'Document notes' : null,
            taskId: taskId,
            newTaskRuntime: runtime,
            isActive: active ?? () => true,
          );

      test('concurrent openHome creates exactly one assistant conversation',
          () async {
        expect(await repository.findHome(), isNull);
        final homes =
            await Future.wait([repository.openHome(), repository.openHome()]);
        expect(homes.first.id, homes.last.id);
        expect(homes.first.title, '个人助手');
        expect((await repository.findHome())?.id, homes.first.id);
        expect(await storage.getAllGroups(), hasLength(1));
      });

      test('one source step creates exactly one task and execution conversation',
          () async {
        final home = (await repository.openHome()).id!;
        final origin = await source(home);
        final runtime = SessionRuntimeConfig(
          groupId: home,
          providerId: 'provider',
          modelId: 'model',
          providerStyle: ChatTurnProviderStyle.openaiResponses,
        );
        final runtimeId = await storage.insertSessionRuntimeConfig(runtime);
        final requests = await Future.wait([
          enqueue(home, origin, runtime: runtime.copyWith(id: runtimeId)),
          enqueue(home, origin, runtime: runtime.copyWith(id: runtimeId)),
        ]);
        final first = requests.first;
        expect(requests.where((request) => request.created), hasLength(1));
        expect(requests.last.requestId, first.requestId);
        expect(requests.last.task.groupId, first.task.groupId);
        expect(first.task.groupId, isNot(home));
        expect(
            (await storage.getSessionRuntimeConfigByGroup(first.task.groupId))
                ?.modelId,
            'model');
        expect(
            await repository.listExecutionGroupIds(home), {first.task.groupId});
        expect(await storage.getAllGroups(), hasLength(2));
        await expectLater(
            enqueue(home, origin, prompt: 'Changed'), throwsStateError);
      });

      test(
          'validates the source and rolls back if the owner stops during enqueue',
          () async {
        final home = (await repository.openHome()).id!;
        final other = await storage.insertGroup(ChatGroup(title: 'Other'));
        final unownedSource = await source(other);
        await expectLater(enqueue(home, unownedSource), throwsStateError);
        final wrongTool = await source(home, tool: 'read');
        await expectLater(enqueue(home, wrongTool), throwsStateError);
        final planned = await source(home, status: ChatTurnStepStatus.planned);
        await expectLater(enqueue(home, planned), throwsStateError);
        final valid = await source(home);
        var checksAllowed = 2;
        await expectLater(
          enqueue(home, valid, active: () => checksAllowed-- > 0),
          throwsStateError,
        );
        expect(await repository.listTasks(home), isEmpty);
        expect(await storage.getAllGroups(), hasLength(2));
        expect((await enqueue(home, valid)).created, isTrue);
      });

      test('binds each request only to a turn in its own execution chat',
          () async {
        final home = (await repository.openHome()).id!;
        final original = await enqueue(home, await source(home));
        final requestId = original.requestId;
        final task = original.task;
        final wrongTurn = (await source(home)).turnId;
        await expectLater(
            repository.markDispatched(requestId, turnId: wrongTurn),
            throwsStateError);
        final turn = (await source(task.groupId)).turnId;
        await repository.markDispatched(requestId, turnId: turn);
        await repository.markDispatched(requestId, turnId: turn);
        await repository.markInterrupted(requestId);
        final dispatched =
            await repository.getTask(assistantGroupId: home, taskId: task.id);
        expect(dispatched?.requestState, AssistantTaskRequestState.dispatched);
        expect(dispatched?.latestTurnId, turn);

        final followUp = await enqueue(
            home, await source(home, tool: _continueToolName),
            taskId: task.id, prompt: 'Summarize the notes');
        expect(followUp.requestId, isNot(requestId));
        expect(followUp.task.groupId, task.groupId);
        expect(followUp.task.title, task.title);
        expect(followUp.task.latestPrompt, 'Summarize the notes');
        expect(followUp.task.latestTurnId, isNull);
        await repository.markAbandonedRequestsInterrupted();
        final recovered = (await repository.listTasks(home)).single;
        expect(recovered.requestState, AssistantTaskRequestState.interrupted);
        expect(recovered.latestRequestId, followUp.requestId);
        await expectLater(
            repository.markDispatched(followUp.requestId, turnId: turn),
            throwsStateError);
        expect(
            await repository.getTask(
                assistantGroupId: task.groupId, taskId: task.id),
            isNull);
      });

      test('a deleted execution chat cannot be recreated by retrying the source',
          () async {
        final home = (await repository.openHome()).id!;
        final origin = await source(home);
        final task = (await enqueue(home, origin)).task;
        await storage.deleteGroup(task.groupId);
        expect(await repository.listExecutionGroupIds(home), isEmpty);
        expect(await repository.listTasks(home), isEmpty);
        await expectLater(enqueue(home, origin), throwsStateError);
        await expectLater(
            enqueue(home, await source(home, tool: _continueToolName),
                taskId: task.id),
            throwsStateError);
        expect(await storage.getAllGroups(), hasLength(1));
      });

      test('deleting the assistant home clears home binding and owned tasks',
          () async {
        final home = (await repository.openHome()).id!;
        final origin = await source(home);
        await enqueue(home, origin);
        await storage.deleteGroup(home);
        expect(await repository.findHome(), isNull);
        expect(await repository.listTasks(home), isEmpty);
        expect(await repository.listExecutionGroupIds(home), isEmpty);
      });

      test('batched requests retain separate receipts for one execution turn',
          () async {
        final home = (await repository.openHome()).id!;
        final first = await enqueue(home, await source(home));
        await expectLater(
            enqueue(home, await source(home), taskId: first.task.id),
            throwsStateError);
        final continuing = await source(home, tool: _continueToolName);
        await expectLater(enqueue(home, continuing), throwsStateError);
        final second = await enqueue(home, continuing,
            taskId: first.task.id, prompt: 'Include dates');
        final turn = (await source(first.task.groupId)).turnId;
        await repository.markDispatched(first.requestId, turnId: turn);
        await repository.markDispatched(second.requestId, turnId: turn);
        final task = (await repository.listTasks(home)).single;
        expect(first.requestId, isNot(second.requestId));
        expect(task.latestRequestId, second.requestId);
        expect(task.latestTurnId, turn);
        expect(task.requestState, AssistantTaskRequestState.dispatched);
      });

      test(
          'enqueueRetry creates repeated manual retries without breaking source uniqueness',
          () async {
        final home = (await repository.openHome()).id!;
        final origin = await source(home);
        final first =
            await enqueue(home, origin, prompt: 'Inspect transit fares');
        await expectLater(
          repository.enqueueRetry(
              assistantGroupId: home, taskId: first.task.id),
          throwsStateError,
        );

        await repository.markInterrupted(first.requestId);
        final retry1 = await repository.enqueueRetry(
          assistantGroupId: home,
          taskId: first.task.id,
        );
        expect(retry1.requestId, isNot(first.requestId));
        expect(retry1.task.id, first.task.id);
        expect(retry1.task.groupId, first.task.groupId);
        expect(retry1.task.title, first.task.title);
        expect(retry1.task.latestPrompt, 'Inspect transit fares');
        expect(retry1.task.latestRequestId, retry1.requestId);
        expect(retry1.task.latestTurnId, isNull);
        expect(retry1.task.requestState, AssistantTaskRequestState.queued);

        final turn1 = (await source(first.task.groupId)).turnId;
        await repository.markDispatched(retry1.requestId, turnId: turn1);

        final retry2 = await repository.enqueueRetry(
          assistantGroupId: home,
          taskId: first.task.id,
        );
        expect(retry2.requestId, isNot(retry1.requestId));
        expect(retry2.task.latestPrompt, 'Inspect transit fares');
        expect(retry2.task.latestTurnId, isNull);
        expect(retry2.task.requestState, AssistantTaskRequestState.queued);

        // Original tool step idempotency stays intact after multiple manual retries.
        final replay =
            await enqueue(home, origin, prompt: 'Inspect transit fares');
        expect(replay.created, isFalse);
        expect(replay.requestId, first.requestId);

        // Foreign home or deleted worker chat cannot retry.
        await expectLater(
          repository.enqueueRetry(
            assistantGroupId: first.task.groupId,
            taskId: first.task.id,
          ),
          throwsStateError,
        );
        await storage.deleteGroup(first.task.groupId);
        await expectLater(
          repository.enqueueRetry(
            assistantGroupId: home,
            taskId: first.task.id,
          ),
          throwsStateError,
        );
      });
    });
  }
}
