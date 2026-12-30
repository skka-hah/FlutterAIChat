import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/personal_task.dart';
import 'package:ai_chat/repositories/personal_task_repository.dart';
import 'package:ai_chat/services/personal_task_service.dart';
import 'package:ai_chat/services/personal_task_worker.dart';
import 'package:ai_chat/utils/logger.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import '../test/fixtures/personal_task_worker_fixture.dart';

const _databaseName = 'personal_task_android_fixture.db';
const _tag = 'PersonalTaskAndroidTest';
const _fixtureTaskIdFloor = 1 << 50;

Future<void> _reserveFixtureTaskIds(DatabaseHelper database) async {
  // The fixture shares Android's WorkManager namespace with the regular app.
  final db = await database.database;
  await db.transaction((tx) async {
    await tx.rawInsert('''
      INSERT INTO sqlite_sequence(name, seq)
      SELECT 'personal_tasks', ?
      WHERE NOT EXISTS (
        SELECT 1 FROM sqlite_sequence WHERE name = 'personal_tasks'
      )
    ''', [_fixtureTaskIdFloor]);
    await tx.rawUpdate('''
      UPDATE sqlite_sequence SET seq = MAX(seq, ?)
      WHERE name = 'personal_tasks'
    ''', [_fixtureTaskIdFloor]);
  });
}

/// The Standard native worker launches this entrypoint in its own engine.
@pragma('vm:entry-point')
Future<void> personalTaskWorkerMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  await runPersonalTaskWorker(
    database: DatabaseHelper(databaseName: _databaseName),
    settings: await createPersonalTaskFixtureSettings(),
    createModel: (_) => PersonalTaskFixtureModel(),
  );
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
      'WorkManager appends to the original chat while the app is paused',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(body: Center(child: Text('定时任务后台验收'))),
    ));
    await tester.runAsync(() async {
      await Logger.initialize();
      final database = DatabaseHelper(databaseName: _databaseName);
      final repository = PersonalTaskRepository(database);
      final service = PersonalTaskService(repository: repository);
      expect(await PersonalTaskService.supported(), isTrue);
      await _reserveFixtureTaskIds(database);
      final origin = await createPersonalTaskFixtureOrigin(database);

      final runAt = DateTime.now().add(const Duration(seconds: 12));
      final task = await service.schedule(
        title: '后台交付记录',
        prompt: fixturePersonalTaskPrompt,
        runAt: runAt,
        requestId: origin.requestId,
      );
      try {
        expect(task.id, greaterThan(_fixtureTaskIdFloor));
        expect(task.enqueuedAt, isNotNull);
        expect(task.status, PersonalTaskStatus.planned);
        Logger.trace(_tag, 'PERSONAL_SCHEDULE_READY', data: {
          'taskId': task.id,
          'runAt': task.runAt.toIso8601String(),
        });

        final deadline = DateTime.now().add(const Duration(minutes: 2));
        var stored = task;
        while (DateTime.now().isBefore(deadline)) {
          stored = (await repository.get(task.id))!;
          if (stored.status != PersonalTaskStatus.running &&
              stored.status != PersonalTaskStatus.planned) {
            break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 400));
        }
        expect(stored.status, PersonalTaskStatus.completed,
            reason: stored.failureCode);
        expect(WidgetsBinding.instance.lifecycleState,
            anyOf(AppLifecycleState.paused, AppLifecycleState.hidden));

        final groupId = origin.groupId;
        expect(stored.originGroupId, groupId);
        final turn = (await database.getTurn(stored.resultTurnId!))!;
        expect((await database.getTurnsByGroup(groupId)).map((turn) => turn.id),
            unorderedEquals([origin.turnId, turn.id]));
        expect(turn.createdAt.isBefore(task.runAt), isFalse);
        expect(turn.userInput, fixturePersonalTaskPrompt);
        expect(turn.finalResponseText, fixturePersonalTaskAnswer);
        final messages = await database.getMessagesByGroup(groupId);
        expect(messages.map((message) => message.text), [
          fixturePersonalTaskPriorText,
          fixturePersonalTaskPrompt,
          fixturePersonalTaskAnswer,
        ]);
        final events = await database.getEventsByTurn(turn.id!);
        expect(ChatEvent.firstInputMessageId(events, groupId), messages[1].id);
        expect(events.last.content, fixturePersonalTaskAnswer);
        Logger.trace(_tag, 'PERSONAL_SCHEDULE_PASSED', data: {
          'taskId': task.id,
          'groupId': groupId,
          'startedAt': turn.createdAt.toIso8601String(),
          'lifecycle': WidgetsBinding.instance.lifecycleState?.name,
        });
      } finally {
        final pending = await repository.get(task.id);
        if (task.id > _fixtureTaskIdFloor &&
            pending != null &&
            pending.revision == task.revision &&
            pending.status == PersonalTaskStatus.planned) {
          await service.cancel(pending);
        }
      }
    });
  }, timeout: const Timeout(Duration(minutes: 3)));
}
