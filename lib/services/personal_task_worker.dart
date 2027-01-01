import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../database/database_helper.dart';
import '../models/agent/agent_loop_limits.dart';
import '../models/chat_group.dart';
import '../models/chat_turn.dart';
import '../models/llm/api_protocol_resolver.dart';
import '../models/llm/base_llm.dart';
import '../models/llm/configurable_http_llm.dart';
import '../models/llm/llm_config.dart';
import '../models/personal_task.dart';
import '../models/session/turn_model_binding.dart';
import '../repositories/app_settings_repository.dart';
import '../repositories/chat_event_repository.dart';
import '../repositories/chat_turn_repository.dart';
import '../repositories/chat_turn_step_repository.dart';
import '../repositories/personal_task_repository.dart';
import '../storage/web_chat_storage.dart';
import '../tools/core/tool_runtime_registry.dart';
import '../tools/handlers/fetch_webpage_tool_handler.dart';
import '../tools/handlers/list_calendar_events_tool_handler.dart';
import '../tools/handlers/web_search_tool_handler.dart';
import '../utils/logger.dart';
import 'agent_planner_service.dart';
import 'agent_run_manager.dart';
import 'calendar/calendar_reader_service.dart';
import 'chat_service.dart';
import 'default_tool_adapters.dart';
import 'model_budget_registry.dart';
import 'personal_task_service.dart';
import 'session_llm_config_resolver.dart';
import 'session_runtime_config_service.dart';
import 'tool_call_service.dart';
import 'tool_executor.dart';
import 'tool_policy_service.dart';
import 'transcript_builder_service.dart';
import 'turn_harness.dart';
import 'turn_verifier.dart';
import 'web_search/web_search_router.dart';

/// Executes a scheduled task after reserving its owning conversation.
class PersonalTaskWorker {
  PersonalTaskWorker({
    required PersonalTaskRepository repository,
    required AppSettingsRepository settings,
    required AgentRunManager runs,
    BaseLLM Function(LLMConfig)? createModel,
    WebSearcher? webSearcher,
    WebpageFetcher? webpageFetcher,
    CalendarEventsReader? calendarEventsReader,
    DateTime Function()? nowProvider,
  })  : _repository = repository,
        _settings = settings,
        _runs = runs,
        _createModel = createModel,
        _webSearcher = webSearcher,
        _webpageFetcher = webpageFetcher,
        _calendarEventsReader = calendarEventsReader,
        _nowProvider = nowProvider;

  static const _timeout = Duration(seconds: 90);
  static const _tag = 'PersonalTask';

  final PersonalTaskRepository _repository;
  final AppSettingsRepository _settings;
  final AgentRunManager _runs;
  final BaseLLM Function(LLMConfig)? _createModel;
  final WebSearcher? _webSearcher;
  final WebpageFetcher? _webpageFetcher;
  final CalendarEventsReader? _calendarEventsReader;
  final DateTime Function()? _nowProvider;
  final _active = <(int, int), _PersonalTaskDispatch>{};

  DateTime _now() => _nowProvider?.call() ?? DateTime.now();

  /// Receives only task identity from Android and reads saved input from SQL.
  Future<String> execute(int id, int revision, {required bool retried}) async {
    final identity = (id, revision);
    if (_active.containsKey(identity)) return 'retry';
    final dispatch = _PersonalTaskDispatch();
    _active[identity] = dispatch;
    try {
      final scheduled = await _repository.get(id);
      if (dispatch.stopped) return 'retry';
      if (scheduled == null || scheduled.revision != revision) return 'success';
      final status = scheduled.status;
      if (status != PersonalTaskStatus.planned &&
          !(retried && status == PersonalTaskStatus.running)) {
        return 'success';
      }
      var response = 'retry';
      Future<AgentRunOutcome> execute(AgentRun owner) async {
        response = await _claimAndRun(id, revision, retried, owner);
        return AgentRunOutcome.completed;
      }

      final origin = scheduled.originGroupId;
      final run = origin == null
          ? _runs.startDetached(execute: execute)
          : _runs.start(groupId: origin, execute: execute);
      if (run == null) return 'retry';
      dispatch.run = run;
      await run.done;
      return response;
    } catch (_) {
      return 'retry';
    } finally {
      _active.remove(identity);
    }
  }

  Future<String> _claimAndRun(
      int id, int revision, bool retried, AgentRun run) async {
    if (run.isCancellationRequested) return 'retry';
    if (retried) {
      await _repository.fail(id, revision, 'work_interrupted', now: _now());
    }
    final task = await _repository.claim(id, revision, _now());
    if (task == null) {
      final pending = await _repository.get(id);
      return pending?.revision == revision &&
              pending?.status == PersonalTaskStatus.planned
          ? 'retry'
          : 'success';
    }

    final receipt = {'taskId': id, 'revision': revision};
    Logger.trace(_tag, 'task.started', data: receipt);
    final failure = await _run(task, run);
    if (failure != null) {
      await _repository.fail(id, revision, failure, now: _now());
    }
    Logger.trace(
      _tag,
      failure == null ? 'task.completed' : 'task.failed',
      data: {...receipt, if (failure != null) 'reason': failure},
    );
    return 'success';
  }

  /// Releases only the attempt owned by the cancelled system job.
  void stop(int id, int revision) {
    final dispatch = _active[(id, revision)];
    if (dispatch == null) return;
    dispatch.stopped = true;
    final run = dispatch.run;
    if (run != null) _runs.cancel(run.runId);
  }

  Future<String?> _run(PersonalTask task, AgentRun run) async {
    if (run.isCancellationRequested) return 'work_interrupted';
    final LLMConfig config;
    final TurnModelBinding binding;
    try {
      config = await _resolveModel(task);
      final captured = TurnModelBinding.capture(config, primary: true);
      if (captured == null || config.apiKey.trim().isEmpty) {
        return 'model_unavailable';
      }
      binding = captured;
    } catch (_) {
      return 'model_unavailable';
    }
    if (run.isCancellationRequested) return 'work_interrupted';

    final client = http.Client();
    final timer = Timer(_timeout, () => _runs.cancel(run.runId));
    try {
      return await Logger.inMutedScope(() async {
        final llm = _createModel?.call(config) ?? await _model(config, client);
        final storage = WebChatStorage.inMemory();
        final groupId = await storage.insertGroup(ChatGroup(title: task.title));
        final turns = ChatTurnRepository(storage);
        final events = ChatEventRepository(storage);
        final steps = ChatTurnStepRepository(storage);
        final policy = ToolPolicyService(repository: _settings);
        final tools = _buildReadOnlyTools(llm: llm, client: client, run: run);
        final harness = TurnHarness(
          plannerService: AgentPlannerService(
            llm: llm,
            availableTools: tools.getAllDefinitions(),
            toolPolicyService: policy,
          ),
          turnRepository: turns,
          turnStepRepository: steps,
          eventRepository: events,
          transcriptBuilderService:
              TranscriptBuilderService(eventRepository: events),
          turnVerifier: TurnVerifier(),
          toolCallService: ToolCallService(
            toolExecutor: ToolExecutor(chatStorage: storage),
            runtimeRegistry: tools,
            toolPolicyService: policy,
          ),
          chatStorage: storage,
          limits: const AgentLoopLimits(
            maxIterations: 4,
            maxToolCallsPerTurn: 6,
            maxWebLookupRounds: 2,
            maxExtendedWebLookupRounds: 2,
            maxDuration: _timeout,
          ),
        );
        final turn = ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.running,
          userInput: task.prompt,
          modelName: config.model,
          providerStyle: binding.style.toChatTurnProviderStyle(),
        );
        final turnId = await turns.createTurn(turn);
        if (run.isCancellationRequested) return 'work_interrupted';
        // The staged ledger is private. A chat reservation must never expose
        // its temporary turn ID as a persisted turn in the original group.
        if (!task.fromChat) run.bindTurn(turnId);
        await harness
            .runTurn(
              turn: turn.copyWith(id: turnId),
              config: ChatConfig(
                systemPrompt:
                    'Complete the scheduled personal task autonomously. '
                    'You may use available read-only tools (web search, webpage '
                    'fetch, and calendar event reading) when needed to gather '
                    'up-to-date information. Respond in the language of the '
                    'request with a clear, self-contained answer. Do not ask '
                    'follow-up questions; if a tool is unavailable or material '
                    'is missing, state the gap concisely.',
                runtimeConfigOverride: config,
                sideModelUnavailable: true,
                run: run,
              ),
            )
            .drain<void>();
        if (run.isCancellationRequested) {
          return timer.isActive ? 'work_interrupted' : 'execution_timeout';
        }
        final completed = await turns.getTurn(turnId);
        if (completed?.status != ChatTurnStatus.completed) {
          return completed?.errorMessage == 'max_duration_reached'
              ? 'execution_timeout'
              : 'execution_failed';
        }
        final published = await _repository.complete(
          task.id,
          task.revision,
          model: binding,
          turn: completed!,
          events: await events.listEventsByTurn(turnId),
          canPublish: () => !run.isCancellationRequested,
          now: _now(),
        );
        if (published) return null;
        return run.isCancellationRequested
            ? 'work_interrupted'
            : 'execution_failed';
      });
    } catch (_) {
      return 'execution_failed';
    } finally {
      timer.cancel();
      client.close();
    }
  }

  ToolRuntimeRegistry _buildReadOnlyTools({
    required BaseLLM llm,
    required http.Client client,
    required AgentRun run,
  }) {
    final searchRouter = _webSearcher == null
        ? WebSearchRouter(
            loadAdditionalConfig: _settings.getAdditionalConfig,
            client: client,
            canStartRequest: () => !run.isCancellationRequested,
          )
        : null;
    final baseWebSearcher = _webSearcher ??
        ({
          required String query,
          int? maxResults,
          bool includeImages = false,
          WebSearchOptions? options,
        }) =>
            searchRouter!.search(
              query: query,
              maxResults: maxResults,
              includeImages: includeImages,
              options: options,
            );
    final baseWebpageFetcher = _webpageFetcher ??
        buildDefaultWebpageFetcher(
          client: client,
          sideModelLlm: llm,
        );
    final baseCalendarReader = _calendarEventsReader ??
        ({
          required DateTime startAt,
          required DateTime endAt,
          String? query,
          int limit = CalendarReaderService.defaultLimit,
        }) =>
            const CalendarReaderService().listEvents(
              startAt: startAt,
              endAt: endAt,
              query: query,
              limit: limit,
              allowPermissionPrompt: false,
            );

    return ToolRuntimeRegistry(handlers: [
      WebSearchToolHandler(
        webSearcher: ({
          required String query,
          int? maxResults,
          bool includeImages = false,
          WebSearchOptions? options,
        }) async {
          if (run.isCancellationRequested) {
            return ToolResult(
              toolName: 'web_search',
              status: ToolExecutionStatus.failure,
              summary: '联网搜索已取消',
              data: {
                'query': query,
                'reason': 'tool_cancelled',
              },
              errorMessage: 'tool_cancelled',
            );
          }
          return baseWebSearcher(
            query: query,
            maxResults: maxResults,
            includeImages: includeImages,
            options: options,
          );
        },
      ),
      FetchWebpageToolHandler(
        webpageFetcher: ({
          required int groupId,
          required String url,
          required String prompt,
          LLMConfig? sideRuntimeConfigOverride,
        }) async {
          if (run.isCancellationRequested) {
            return ToolResult(
              toolName: 'fetch_webpage',
              status: ToolExecutionStatus.failure,
              summary: '网页读取已取消',
              data: {
                'url': url,
                'host': Uri.tryParse(url)?.host ?? '',
                'prompt': prompt,
                'failureReason': 'tool_cancelled',
                'finalUrl': url,
              },
              errorMessage: 'tool_cancelled',
            );
          }
          return baseWebpageFetcher(
            groupId: groupId,
            url: url,
            prompt: prompt,
            sideRuntimeConfigOverride: sideRuntimeConfigOverride,
          );
        },
      ),
      ListCalendarEventsToolHandler(
        calendarEventsReader: ({
          required DateTime startAt,
          required DateTime endAt,
          String? query,
          int limit = CalendarReaderService.defaultLimit,
        }) async {
          if (run.isCancellationRequested) {
            return const CalendarReadOutcome(
              status: CalendarReadStatus.failed,
              message: 'tool_cancelled',
            );
          }
          return baseCalendarReader(
            startAt: startAt,
            endAt: endAt,
            query: query,
            limit: limit,
          );
        },
        nowProvider: _nowProvider,
      ),
    ]);
  }

  Future<LLMConfig> _resolveModel(PersonalTask task) async {
    if (task.fromChat) {
      final groupId = task.originGroupId;
      final runtime =
          groupId == null ? null : await _repository.loadOriginRuntime(groupId);
      if (runtime == null) {
        throw StateError('The original conversation has no available model');
      }
      return SessionLlmConfigResolver(_settings).resolve(runtime);
    }
    final binding = task.model;
    if (binding != null) return resolvePersonalTaskModel(_settings, binding);
    final runtime = await SessionRuntimeConfigService(
      settingsRepository: _settings,
      runtimeConfigRepository: null,
    ).createDraftRuntime();
    return SessionLlmConfigResolver(_settings).resolve(runtime);
  }

  Future<BaseLLM> _model(LLMConfig config, http.Client client) async {
    final profile = ModelBudgetRegistry().resolvePolicy(config.model).copyWith(
          reservedOutputTokens: 1024,
          reasoningReserveTokens: 0,
        );
    final model = ConfigurableHttpLLM(
      settingsRepository: _settings,
      httpClient: client,
      plannerRequestTimeout: _timeout,
      plannerStreamProgressTimeout: _timeout,
      mainFlowNetworkRetryAttempts: 1,
      modelBudgetRegistry: ModelBudgetRegistry(
        runtimeOverrides: {config.model.trim().toLowerCase(): profile},
      ),
    );
    model.setChatCompletionsAdapter(
        await _settings.getChatCompletionsAdapterType());
    return model;
  }
}

class _PersonalTaskDispatch {
  AgentRun? run;
  bool stopped = false;
}

/// Headless Dart entry used when the app's main engine is not available.
Future<void> runPersonalTaskWorker({
  DatabaseHelper? database,
  AppSettingsRepository? settings,
  BaseLLM Function(LLMConfig)? createModel,
}) async {
  WidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.skka.ai_chat/personal_task_worker');
  var status = 'retry';
  try {
    final work = await channel.invokeMapMethod<String, Object?>('takeWork');
    if (work?['mode'] == 'reconcile') {
      await Logger.initialize();
      final repository = PersonalTaskRepository(database ?? DatabaseHelper());
      await PersonalTaskService(repository: repository)
          .recoverPendingSchedules(reassertDue: true);
      status = 'success';
    } else {
      final identity = personalTaskWorkIdentity(work);
      if (identity == null) {
        status = 'failure';
      } else {
        await Logger.initialize();
        final repository = PersonalTaskRepository(database ?? DatabaseHelper());
        final worker = PersonalTaskWorker(
          repository: repository,
          settings: settings ??
              AppSettingsRepository(await SharedPreferences.getInstance()),
          runs: AgentRunManager(maxConcurrentRuns: 1),
          createModel: createModel,
        );
        final (id, revision) = identity;
        status = await worker.execute(id, revision,
            retried: work?['retried'] == true);
        if (status == 'success') {
          try {
            await PersonalTaskService(repository: repository)
                .recoverPendingSchedules();
          } catch (_) {
            // Cold engine may run without the scheduling channel attached.
          }
        }
      }
    }
  } finally {
    await channel.invokeMethod<void>('finishWork', {'status': status});
  }
}

/// Lets WorkManager use the app's existing execution slots while its engine lives.
Future<void> registerPersonalTaskWorkerHost({
  required AppSettingsRepository settings,
  required AgentRunManager runs,
  DatabaseHelper? database,
  BaseLLM Function(LLMConfig)? createModel,
  Future<void> Function(int groupId, int? resultTurnId)? onFinished,
}) async {
  const channel = PersonalTaskService.platformChannel;
  final repository = PersonalTaskRepository(database ?? DatabaseHelper());
  final service = PersonalTaskService(repository: repository);
  final worker = PersonalTaskWorker(
    repository: repository,
    settings: settings,
    runs: runs,
    createModel: createModel,
  );
  final releaseColdSlot = Completer<AgentRunOutcome>();
  AgentRun? coldReservation;
  Future<void> notifyFinished(int id, int revision) async {
    try {
      await service.recoverPendingSchedules();
    } catch (_) {
      Logger.w('PersonalTask', 'task.reschedule_failed');
    }
    if (onFinished == null) return;
    try {
      final task = await repository.get(id);
      final groupId = task?.originGroupId ?? task?.resultGroupId;
      final matchesRun = task != null &&
          (task.revision == revision ||
              (task.recurrence.isRecurring && task.revision == revision + 1));
      if (matchesRun && groupId != null) {
        final publishedThisRun = task.failureCode == null &&
            ((!task.recurrence.isRecurring &&
                    task.revision == revision &&
                    task.status == PersonalTaskStatus.completed) ||
                (task.recurrence.isRecurring &&
                    task.revision == revision + 1 &&
                    task.status == PersonalTaskStatus.planned));
        await onFinished(groupId, publishedThisRun ? task.resultTurnId : null);
      }
    } catch (_) {
      Logger.w('PersonalTask', 'task.refresh_failed');
    }
  }

  channel.setMethodCallHandler((call) async {
    if (call.method == 'reconcileScheduled') {
      await service.recoverPendingSchedules(reassertDue: true);
      return 'success';
    }
    final payload = call.arguments;
    final identity = personalTaskWorkIdentity(payload);
    if (identity == null) {
      throw PlatformException(code: 'invalid_personal_task');
    }
    final (id, revision) = identity;
    if (call.method == 'coldWorkerReleased') {
      if (!releaseColdSlot.isCompleted) {
        releaseColdSlot.complete(AgentRunOutcome.completed);
      }
      await coldReservation?.done;
      await notifyFinished(id, revision);
      return null;
    }
    if (call.method == 'cancelScheduled') {
      worker.stop(id, revision);
      return null;
    }
    if (call.method == 'executeScheduled') {
      final status = await worker.execute(id, revision,
          retried: payload is Map && payload['retried'] == true);
      await notifyFinished(id, revision);
      return status;
    }
    throw MissingPluginException();
  });
  try {
    final cold =
        await channel.invokeMapMethod<String, Object?>('registerWorkerHost');
    if (personalTaskWorkIdentity(cold) case (final id, final revision)) {
      final task = await repository.get(id);
      if (task?.revision != revision || releaseColdSlot.isCompleted) return;
      final origin = task?.originGroupId;
      coldReservation = origin == null
          ? runs.startDetached(execute: (_) => releaseColdSlot.future)
          : runs.start(groupId: origin, execute: (_) => releaseColdSlot.future);
      final reserved = coldReservation;
      if (origin != null && reserved != null) {
        unawaited(reserved.cancellationRequested.then((_) async {
          if (releaseColdSlot.isCompleted) return;
          try {
            // The cold engine has its own run. Close its durable claim before
            // allowing the original conversation to continue in this engine.
            if (!await repository.cancel(id, revision)) {
              await repository.fail(id, revision, 'work_interrupted');
            }
          } catch (_) {
            Logger.w('PersonalTask', 'task.cancel_failed');
          } finally {
            if (!releaseColdSlot.isCompleted) {
              releaseColdSlot.complete(AgentRunOutcome.cancelled);
            }
          }
        }));
      }
    }
  } on MissingPluginException {
    channel.setMethodCallHandler(null);
  } on PlatformException {
    channel.setMethodCallHandler(null);
  }
}

/// Decodes the opaque identifiers from a scheduling wakeup.
(int, int)? personalTaskWorkIdentity(Object? payload) {
  return switch (payload) {
    {'id': final int id, 'revision': final int revision}
        when id > 0 && revision >= 0 =>
      (id, revision),
    _ => null,
  };
}
