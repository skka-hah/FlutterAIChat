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

  testWidgets('WorkManager publishes an approved task while the app is paused',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(body: Center(child: Text('定时任务后台验收'))),
    ));
    await tester.runAsync(() async {
      await Logger.initialize();
      final database = DatabaseHelper(databaseName: _databaseName);
      final repository = PersonalTaskRepository(database);
      final settings = await createPersonalTaskFixtureSettings();
      final service =
          PersonalTaskService(repository: repository, settings: settings);
      expect(await PersonalTaskService.supported(), isTrue);

      final runAt = DateTime.now().add(const Duration(seconds: 12));
      final task = await service.schedule(
        title: '后台交付记录',
        prompt: fixturePersonalTaskPrompt,
        runAt: runAt,
        model: await bindPersonalTaskFixtureModel(settings),
      );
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

      final groupId = stored.resultGroupId!;
      final turn = (await database.getTurnsByGroup(groupId)).single;
      expect(turn.createdAt.isBefore(task.runAt), isFalse);
      expect(turn.userInput, fixturePersonalTaskPrompt);
      expect(turn.finalResponseText, fixturePersonalTaskAnswer);
      final messages = await database.getMessagesByGroup(groupId);
      expect(messages.map((message) => message.text),
          [fixturePersonalTaskPrompt, fixturePersonalTaskAnswer]);
      final events = await database.getEventsByTurn(turn.id!);
      expect(ChatEvent.firstInputMessageId(events, groupId), messages.first.id);
      expect(events.last.content, fixturePersonalTaskAnswer);
      Logger.trace(_tag, 'PERSONAL_SCHEDULE_PASSED', data: {
        'taskId': task.id,
        'groupId': groupId,
        'startedAt': turn.createdAt.toIso8601String(),
        'lifecycle': WidgetsBinding.instance.lifecycleState?.name,
      });
    });
  }, timeout: const Timeout(Duration(minutes: 3)));
}
