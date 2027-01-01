import 'dart:async';

import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/models/agent/chat_turn_step.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/personal_task.dart';
import 'package:ai_chat/repositories/personal_task_repository.dart';
import 'package:ai_chat/services/personal_task_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../fixtures/personal_task_worker_fixture.dart';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const channel = MethodChannel('com.skka.ai_chat/personal_tasks');
  late String filename;
  late Database db;
  late PersonalTaskRepository repository;
  late DatabaseHelper database;
  late DateTime now;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  Future<void> open() async {
    database = DatabaseHelper(databaseName: filename);
    db = await database.database;
    repository = PersonalTaskRepository(database);
  }

  setUp(() async {
    now = DateTime.now();
    filename = 'personal-task-service-${now.microsecondsSinceEpoch}.db';
    await open();
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(channel, null);
    await db.close();
    await databaseFactory
        .deleteDatabase(p.join(await getDatabasesPath(), filename));
  });

  PersonalTaskService service() => PersonalTaskService(repository: repository);

  Future<PersonalTaskService?> start() => PersonalTaskService.startIfSupported(
        repository: repository,
      );

  Future<PersonalTask> plan({int minutes = 0}) {
    final runAt = now.add(Duration(minutes: minutes));
    return repository.plan(
      title: '交付记录',
      prompt: fixturePersonalTaskPrompt,
      runAt: runAt,
      expiresAt: runAt.add(PersonalTaskService.executionWindow),
    );
  }

  Map<String, int> payload(PersonalTask task) => {
        'id': task.id,
        'revision': task.revision,
        'earliestMs': task.runAt.millisecondsSinceEpoch,
      };

  Future<({int groupId, int turnId, int stepId, PersonalTask task})> chatPlan(
      DateTime runAt) async {
    final groupId = await database.insertGroup(ChatGroup(title: '任务请求'));
    final turnId = await database.insertTurn(ChatTurn(
      groupId: groupId,
      status: ChatTurnStatus.completed,
      userInput: '请稍后执行这项工作。',
    ));
    final stepId = await database.insertTurnStep(ChatTurnStep(
      turnId: turnId,
      stepIndex: 0,
      toolName: 'create_personal_task',
      toolArgsJson: const {},
      status: ChatTurnStepStatus.completed,
    ));
    final task = await repository.plan(
      title: '交付记录',
      prompt: fixturePersonalTaskPrompt,
      runAt: runAt,
      expiresAt: runAt.add(PersonalTaskService.executionWindow),
      requestId: '$turnId:$stepId',
    );
    return (groupId: groupId, turnId: turnId, stepId: stepId, task: task);
  }

  test('edits the owned task revision and prevents the old job from claiming',
      () async {
    final tasks = service();
    final original = await chatPlan(now.add(const Duration(minutes: 1)));
    final other = await chatPlan(now.add(const Duration(minutes: 2)));
    final edit = PersonalTaskEdit(
      title: '  Updated title  ',
      prompt: '  Full body\n\nSecond paragraph.  ',
      runAt: DateTime.parse('2035-06-04T10:20:00+05:30'),
    );
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'schedule' && calls.length == 1) {
        throw PlatformException(code: 'lost_receipt');
      }
      return null;
    });
    Future<PersonalTask> save({
      int? groupId,
      int? stepId,
      int? revision,
      bool Function()? ownsConversation,
    }) =>
        tasks.editChatTask(
          groupId: groupId ?? original.groupId,
          taskId: original.task.id,
          turnId: original.turnId,
          stepId: stepId ?? original.stepId,
          revision: revision ?? original.task.revision,
          edit: edit,
          ownsConversation: ownsConversation ?? () => true,
        );
    await expectLater(
        save(groupId: other.groupId), throwsA(PersonalTaskEditFailure.stale));
    await expectLater(
        save(stepId: other.stepId), throwsA(PersonalTaskEditFailure.stale));
    var checks = 0;
    await expectLater(save(ownsConversation: () => ++checks == 1),
        throwsA(PersonalTaskEditFailure.stale));
    expect(calls, isEmpty);

    final updated = await save();
    expect(updated.id, original.task.id);
    expect(updated.revision, original.task.revision + 1);
    expect(updated.title, 'Updated title');
    expect(updated.prompt, edit.prompt);
    expect(updated.runAt.toUtc(), DateTime.utc(2035, 6, 4, 4, 50));
    expect(updated.model, isNull);
    expect(updated.enqueuedAt, isNull);
    expect(calls.map((call) => call.method),
        ['schedule', 'cancel', 'ensureWatchdog']);
    expect(calls.first.arguments, payload(updated));
    expect(calls[1].arguments, {
      'id': original.task.id,
      'revision': original.task.revision,
    });

    await expectLater(save(), throwsA(PersonalTaskEditFailure.stale));
    expect(
      await repository.claim(
          updated.id, original.task.revision, original.task.runAt),
      isNull,
    );
    await tasks.load();
    final scheduleCalls =
        calls.where((call) => call.method == 'schedule').toList();
    expect(scheduleCalls.last.arguments, payload(updated));
    final visible = await tasks.loadChatTask(
      groupId: original.groupId,
      taskId: updated.id,
      turnId: original.turnId,
      stepId: original.stepId,
    );
    expect(visible!.enqueuedAt, isNotNull);
    expect(
        (await repository.get(other.task.id))!.revision, other.task.revision);
  });

  test(
      'a due plan can retain its window, but an expired plan requires a new date',
      () async {
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    final tasks = service();
    final due = await chatPlan(now.subtract(const Duration(minutes: 10)));
    final expired = await chatPlan(now.subtract(const Duration(minutes: 31)));
    Future<PersonalTask> editPlan(
            ({int groupId, int turnId, int stepId, PersonalTask task}) source,
            DateTime newTime) =>
        tasks.editChatTask(
          groupId: source.groupId,
          taskId: source.task.id,
          turnId: source.turnId,
          stepId: source.stepId,
          revision: source.task.revision,
          edit: PersonalTaskEdit(
            title: 'Updated title',
            prompt: fixturePersonalTaskPrompt,
            runAt: newTime,
          ),
          ownsConversation: () => true,
        );
    final revisedDue = await editPlan(due, due.task.runAt);
    expect(revisedDue.expiresAt, due.task.expiresAt);
    expect(revisedDue.model, isNull);
    await expectLater(editPlan(expired, expired.task.runAt),
        throwsA(PersonalTaskEditFailure.expired));
    await expectLater(
        editPlan(expired, now.subtract(const Duration(minutes: 1))),
        throwsA(PersonalTaskEditFailure.invalidTime));

    final moved = await editPlan(expired, now.add(const Duration(hours: 1)));
    expect(moved.status, PersonalTaskStatus.planned);
    final claimed =
        await repository.claim(moved.id, moved.revision, moved.runAt);
    expect(claimed!.status, PersonalTaskStatus.running);
    await expectLater(
      editPlan(
        (
          task: claimed,
          groupId: expired.groupId,
          turnId: expired.turnId,
          stepId: expired.stepId
        ),
        moved.runAt.add(const Duration(hours: 1)),
      ),
      throwsA(PersonalTaskEditFailure.stale),
    );
  });

  test(
      'cold start recovers both sides of a lost WorkManager acknowledgement '
      'without opening the task page or waiting for the host', () async {
    final calls = <Object?>[];
    final submitted = Completer<void>();
    final release = Completer<void>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'supported') return true;
      if (call.method != 'schedule') throw MissingPluginException();
      calls.add(call.arguments);
      if (calls.length == 3) {
        submitted.complete();
        await release.future;
      }
      return null; // PersonalTaskScheduling acknowledges with success(null).
    });

    // The host accepted this job, but persistence of its reply was interrupted.
    await db.execute('''
      CREATE TEMP TRIGGER lose_receipt BEFORE UPDATE OF enqueued_at ON personal_tasks
      BEGIN SELECT RAISE(ABORT, 'interrupted'); END
    ''');
    final accepted = await service().schedule(
      title: '交付记录',
      prompt: fixturePersonalTaskPrompt,
      runAt: now.subtract(const Duration(minutes: 1)),
      requestId: 'turn:2:step:19',
    );
    expect(accepted.enqueuedAt, isNull);
    expect(calls, [payload(accepted)]);
    // This plan committed, but the process stopped before calling the host.
    final unsent = await plan(minutes: 15);
    await db.close();
    await open();

    try {
      expect(await start().timeout(const Duration(seconds: 3)), isNotNull);
      await submitted.future.timeout(const Duration(seconds: 3));
      final recovered = (await repository.get(accepted.id))!;
      expect(recovered.enqueuedAt, isNotNull);
      expect(recovered.status, PersonalTaskStatus.planned);
      expect(recovered.expiresAt, accepted.expiresAt);
      expect(recovered.model, isNull);
      expect(calls, [payload(accepted), payload(accepted), payload(unsent)]);

      // The separately constructed settings service joins the in-flight job.
      final loading = service().load();
      expect(
          await repository.pendingSchedules(), [(unsent.id, unsent.revision)]);
      release.complete();
      final tasks = await loading;
      expect(tasks, hasLength(2));
      expect(tasks.last.enqueuedAt, isNotNull);
      expect(tasks.last.expiresAt, unsent.expiresAt);
      await service().load();
      expect(calls, hasLength(3));
    } finally {
      if (!release.isCompleted) release.complete();
    }
  });

  test('no recovery on unsupported or temporarily unavailable hosts', () async {
    final task = await plan();
    expect(await start(), isNull);
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      throw PlatformException(code: 'personal_task_scheduler_unavailable');
    });
    expect(await start(), isNull);
    expect(calls, ['supported']);
    expect((await repository.get(task.id))!.enqueuedAt, isNull);
  });

  test('rechecks eligibility after each host wait and ignores a late reply',
      () async {
    final elapsed = await plan(minutes: -31);
    final acknowledged = await plan();
    await repository.markEnqueued(acknowledged.id, acknowledged.revision, now);
    final first = await plan();
    final cancelled = await plan();
    final claimed = await plan();
    final changed = await plan();
    final late = await plan();
    final calls = <Object?>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'schedule') return null;
      calls.add(call.arguments);
      if (calls.length == 1) {
        await repository.cancel(first.id, first.revision);
        await repository.cancel(cancelled.id, cancelled.revision);
        await repository.claim(claimed.id, claimed.revision, now);
        await db.update('personal_tasks', {'revision': changed.revision + 1},
            where: 'id = ?', whereArgs: [changed.id]);
        await db.update(
            'personal_tasks',
            {
              'run_at': elapsed.runAt.millisecondsSinceEpoch,
              'expires_at': now.millisecondsSinceEpoch,
            },
            where: 'id = ?',
            whereArgs: [late.id]);
      }
      return null;
    });

    await service().load();
    expect(calls, [payload(first)]);
    for (final task in [first, cancelled, claimed, changed, late, elapsed]) {
      expect((await repository.get(task.id))!.enqueuedAt, isNull);
    }
    expect(
        (await repository.get(first.id))!.status, PersonalTaskStatus.cancelled);
    expect(
        (await repository.get(claimed.id))!.status, PersonalTaskStatus.running);
    expect((await repository.get(late.id))!.status, PersonalTaskStatus.expired);
    expect(await repository.pendingSchedules(),
        [(changed.id, changed.revision + 1)]);
  });

  test('a failed submission leaves the next plan and later retry usable',
      () async {
    final first = await plan();
    final second = await plan();
    final calls = <Object?>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'schedule') return null;
      calls.add(call.arguments);
      if (calls.length == 1) {
        throw PlatformException(code: 'personal_task_schedule_failed');
      }
      return null;
    });

    final tasks = await service().load();
    expect(tasks.first.enqueuedAt, isNull);
    expect(tasks.last.enqueuedAt, isNotNull);
    expect((await service().load()).first.enqueuedAt, isNotNull);
    expect(calls, [payload(first), payload(second), payload(first)]);
  });

  test('schedules recurring plans, updates recurrence on edit, and recovers expired recurring tasks',
      () async {
    final calls = <Object?>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'schedule') calls.add(call.arguments);
      return null;
    });

    final created = await service().schedule(
      title: '每日早报',
      prompt: fixturePersonalTaskPrompt,
      runAt: now.add(const Duration(minutes: 10)),
      recurrence: PersonalTaskRecurrence.daily,
    );
    expect(created.recurrence, PersonalTaskRecurrence.daily);
    expect(
      created.expiresAt.difference(created.runAt),
      PersonalTaskService.recurringExecutionWindow,
    );
    expect(created.enqueuedAt, isNotNull);

    final chat = await chatPlan(now.add(const Duration(minutes: 5)));
    final revised = await service().editChatTask(
      groupId: chat.groupId,
      taskId: chat.task.id,
      turnId: chat.turnId,
      stepId: chat.stepId,
      revision: chat.task.revision,
      edit: PersonalTaskEdit(
        title: chat.task.title,
        prompt: chat.task.prompt,
        runAt: chat.task.runAt,
        recurrence: PersonalTaskRecurrence.weekdays,
      ),
      ownsConversation: () => true,
    );
    expect(revised.recurrence, PersonalTaskRecurrence.weekdays);
    expect(revised.revision, chat.task.revision + 1);

    // Simulate a recurring task whose window expired 3 days ago while offline.
    final missedRunAt = now.subtract(const Duration(days: 3, hours: 1));
    final missed = await repository.plan(
      title: '离线错过的日报',
      prompt: fixturePersonalTaskPrompt,
      runAt: missedRunAt,
      expiresAt: missedRunAt.add(PersonalTaskService.recurringExecutionWindow),
      recurrence: PersonalTaskRecurrence.daily,
    );
    calls.clear();
    final loaded = await service().load();
    final advanced = loaded.firstWhere((item) => item.id == missed.id);
    expect(advanced.revision, missed.revision + 1);
    expect(advanced.status, PersonalTaskStatus.planned);
    expect(advanced.missedLastWindow, isTrue);
    expect(advanced.canCatchUpNow, isTrue);
    expect(advanced.runAt.isAfter(now), isTrue);
    expect(advanced.enqueuedAt, isNotNull);
    expect(calls, [payload(advanced)]);
  });

  test(
      'syncs watchdog lifecycle, re-asserts due tasks on reconcile, and runs explicit catch-up without disturbing cadence',
      () async {
    final methods = <String>[];
    final scheduledPayloads = <Object?>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      methods.add(call.method);
      if (call.method == 'schedule') scheduledPayloads.add(call.arguments);
      return null;
    });

    final dueAt = now.subtract(const Duration(minutes: 5));
    final daily = await service().schedule(
      title: '每日市场简报',
      prompt: fixturePersonalTaskPrompt,
      runAt: dueAt,
      recurrence: PersonalTaskRecurrence.daily,
    );
    expect(methods, ['schedule', 'ensureWatchdog']);
    expect(
      daily.expiresAt.difference(daily.runAt),
      PersonalTaskService.recurringExecutionWindow,
    );

    // Reconcile with reassertDue re-submits an already-enqueued due plan safely.
    scheduledPayloads.clear();
    methods.clear();
    await service().recoverPendingSchedules(reassertDue: true);
    expect(scheduledPayloads, [payload(daily)]);
    expect(methods, ['schedule', 'ensureWatchdog']);

    // Expire and advance so the recurring task records window_missed.
    final missedAt = now.subtract(const Duration(hours: 5));
    final missed = await repository.plan(
      title: '晨间简报',
      prompt: fixturePersonalTaskPrompt,
      runAt: missedAt,
      expiresAt: missedAt.add(PersonalTaskService.recurringExecutionWindow),
      recurrence: PersonalTaskRecurrence.daily,
    );
    await service().recoverPendingSchedules();
    final afterMiss = (await repository.get(missed.id))!;
    expect(afterMiss.missedLastWindow, isTrue);

    // Explicit catch-up creates a one-shot run and clears the missed notice
    // without modifying tomorrow's scheduled revision or runAt.
    final catchUp = await service().runCatchUpNow(afterMiss);
    expect(catchUp.id, isNot(afterMiss.id));
    expect(catchUp.title, '晨间简报（补跑）');
    expect(catchUp.recurrence, PersonalTaskRecurrence.once);
    final cleared = (await repository.get(afterMiss.id))!;
    expect(cleared.revision, afterMiss.revision);
    expect(cleared.runAt, afterMiss.runAt);
    expect(cleared.failureCode, isNull);

    // Cancelling all active plans tears down the periodic watchdog.
    methods.clear();
    await service().cancel(daily);
    await service().cancel(cleared);
    await service().cancel(catchUp);
    expect(methods.last, 'cancelWatchdog');
  });

  test(
      'runCatchUpNow preserves chat origin for chat-originated tasks and rejects deleted origins',
      () async {
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    final tasks = service();
    final expiredAt = now.subtract(const Duration(minutes: 40));
    final origin = await chatPlan(expiredAt);
    final expired = (await repository.list(now: now))
        .firstWhere((item) => item.id == origin.task.id);
    expect(expired.fromChat, isTrue);
    expect(expired.originGroupId, origin.groupId);
    expect(expired.canCatchUpNow, isTrue);

    final catchUp = await tasks.runCatchUpNow(expired);
    expect(catchUp.id, isNot(expired.id));
    expect(catchUp.fromChat, isTrue);
    expect(catchUp.originGroupId, origin.groupId);
    expect(catchUp.model, isNull);
    expect(catchUp.recurrence, PersonalTaskRecurrence.once);

    // Original chat card lookup still resolves only the original plan.
    final chatOwned = await tasks.loadChatTask(
      groupId: origin.groupId,
      taskId: expired.id,
      turnId: origin.turnId,
      stepId: origin.stepId,
    );
    expect(chatOwned?.id, expired.id);

    // Deleting the origin chat prevents creating an orphaned catch-up run.
    await database.deleteGroup(origin.groupId);
    final orphaned = (await repository.get(expired.id))!;
    expect(orphaned.fromChat, isTrue);
    expect(orphaned.originGroupId, isNull);
    await expectLater(tasks.runCatchUpNow(orphaned), throwsStateError);
  });
}
