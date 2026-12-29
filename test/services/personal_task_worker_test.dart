import 'dart:async';

import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/models/agent/model_tool_call.dart';
import 'package:ai_chat/models/agent/model_turn_decision.dart';
import 'package:ai_chat/models/personal_task.dart';
import 'package:ai_chat/models/session/turn_model_binding.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/personal_task_repository.dart';
import 'package:ai_chat/services/agent_run_manager.dart';
import 'package:ai_chat/services/personal_task_worker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../fixtures/personal_task_worker_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late String filename;
  late DatabaseHelper database;
  late PersonalTaskRepository repository;
  late AppSettingsRepository settings;
  late TurnModelBinding binding;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    filename =
        'personal-task-worker-${DateTime.now().microsecondsSinceEpoch}.db';
    database = DatabaseHelper(databaseName: filename);
    repository = PersonalTaskRepository(database);
    settings = await createPersonalTaskFixtureSettings();
    binding = await bindPersonalTaskFixtureModel(settings);
  });

  tearDown(() async {
    await (await database.database).close();
    await databaseFactory
        .deleteDatabase(p.join(await getDatabasesPath(), filename));
  });

  PersonalTaskWorker worker(PersonalTaskFixtureModel model) =>
      PersonalTaskWorker(
        repository: repository,
        settings: settings,
        runs: AgentRunManager(maxConcurrentRuns: 1),
        createModel: (_) => model,
      );

  Future<PersonalTask> plan({DateTime? runAt, DateTime? expiresAt}) {
    final now = DateTime.now();
    return repository.plan(
      title: '交付记录',
      prompt: fixturePersonalTaskPrompt,
      model: binding,
      runAt: runAt ?? now.subtract(const Duration(seconds: 1)),
      expiresAt: expiresAt ?? now.add(const Duration(minutes: 10)),
    );
  }

  test(
      'runs the bound prompt once through the harness and publishes the result',
      () async {
    final task = await plan();
    final started = Completer<void>();
    final response = Completer<ModelTurnDecision>();
    final model = PersonalTaskFixtureModel(respond: () {
      started.complete();
      return response.future;
    });
    final duplicate = PersonalTaskFixtureModel();

    final execution =
        worker(model).execute(task.id, task.revision, retried: false);
    try {
      await started.future.timeout(const Duration(seconds: 5));
      expect(
          (await repository.get(task.id))?.status, PersonalTaskStatus.running);
      expect(
          await worker(duplicate)
              .execute(task.id, task.revision, retried: false),
          'success');
      expect(duplicate.requests, isEmpty);
      expect(
          (await repository.get(task.id))?.status, PersonalTaskStatus.running);
    } finally {
      response.complete(PersonalTaskFixtureModel.terminal);
    }
    expect(await execution, 'success');

    final request = model.requests.single;
    expect(request.inputs, [fixturePersonalTaskPrompt]);
    expect(request.tools, isEmpty);
    expect(request.config.sideRuntimeConfigOverride, isNull);
    expect(request.config.memory, isNull);
    expect(request.config.runtimeConfigOverride?.model, binding.modelId);
    expect(request.config.runtimeConfigOverride?.sessionReasoningEffort,
        binding.reasoningEffort);

    final completed = (await repository.get(task.id))!;
    expect(completed.status, PersonalTaskStatus.completed);
    final group = (await database.getAllGroups()).single;
    expect(group.id, completed.resultGroupId);
    final messages = await database.getMessagesByGroup(group.id!);
    expect(messages.map((message) => message.text),
        [fixturePersonalTaskPrompt, fixturePersonalTaskAnswer]);
  });

  test('early, expired and cancelled wakeups leave the model unused', () async {
    final now = DateTime.now();
    final early = await plan(runAt: now.add(const Duration(minutes: 1)));
    final expired = await plan(
      runAt: now.subtract(const Duration(minutes: 2)),
      expiresAt: now.subtract(const Duration(minutes: 1)),
    );
    final cancelled = await plan();
    expect(await repository.cancel(cancelled.id, cancelled.revision), isTrue);
    final model = PersonalTaskFixtureModel();
    final runner = worker(model);

    expect(await runner.execute(early.id, early.revision, retried: false),
        'retry');
    expect(await runner.execute(expired.id, expired.revision, retried: false),
        'success');
    expect(
        await runner.execute(cancelled.id, cancelled.revision, retried: true),
        'success');
    expect(
        (await repository.get(early.id))?.status, PersonalTaskStatus.planned);
    expect(
        (await repository.get(expired.id))?.status, PersonalTaskStatus.expired);
    expect((await repository.get(cancelled.id))?.status,
        PersonalTaskStatus.cancelled);
    expect(model.requests, isEmpty);
    expect(await database.getAllGroups(), isEmpty);
  });

  test('a system retry settles a previously claimed task without replay',
      () async {
    final task = await plan();
    expect(await repository.claim(task.id, task.revision, DateTime.now()),
        isNotNull);
    final model = PersonalTaskFixtureModel();

    expect(await worker(model).execute(task.id, task.revision, retried: true),
        'success');
    final failed = (await repository.get(task.id))!;
    expect(failed.status, PersonalTaskStatus.failed);
    expect(failed.failureCode, 'work_interrupted');
    expect(model.requests, isEmpty);
    expect(await database.getAllGroups(), isEmpty);
  });

  test('system cancellation interrupts an active harness before publication',
      () async {
    final task = await plan();
    final started = Completer<void>();
    final response = Completer<ModelTurnDecision>();
    final model = PersonalTaskFixtureModel(respond: () {
      started.complete();
      return response.future;
    });
    final runner = worker(model);
    final execution = runner.execute(task.id, task.revision, retried: false);

    try {
      await started.future.timeout(const Duration(seconds: 5));
      runner.stop(task.id, task.revision + 1);
      expect(
          (await repository.get(task.id))?.status, PersonalTaskStatus.running);
      runner.stop(task.id, task.revision);
    } finally {
      response.complete(PersonalTaskFixtureModel.terminal);
    }
    expect(await execution, 'success');
    final failed = (await repository.get(task.id))!;
    expect(failed.status, PersonalTaskStatus.failed);
    expect(failed.failureCode, 'work_interrupted');
    expect(await database.getAllGroups(), isEmpty);
  });

  test('an unadvertised tool call cannot write a result or run a tool',
      () async {
    final task = await plan();
    final model = PersonalTaskFixtureModel(
        respond: () => const ModelTurnDecision(
              toolCalls: [
                ModelToolCall(
                  providerCallId: 'unauthorized-write',
                  toolName: 'Write',
                  arguments: {
                    'file_path': 'worker-sentinel.txt',
                    'content': 'sentinel'
                  },
                  sequence: 0,
                ),
              ],
              assistantMessage: null,
              providerState: {},
              isTerminal: false,
            ));
    expect(await worker(model).execute(task.id, task.revision, retried: false),
        'success');
    expect(model.requests.single.tools, isEmpty);
    final failed = (await repository.get(task.id))!;
    expect(failed.status, PersonalTaskStatus.failed);
    expect(failed.failureCode, 'execution_failed');
    expect(await database.getAllGroups(), isEmpty);
  });

  test('removed bound provider closes the task before the planner runs',
      () async {
    final task = await plan();
    await settings.deleteProvider(binding.providerId);
    final model = PersonalTaskFixtureModel();

    expect(await worker(model).execute(task.id, task.revision, retried: false),
        'success');
    expect(model.requests, isEmpty);
    final failed = (await repository.get(task.id))!;
    expect(failed.status, PersonalTaskStatus.failed);
    expect(failed.failureCode, 'model_unavailable');
    expect(await database.getAllGroups(), isEmpty);
  });
}
