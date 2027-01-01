import 'dart:async';

import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/models/agent/model_tool_call.dart';
import 'package:ai_chat/models/agent/model_turn_decision.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/llm/api_protocol_resolver.dart';
import 'package:ai_chat/models/llm/llm_provider_config.dart';
import 'package:ai_chat/models/llm/llm_provider_model.dart';
import 'package:ai_chat/models/personal_task.dart';
import 'package:ai_chat/models/session/turn_model_binding.dart';
import 'package:ai_chat/providers/chat_collection_providers.dart';
import 'package:ai_chat/providers/chat_dependency_providers.dart';
import 'package:ai_chat/providers/chat_reading_position_providers.dart';
import 'package:ai_chat/providers/personal_task_chat_delivery_provider.dart';
import 'package:ai_chat/providers/task_notifications.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/personal_task_repository.dart';
import 'package:ai_chat/services/agent_run_manager.dart';
import 'package:ai_chat/services/personal_task_service.dart';
import 'package:ai_chat/services/personal_task_worker.dart';
import 'package:ai_chat/services/session_runtime_marker_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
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

  const expectedReadOnlyTools = [
    'web_search',
    'fetch_webpage',
    'list_calendar_events',
  ];

  PersonalTaskWorker worker(PersonalTaskFixtureModel model,
          {AgentRunManager? runs}) =>
      PersonalTaskWorker(
        repository: repository,
        settings: settings,
        runs: runs ?? AgentRunManager(maxConcurrentRuns: 1),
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

  Future<PersonalTask> planFromChat(String requestId) {
    final now = DateTime.now();
    return repository.plan(
      title: '交付记录',
      prompt: fixturePersonalTaskPrompt,
      runAt: now.subtract(const Duration(seconds: 1)),
      expiresAt: now.add(const Duration(minutes: 10)),
      requestId: requestId,
    );
  }

  test('uses the current conversation model and adds one result to its history',
      () async {
    final origin = await createPersonalTaskFixtureOrigin(database);
    final task = await planFromChat(origin.requestId);
    final runtime =
        (await database.getSessionRuntimeConfigByGroup(origin.groupId))!;
    const currentProvider = 'fixture-provider-picked-after-scheduling';
    const currentModel = 'fixture-model-picked-after-scheduling';
    await settings.saveProvider(const LlmProviderConfig(
      id: currentProvider,
      name: 'Current chat provider',
      apiKey: 'fixture-current',
      baseUrl: 'https://current-fixture.invalid/v1/responses',
      apiStyle: ApiStyle.responses,
      models: [LlmProviderModel(id: currentModel, name: 'Current chat model')],
    ));
    await database.updateSessionRuntimeConfig(runtime.copyWith(
      providerId: currentProvider,
      modelId: currentModel,
      reasoningEffort: 'high',
    ));
    final started = Completer<void>();
    final answer = Completer<ModelTurnDecision>();
    final model = PersonalTaskFixtureModel(respond: () {
      started.complete();
      return answer.future;
    });
    final runs = AgentRunManager(maxConcurrentRuns: 2);
    final runner = worker(model, runs: runs);
    final execution = runner.execute(task.id, task.revision, retried: false);
    try {
      await started.future.timeout(const Duration(seconds: 5));
      final reservation = runs.mainTurnForGroup(origin.groupId);
      expect(reservation?.phase, AgentRunPhase.running);
      expect(reservation?.turnId, isNull);
      expect(await database.getTurnsByGroup(origin.groupId), hasLength(1));
      final duplicate = PersonalTaskFixtureModel();
      expect(
          await worker(duplicate)
              .execute(task.id, task.revision, retried: false),
          'success');
      expect(duplicate.requests, isEmpty);
    } finally {
      answer.complete(PersonalTaskFixtureModel.terminal);
    }
    expect(await execution, 'success');
    expect(runs.mainTurnForGroup(origin.groupId), isNull);
    expect(
        await runner.execute(task.id, task.revision, retried: true), 'success');

    final request = model.requests.single;
    expect(request.inputs, [fixturePersonalTaskPrompt]);
    expect(request.tools, unorderedEquals(expectedReadOnlyTools));
    expect(request.config.runtimeConfigOverride?.model, currentModel);
    expect(
        request.config.runtimeConfigOverride?.sessionReasoningEffort, 'high');
    final saved = (await repository.get(task.id))!;
    expect(saved.model, isNull);
    expect(saved.status, PersonalTaskStatus.completed);
    expect(saved.originGroupId, origin.groupId);
    expect(saved.resultTurnId, isNot(origin.turnId));
    expect(await database.getAllGroups(), hasLength(1));
    final turn = (await database.getTurn(saved.resultTurnId!))!;
    expect(turn.groupId, origin.groupId);
    expect(turn.modelName, currentModel);
    final runtimeContext =
        turn.providerStateJson![SessionRuntimeMarkerService.runtimeContextKey]
            as Map;
    final usedModel = (runtimeContext[TurnModelBinding.key] as Map)['primary'];
    expect(TurnModelBinding.fromJson(usedModel)?.modelId, currentModel);
    expect(TurnModelBinding.fromJson(usedModel)?.providerId, currentProvider);
    final messages = await database.getMessagesByGroup(origin.groupId);
    expect(messages.map((message) => message.text), [
      fixturePersonalTaskPriorText,
      fixturePersonalTaskPrompt,
      fixturePersonalTaskAnswer,
    ]);
    final events = await database.getEventsByTurn(turn.id!);
    expect(
        ChatEvent.firstInputMessageId(events, origin.groupId), messages[1].id);

    final preferences = await SharedPreferences.getInstance();
    ProviderContainer createInbox() {
      final container = ProviderContainer(overrides: [
        sharedPreferencesProvider.overrideWithValue(preferences),
        databaseProvider.overrideWithValue(database),
        personalTaskChatServiceProvider
            .overrideWithValue(PersonalTaskService(repository: repository)),
      ]);
      addTearDown(container.dispose);
      return container;
    }

    final expired = await repository.recentChatResults(
      afterTurnId: null,
      initialCutoff: DateTime.now().add(const Duration(days: 2)),
    );
    expect(expired.results, isEmpty);
    expect(expired.throughTurnId, turn.id);

    final afterColdTask = createInbox();
    final delivery = afterColdTask.read(personalTaskChatDeliveryProvider);
    await delivery.restoreRecentResults();
    expect(
        afterColdTask.read(messagesForGroupProvider(origin.groupId)), isEmpty);
    final notice = afterColdTask.read(inAppTaskNoticesProvider).single;
    expect(notice.groupId, origin.groupId);
    expect(notice.turnId, turn.id);
    expect(notice.messageId, messages.last.id);
    expect(notice.kind, InAppTaskNoticeKind.personalTaskCompleted);
    expect(notice.isRead, isFalse);
    expect(
        afterColdTask.read(unreadConversationResultIdProvider(origin.groupId)),
        messages.last.id);
    await delivery.publish(groupId: origin.groupId, turnId: turn.id!);
    expect(afterColdTask.read(inAppTaskNoticesProvider), [notice]);
    afterColdTask
        .read(inAppTaskNoticesProvider.notifier)
        .markResultRead(origin.groupId, messages.last.id!);
    await Future<void>.delayed(Duration.zero);
    await preferences.reload();

    final restarted = createInbox();
    expect(
        restarted
            .read(inAppTaskNoticesProvider.notifier)
            .personalTaskRecoveryTurnId,
        turn.id);
    await restarted
        .read(personalTaskChatDeliveryProvider)
        .restoreRecentResults();
    expect(restarted.read(inAppTaskNoticesProvider), isEmpty);
  });

  test('an already occupied origin defers without claiming the task', () async {
    final origin = await createPersonalTaskFixtureOrigin(database);
    final task = await planFromChat(origin.requestId);
    final runs = AgentRunManager(maxConcurrentRuns: 2)
      ..restoreSuspendedTurn(groupId: origin.groupId, turnId: origin.turnId);
    final model = PersonalTaskFixtureModel();
    expect(
        await worker(model, runs: runs)
            .execute(task.id, task.revision, retried: false),
        'retry');
    expect(model.requests, isEmpty);
    expect((await repository.get(task.id))?.status, PersonalTaskStatus.planned);

    await database.insertTurn(ChatTurn(
      groupId: origin.groupId,
      status: ChatTurnStatus.running,
      userInput: 'Another engine owns this conversation',
    ));
    expect(await worker(model).execute(task.id, task.revision, retried: true),
        'retry');
    expect(model.requests, isEmpty);
    expect((await repository.get(task.id))?.status, PersonalTaskStatus.planned);
  });

  test('a deleted origin settles the task without model use or a new group',
      () async {
    final origin = await createPersonalTaskFixtureOrigin(database);
    final task = await planFromChat(origin.requestId);
    await database.deleteGroup(origin.groupId);
    final model = PersonalTaskFixtureModel();
    expect(await worker(model).execute(task.id, task.revision, retried: false),
        'success');
    final stored = (await repository.get(task.id))!;
    expect(stored.status, PersonalTaskStatus.failed);
    expect(stored.failureCode, 'session_unavailable');
    expect(await database.getAllGroups(), isEmpty);
    expect(model.requests, isEmpty);
  });

  test('an origin with no saved model cannot use the global default', () async {
    final origin =
        await createPersonalTaskFixtureOrigin(database, withRuntime: false);
    final task = await planFromChat(origin.requestId);
    final model = PersonalTaskFixtureModel();
    expect(await worker(model).execute(task.id, task.revision, retried: false),
        'success');
    final stored = (await repository.get(task.id))!;
    expect(stored.status, PersonalTaskStatus.failed);
    expect(stored.failureCode, 'model_unavailable');
    expect(model.requests, isEmpty);
    expect(await database.getTurnsByGroup(origin.groupId), hasLength(1));
  });

  test('a standalone task without a model uses the current default', () async {
    final now = DateTime.now();
    final task = await repository.plan(
      title: '交付记录',
      prompt: fixturePersonalTaskPrompt,
      runAt: now.subtract(const Duration(seconds: 1)),
      expiresAt: now.add(const Duration(minutes: 10)),
    );
    final model = PersonalTaskFixtureModel();
    expect(await worker(model).execute(task.id, task.revision, retried: false),
        'success');
    final stored = (await repository.get(task.id))!;
    expect(stored.status, PersonalTaskStatus.completed);
    expect(stored.originGroupId, isNull);
    expect(stored.resultGroupId, isNotNull);
    expect(model.requests.single.config.runtimeConfigOverride?.model,
        binding.modelId);
  });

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
    expect(request.tools, unorderedEquals(expectedReadOnlyTools));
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
    final origin = await createPersonalTaskFixtureOrigin(database);
    final task = await planFromChat(origin.requestId);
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
    expect(await database.getAllGroups(), hasLength(1));
    expect(await database.getTurnsByGroup(origin.groupId), hasLength(1));
    expect(await database.getMessagesByGroup(origin.groupId), hasLength(1));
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
    expect(model.requests, isNotEmpty);
    for (final request in model.requests) {
      expect(request.tools, unorderedEquals(expectedReadOnlyTools));
      expect(request.tools, isNot(contains('Write')));
      expect(request.tools, isNot(contains('Delete')));
      expect(request.tools, isNot(contains('AskUserQuestion')));
    }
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

  test('cold worker reconcile mode heals pending and due schedules without running a model',
      () async {
    final messenger =
        TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
    const workerChannel = MethodChannel('com.skka.ai_chat/personal_task_worker');
    const schedulingChannel = PersonalTaskService.platformChannel;
    final scheduledCalls = <Map<Object?, Object?>>[];
    final watchdogCalls = <String>[];
    String? finishedStatus;
    messenger.setMockMethodCallHandler(workerChannel, (call) async {
      if (call.method == 'takeWork') return {'mode': 'reconcile'};
      if (call.method == 'finishWork') {
        finishedStatus = (call.arguments as Map)['status'] as String?;
        return null;
      }
      return null;
    });
    messenger.setMockMethodCallHandler(schedulingChannel, (call) async {
      if (call.method == 'schedule') {
        scheduledCalls.add(call.arguments as Map<Object?, Object?>);
      } else if (call.method == 'ensureWatchdog' ||
          call.method == 'cancelWatchdog') {
        watchdogCalls.add(call.method);
      }
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(workerChannel, null);
      messenger.setMockMethodCallHandler(schedulingChannel, null);
    });

    final now = DateTime.now();
    final missedAt = now.subtract(const Duration(hours: 5));
    final recurring = await repository.plan(
      title: '每日定时简报',
      prompt: fixturePersonalTaskPrompt,
      model: binding,
      runAt: missedAt,
      expiresAt: missedAt.add(PersonalTaskService.recurringExecutionWindow),
      recurrence: PersonalTaskRecurrence.daily,
    );

    final model = PersonalTaskFixtureModel();
    await runPersonalTaskWorker(
      database: database,
      settings: settings,
      createModel: (_) => model,
    );

    expect(finishedStatus, 'success');
    expect(model.requests, isEmpty);
    final healed = (await repository.get(recurring.id))!;
    expect(healed.revision, recurring.revision + 1);
    expect(healed.missedLastWindow, isTrue);
    expect(healed.enqueuedAt, isNotNull);
    expect(scheduledCalls, hasLength(1));
    expect(watchdogCalls, ['ensureWatchdog']);
  });

  test(
      'failed recurring worker run does not re-publish stale resultTurnId from an earlier success',
      () async {
    final messenger =
        TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
    const schedulingChannel = PersonalTaskService.platformChannel;
    final origin = await createPersonalTaskFixtureOrigin(database);
    final now = DateTime.now();
    final recurring = await repository.plan(
      title: '每日推送',
      prompt: fixturePersonalTaskPrompt,
      runAt: now.subtract(const Duration(minutes: 1)),
      expiresAt: now.add(const Duration(hours: 2)),
      recurrence: PersonalTaskRecurrence.daily,
      requestId: origin.requestId,
    );

    final finishedEvents = <({int groupId, int? resultTurnId})>[];
    var failNext = false;
    messenger.setMockMethodCallHandler(schedulingChannel, (call) async {
      if (call.method == 'registerWorkerHost') return null;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(schedulingChannel, null));

    await registerPersonalTaskWorkerHost(
      settings: settings,
      runs: AgentRunManager(maxConcurrentRuns: 1),
      database: database,
      createModel: (_) => PersonalTaskFixtureModel(
        respond: () => failNext
            ? const ModelTurnDecision(
                toolCalls: [],
                assistantMessage: null,
                diagnosticCode: 'planner_request_failed',
                providerState: {},
                isTerminal: true,
              )
            : PersonalTaskFixtureModel.terminal,
      ),
      onFinished: (groupId, resultTurnId) async {
        finishedEvents.add((groupId: groupId, resultTurnId: resultTurnId));
      },
    );

    Future<Object?> invokeHost(String method, Object? args) async {
      const codec = StandardMethodCodec();
      final completer = Completer<ByteData?>();
      await messenger.handlePlatformMessage(
        schedulingChannel.name,
        codec.encodeMethodCall(MethodCall(method, args)),
        completer.complete,
      );
      final reply = await completer.future;
      return reply == null ? null : codec.decodeEnvelope(reply);
    }

    // Revision 1 succeeds and publishes its new resultTurnId.
    expect(
      await invokeHost('executeScheduled', {
        'id': recurring.id,
        'revision': recurring.revision,
        'retried': false,
      }),
      'success',
    );
    final afterFirst = (await repository.get(recurring.id))!;
    expect(afterFirst.revision, recurring.revision + 1);
    expect(afterFirst.resultTurnId, isNotNull);
    expect(finishedEvents, hasLength(1));
    expect(finishedEvents.single.groupId, origin.groupId);
    expect(finishedEvents.single.resultTurnId, afterFirst.resultTurnId);

    // Move revision 2 into the current window, then fail execution.
    final db = await database.database;
    await db.update(
      'personal_tasks',
      {
        'run_at': now.subtract(const Duration(seconds: 5)).millisecondsSinceEpoch,
        'expires_at': now.add(const Duration(hours: 2)).millisecondsSinceEpoch,
      },
      where: 'id = ?',
      whereArgs: [recurring.id],
    );
    failNext = true;
    expect(
      await invokeHost('executeScheduled', {
        'id': recurring.id,
        'revision': afterFirst.revision,
        'retried': false,
      }),
      'success',
    );

    final afterSecond = (await repository.get(recurring.id))!;
    expect(afterSecond.revision, afterFirst.revision + 1);
    expect(afterSecond.failureCode, isNotNull);
    expect(finishedEvents, hasLength(2));
    expect(finishedEvents.last.groupId, origin.groupId);
    expect(finishedEvents.last.resultTurnId, isNull);
  });
}
