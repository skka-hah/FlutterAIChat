import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/models/agent/model_tool_call.dart';
import 'package:ai_chat/models/agent/model_turn_decision.dart';
import 'package:ai_chat/models/personal_task.dart';
import 'package:ai_chat/models/session/turn_model_binding.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/personal_task_repository.dart';
import 'package:ai_chat/services/agent_run_manager.dart';
import 'package:ai_chat/services/calendar/calendar_reader_service.dart';
import 'package:ai_chat/services/personal_task_worker.dart';
import 'package:ai_chat/services/tool_executor.dart';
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
        'personal-task-worker-tools-${DateTime.now().microsecondsSinceEpoch}.db';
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

  PersonalTaskWorker worker(
    PersonalTaskFixtureModel model, {
    WebSearcher? webSearcher,
    WebpageFetcher? webpageFetcher,
    CalendarEventsReader? calendarEventsReader,
    DateTime Function()? nowProvider,
  }) =>
      PersonalTaskWorker(
        repository: repository,
        settings: settings,
        runs: AgentRunManager(maxConcurrentRuns: 1),
        createModel: (_) => model,
        webSearcher: webSearcher,
        webpageFetcher: webpageFetcher,
        calendarEventsReader: calendarEventsReader,
        nowProvider: nowProvider,
      );

  Future<PersonalTask> plan() {
    final now = DateTime.now();
    return repository.plan(
      title: '每日早报',
      prompt: fixturePersonalTaskPrompt,
      model: binding,
      runAt: now.subtract(const Duration(seconds: 1)),
      expiresAt: now.add(const Duration(minutes: 10)),
    );
  }

  test(
      'executes read-only web search, webpage fetch, and calendar tools via harness',
      () async {
    final task = await plan();
    final searchedQueries = <String>[];
    final fetchedUrls = <String>[];
    var calendarCalls = 0;
    var step = 0;
    final model = PersonalTaskFixtureModel(respond: () {
      step++;
      if (step == 1) {
        return const ModelTurnDecision(
          toolCalls: [
            ModelToolCall(
              providerCallId: 'call_calendar',
              toolName: 'list_calendar_events',
              arguments: {'startAt': '2030-01-01', 'endAt': '2030-01-02'},
              sequence: 0,
            ),
            ModelToolCall(
              providerCallId: 'call_search',
              toolName: 'web_search',
              arguments: {'query': 'Flutter release news'},
              sequence: 1,
            ),
          ],
          assistantMessage: null,
          providerState: {},
          isTerminal: false,
        );
      }
      if (step == 2) {
        return const ModelTurnDecision(
          toolCalls: [
            ModelToolCall(
              providerCallId: 'call_fetch',
              toolName: 'fetch_webpage',
              arguments: {'url': 'https://docs.flutter.dev/release'},
              sequence: 0,
            ),
          ],
          assistantMessage: null,
          providerState: {},
          isTerminal: false,
        );
      }
      return const ModelTurnDecision(
        toolCalls: [],
        assistantMessage: '早报完成：10:00 产品评审，Flutter 已发布更新。',
        providerState: {},
        isTerminal: true,
      );
    });

    final runner = worker(
      model,
      webSearcher: ({
        required query,
        maxResults,
        includeImages = false,
        options,
      }) async {
        searchedQueries.add(query);
        return ToolResult(
          toolName: 'web_search',
          status: ToolExecutionStatus.success,
          summary: '已执行联网搜索',
          data: {
            'query': query,
            'provider': 'fixture',
            'results': [
              {
                'title': 'Flutter Release',
                'url': 'https://docs.flutter.dev/release',
                'snippet': 'Latest stable updates.',
                'source': 'docs.flutter.dev',
              },
            ],
          },
        );
      },
      webpageFetcher: ({
        required groupId,
        required url,
        required prompt,
        sideRuntimeConfigOverride,
      }) async {
        fetchedUrls.add(url);
        return ToolResult(
          toolName: 'fetch_webpage',
          status: ToolExecutionStatus.success,
          summary: '已返回网页处理结果',
          data: {
            'url': url,
            'host': 'docs.flutter.dev',
            'prompt': prompt,
            'processedContent': 'Flutter stable release highlights.',
            'processedByModel': false,
            'resultPreview': 'Flutter stable release highlights.',
            'rawExcerpt': 'Flutter stable release highlights.',
            'finalUrl': url,
          },
        );
      },
      calendarEventsReader: ({
        required startAt,
        required endAt,
        query,
        limit = CalendarReaderService.defaultLimit,
      }) async {
        calendarCalls++;
        return const CalendarReadOutcome(
          status: CalendarReadStatus.ok,
          events: [
            CalendarEventSummary(
              id: 'evt_1',
              title: '产品评审',
              startAt: '2030-01-01T10:00:00+08:00',
              endAt: '2030-01-01T11:00:00+08:00',
            ),
          ],
        );
      },
    );

    expect(await runner.execute(task.id, task.revision, retried: false),
        'success');
    expect(calendarCalls, 1);
    expect(searchedQueries, ['Flutter release news']);
    expect(fetchedUrls, ['https://docs.flutter.dev/release']);
    expect(model.requests, hasLength(3));

    final completed = (await repository.get(task.id))!;
    expect(completed.status, PersonalTaskStatus.completed);
    final messages =
        await database.getMessagesByGroup(completed.resultGroupId!);
    expect(messages.last.text, '早报完成：10:00 产品评审，Flutter 已发布更新。');
  });

  test('respects user-blocked tools and gracefully degrades denied calendar',
      () async {
    await settings.addBlockedToolName('web_search');
    final task = await plan();
    var searchCalls = 0;
    var calendarCalls = 0;
    var step = 0;
    final model = PersonalTaskFixtureModel(respond: () {
      step++;
      if (step == 1) {
        return const ModelTurnDecision(
          toolCalls: [
            ModelToolCall(
              providerCallId: 'blocked_search',
              toolName: 'web_search',
              arguments: {'query': 'should not execute'},
              sequence: 0,
            ),
            ModelToolCall(
              providerCallId: 'denied_calendar',
              toolName: 'list_calendar_events',
              arguments: {'startAt': '2030-01-01', 'endAt': '2030-01-02'},
              sequence: 1,
            ),
          ],
          assistantMessage: null,
          providerState: {},
          isTerminal: false,
        );
      }
      return const ModelTurnDecision(
        toolCalls: [],
        assistantMessage: '联网搜索已禁用且日历未授权，已完成基础整理。',
        providerState: {},
        isTerminal: true,
      );
    });

    final runner = worker(
      model,
      webSearcher: ({
        required query,
        maxResults,
        includeImages = false,
        options,
      }) async {
        searchCalls++;
        return const ToolResult(
          toolName: 'web_search',
          status: ToolExecutionStatus.success,
          summary: 'unexpected',
        );
      },
      calendarEventsReader: ({
        required startAt,
        required endAt,
        query,
        limit = CalendarReaderService.defaultLimit,
      }) async {
        calendarCalls++;
        return const CalendarReadOutcome(
          status: CalendarReadStatus.permissionDenied,
          message: 'read_calendar_permission_denied',
        );
      },
    );

    expect(await runner.execute(task.id, task.revision, retried: false),
        'success');
    expect(model.requests.first.tools,
        unorderedEquals(['fetch_webpage', 'list_calendar_events']));
    expect(searchCalls, 0);
    expect(calendarCalls, 1);
    final completed = (await repository.get(task.id))!;
    expect(completed.status, PersonalTaskStatus.completed);
  });

  test('enforces maxToolCallsPerTurn and maxIterations budgets on looping tools',
      () async {
    // 1. A single batch proposing 7 calls is capped at maxToolCallsPerTurn (6).
    final batchTask = await plan();
    var batchCalendarCalls = 0;
    final batchModel = PersonalTaskFixtureModel(
      respond: () => ModelTurnDecision(
        toolCalls: [
          for (var i = 0; i < 7; i++)
            ModelToolCall(
              providerCallId: 'batch_$i',
              toolName: 'list_calendar_events',
              arguments: {'startAt': '2030-01-01', 'endAt': '2030-01-02'},
              sequence: i,
            ),
        ],
        assistantMessage: null,
        providerState: const {},
        isTerminal: false,
      ),
    );
    expect(
      await worker(
        batchModel,
        calendarEventsReader: ({
          required startAt,
          required endAt,
          query,
          limit = CalendarReaderService.defaultLimit,
        }) async {
          batchCalendarCalls++;
          return const CalendarReadOutcome(status: CalendarReadStatus.ok);
        },
      ).execute(batchTask.id, batchTask.revision, retried: false),
      'success',
    );
    expect(batchCalendarCalls, lessThanOrEqualTo(6));

    // 2. Sequential looping tool calls stop at maxIterations (4).
    final loopTask = await plan();
    var loopCalendarCalls = 0;
    var iteration = 0;
    final loopModel = PersonalTaskFixtureModel(
      respond: () => ModelTurnDecision(
        toolCalls: [
          ModelToolCall(
            providerCallId: 'loop_${iteration++}',
            toolName: 'list_calendar_events',
            arguments: {'startAt': '2030-01-01', 'endAt': '2030-01-02'},
            sequence: 0,
          ),
        ],
        assistantMessage: null,
        providerState: const {},
        isTerminal: false,
      ),
    );
    expect(
      await worker(
        loopModel,
        calendarEventsReader: ({
          required startAt,
          required endAt,
          query,
          limit = CalendarReaderService.defaultLimit,
        }) async {
          loopCalendarCalls++;
          return const CalendarReadOutcome(status: CalendarReadStatus.ok);
        },
      ).execute(loopTask.id, loopTask.revision, retried: false),
      'success',
    );
    expect(loopModel.requests.length, 4);
    expect(loopCalendarCalls, 4);
    final failed = (await repository.get(loopTask.id))!;
    expect(failed.status, PersonalTaskStatus.failed);
    expect(failed.failureCode, 'execution_failed');
  });

  test(
      'recurring chat task publishes turn, surfaces in recent results, and advances revision',
      () async {
    final origin = await createPersonalTaskFixtureOrigin(database);
    final scheduledAt = DateTime(2030, 5, 1, 8, 0);
    final currentNow = DateTime(2030, 5, 1, 8, 1);
    final task = await repository.plan(
      title: '每日早报',
      prompt: fixturePersonalTaskPrompt,
      runAt: scheduledAt,
      expiresAt: scheduledAt.add(const Duration(minutes: 30)),
      recurrence: PersonalTaskRecurrence.daily,
      requestId: origin.requestId,
    );

    final model = PersonalTaskFixtureModel();
    final runner = worker(model, nowProvider: () => currentNow);
    expect(await runner.execute(task.id, task.revision, retried: false),
        'success');

    final advanced = (await repository.get(task.id))!;
    expect(advanced.revision, task.revision + 1);
    expect(advanced.status, PersonalTaskStatus.planned);
    expect(advanced.recurrence, PersonalTaskRecurrence.daily);
    expect(advanced.runAt, DateTime(2030, 5, 2, 8, 0));
    expect(advanced.enqueuedAt, isNull);
    expect(advanced.resultTurnId, isNotNull);

    // Replaying the old revision is a no-op.
    expect(await runner.execute(task.id, task.revision, retried: true),
        'success');
    expect(model.requests, hasLength(1));

    // Completed turn from the recurring task is still discovered by recentChatResults.
    final recent = await repository.recentChatResults(
      afterTurnId: origin.turnId,
      initialCutoff: DateTime(2030, 4, 30),
    );
    expect(
      recent.results,
      [(groupId: origin.groupId, turnId: advanced.resultTurnId!)],
    );
  });
}
