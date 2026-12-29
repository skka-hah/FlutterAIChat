import 'dart:async';

import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/models/personal_task.dart';
import 'package:ai_chat/models/session/turn_model_binding.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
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
  late AppSettingsRepository settings;
  late TurnModelBinding binding;
  late DateTime now;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  Future<void> open() async {
    final database = DatabaseHelper(databaseName: filename);
    db = await database.database;
    repository = PersonalTaskRepository(database);
  }

  setUp(() async {
    now = DateTime.now();
    filename = 'personal-task-service-${now.microsecondsSinceEpoch}.db';
    await open();
    settings = await createPersonalTaskFixtureSettings();
    binding = await bindPersonalTaskFixtureModel(settings);
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(channel, null);
    await db.close();
    await databaseFactory
        .deleteDatabase(p.join(await getDatabasesPath(), filename));
  });

  PersonalTaskService service() =>
      PersonalTaskService(repository: repository, settings: settings);

  Future<PersonalTaskService?> start() => PersonalTaskService.startIfSupported(
        repository: repository,
        settings: settings,
      );

  Future<PersonalTask> plan({int minutes = 0}) {
    final runAt = now.add(Duration(minutes: minutes));
    return repository.plan(
      title: '交付记录',
      prompt: fixturePersonalTaskPrompt,
      model: binding,
      runAt: runAt,
      expiresAt: runAt.add(PersonalTaskService.executionWindow),
    );
  }

  Map<String, int> payload(PersonalTask task) => {
        'id': task.id,
        'revision': task.revision,
        'earliestMs': task.runAt.millisecondsSinceEpoch,
      };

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
      model: binding,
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
      expect(recovered.model.toJson(), binding.toJson());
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
}
