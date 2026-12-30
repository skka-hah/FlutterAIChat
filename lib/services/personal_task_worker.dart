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
import '../utils/logger.dart';
import 'agent_planner_service.dart';
import 'agent_run_manager.dart';
import 'chat_service.dart';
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

/// Executes a one-time task after reserving its owning conversation.
class PersonalTaskWorker {
  PersonalTaskWorker({
    required PersonalTaskRepository repository,
    required AppSettingsRepository settings,
    required AgentRunManager runs,
    BaseLLM Function(LLMConfig)? createModel,
  })  : _repository = repository,
        _settings = settings,
        _runs = runs,
        _createModel = createModel;

  static const _timeout = Duration(seconds: 60);
  static const _tag = 'PersonalTask';

  final PersonalTaskRepository _repository;
  final AppSettingsRepository _settings;
  final AgentRunManager _runs;
  final BaseLLM Function(LLMConfig)? _createModel;
  final _active = <(int, int), _PersonalTaskDispatch>{};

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
    if (retried) await _repository.fail(id, revision, 'work_interrupted');
    final task = await _repository.claim(id, revision, DateTime.now());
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
    if (failure != null) await _repository.fail(id, revision, failure);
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
        final tools = ToolRuntimeRegistry(handlers: []);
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
            maxIterations: 1,
            maxToolCallsPerTurn: 1,
            maxWebLookupRounds: 0,
            maxExtendedWebLookupRounds: 0,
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
                    'Complete the scheduled text task using only the supplied material. '
                    'Respond in the language of the request. Give a self-contained answer. '
                    'Identify gaps in the provided material without asking a follow-up.',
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
      plannerStreamOverallTimeout: _timeout,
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
    final identity = personalTaskWorkIdentity(work);
    if (identity == null) {
      status = 'failure';
    } else {
      await Logger.initialize();
      final worker = PersonalTaskWorker(
        repository: PersonalTaskRepository(database ?? DatabaseHelper()),
        settings: settings ??
            AppSettingsRepository(await SharedPreferences.getInstance()),
        runs: AgentRunManager(maxConcurrentRuns: 1),
        createModel: createModel,
      );
      final (id, revision) = identity;
      status =
          await worker.execute(id, revision, retried: work?['retried'] == true);
    }
  } finally {
    await channel.invokeMethod<void>('finishWork', {'status': status});
  }
}

/// Lets WorkManager use the app's existing execution slots while its engine lives.
Future<void> registerPersonalTaskWorkerHost({
  required AppSettingsRepository settings,
  required AgentRunManager runs,
  Future<void> Function(int groupId, int? resultTurnId)? onFinished,
}) async {
  const channel = PersonalTaskService.platformChannel;
  final repository = PersonalTaskRepository(DatabaseHelper());
  final worker = PersonalTaskWorker(
    repository: repository,
    settings: settings,
    runs: runs,
  );
  final releaseColdSlot = Completer<AgentRunOutcome>();
  AgentRun? coldReservation;
  Future<void> notifyFinished(int id, int revision) async {
    if (onFinished == null) return;
    try {
      final task = await repository.get(id);
      final groupId = task?.originGroupId ?? task?.resultGroupId;
      if (task?.revision == revision && groupId != null) {
        await onFinished(groupId, task?.resultTurnId);
      }
    } catch (_) {
      Logger.w('PersonalTask', 'task.refresh_failed');
    }
  }

  channel.setMethodCallHandler((call) async {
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
