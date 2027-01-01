import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/models/agent/chat_turn_step.dart';
import 'package:ai_chat/models/agent/model_tool_call.dart';
import 'package:ai_chat/models/agent/model_turn_decision.dart';
import 'package:ai_chat/models/agent/planner_tool_option.dart';
import 'package:ai_chat/models/assistant_task.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/models/llm/api_protocol_resolver.dart';
import 'package:ai_chat/models/llm/base_llm.dart';
import 'package:ai_chat/models/llm/llm_config.dart';
import 'package:ai_chat/models/llm/llm_provider_config.dart';
import 'package:ai_chat/models/llm/llm_provider_model.dart';
import 'package:ai_chat/models/session/session_runtime_config.dart';
import 'package:ai_chat/providers/assistant_task_providers.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/providers/task_notifications.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/assistant_task_repository.dart';
import 'package:ai_chat/repositories/chat_event_repository.dart';
import 'package:ai_chat/repositories/chat_turn_repository.dart';
import 'package:ai_chat/repositories/chat_turn_step_repository.dart';
import 'package:ai_chat/repositories/llm_local_defaults.dart';
import 'package:ai_chat/repositories/session_context_snapshot_repository.dart';
import 'package:ai_chat/services/agent_planner_service.dart';
import 'package:ai_chat/services/agent_run_manager.dart';
import 'package:ai_chat/services/assistant_profile_store.dart';
import 'package:ai_chat/services/assistant_task_service.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/session_context_projector.dart';
import 'package:ai_chat/services/session_context_service.dart';
import 'package:ai_chat/services/session_summary_service.dart';
import 'package:ai_chat/services/session_token_budget_service.dart';
import 'package:ai_chat/services/tool_call_service.dart';
import 'package:ai_chat/services/tool_executor.dart';
import 'package:ai_chat/services/tool_policy_service.dart';
import 'package:ai_chat/services/transcript_builder_service.dart';
import 'package:ai_chat/services/turn_harness.dart';
import 'package:ai_chat/services/turn_verifier.dart';
import 'package:ai_chat/tools/core/tool_runtime_registry.dart';
import 'package:ai_chat/tools/handlers/ask_user_question_tool_handler.dart';
import 'package:ai_chat/tools/handlers/assistant_task_tool_handlers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _delegate = '帮我把材料委派给独立任务处理';
const _quick = '两加二是多少？';
const _followUp = '在刚才的任务里补一个风险';
const _workerInput = '整理材料中的一个行动项';
const _workerFollowUp = '在已有结果中补充一个风险';
const _workerAnswer = '行动项是核对原始资料。';
const _workerFollowUpAnswer = '风险是原始资料可能有更新。';
const _needQuestion = '接着那项，确认用户偏好后再写';
const _workerAsk = '先问用户要哪种说明格式';
const _followUpWhileWaiting = '接着那项，再记上来源';
const _discardedInput = '在确认格式后，续办时补充来源';
const _assistantReceipt = '已接收交办。';
const _synthesizePrompt = '帮我汇总两个已交办任务的结果';
const _taskATitle = '调研方案A';
const _taskBTitle = '调研方案B';
const _taskAInput = '调研方案A的价格';
const _taskBInput = '调研方案B的退款规则';
const _taskAAnswer = '方案A周末票价为 18 欧元。';
const _taskBAnswer = '方案B发车前 24 小时可免费退票。';
const _synthesizedAnswer = '综合结果：方案A周末票价 18 欧元；方案B发车前 24 小时免费退票。';
const _renamedAssistant = '星澜';
const _profileMarker = 'assistant-home-only-profile-marker';
const _profileMarkdown = '# Preferences\n\n- $_profileMarker';
const _providerId = 'assistant-test-provider';
const _modelId = 'assistant-test-model';
const _waitLimit = Duration(seconds: 6);

typedef _AssistantHarness<P extends BaseLLM> = ({
  DatabaseHelper storage,
  ChatTurnStepRepository steps,
  AgentRunManager runs,
  AssistantTaskService service,
  ProviderContainer container,
  P planner,
  ChatGroup home,
  int homeId,
});

Future<_AssistantHarness<P>> _createHarness<P extends BaseLLM>(
  P Function(DatabaseHelper storage) buildPlanner,
) async {
  final filename =
      'assistant-flow-${DateTime.now().microsecondsSinceEpoch}.db';
  final storage = DatabaseHelper(databaseName: filename);
  final db = await storage.database;
  addTearDown(() async {
    await db.close();
    await databaseFactory
        .deleteDatabase(path.join(await getDatabasesPath(), filename));
  });
  final profileRoot =
      await Directory.systemTemp.createTemp('assistant-profile-flow-');
  addTearDown(() => profileRoot.delete(recursive: true));
  final profileStore =
      AssistantProfileStore(rootDirectoryProvider: () async => profileRoot);
  await profileStore.save(
    _profileMarkdown,
    expectedRevision: (await profileStore.read()).revision,
  );
  SharedPreferences.setMockInitialValues({});
  final preferences = await SharedPreferences.getInstance();
  final settings = AppSettingsRepository(
    preferences,
    localDefaultsLoader: () async => const LlmLocalDefaults(
      defaultProviderId: _providerId,
      defaultModelId: _modelId,
      providers: [
        LlmProviderConfig(
          id: _providerId,
          name: 'Test provider',
          apiKey: 'assistant-test-key',
          baseUrl: 'https://assistant-test.example/v1',
          apiStyle: ApiStyle.chatCompletions,
          models: [LlmProviderModel(id: _modelId, name: 'Test model')],
        ),
      ],
    ),
  );
  final turns = ChatTurnRepository(storage);
  final steps = ChatTurnStepRepository(storage);
  final events = ChatEventRepository(storage);
  final runs = AgentRunManager(maxConcurrentRuns: 2);
  final planner = buildPlanner(storage);
  final chatService = ChatService(llm: planner);
  final sessionContext = SessionContextService(
    chatTurnRepository: turns,
    chatEventRepository: events,
    snapshotRepository: SessionContextSnapshotRepository(storage),
    chatStorage: storage,
    contextProjector: SessionContextProjector(),
    tokenBudgetService: SessionTokenBudgetService(),
    summaryService: SessionSummaryService(chatService: chatService),
    chatService: chatService,
    settingsRepository: settings,
  );
  late ProviderContainer container;
  final service = AssistantTaskService(
    repository: AssistantTaskRepository(storage),
    turns: turns,
    events: events,
    runs: runs,
    dispatch: ({
      required groupId,
      required requestId,
      required prompt,
      attachments = const [],
    }) =>
        (container.read(chatSendCoordinatorProvider)
                as DefaultChatSendCoordinator)
            .sendAssistantTask(
          groupId: groupId,
          requestId: requestId,
          prompt: prompt,
          attachments: attachments,
        ),
  );

  container = ProviderContainer(overrides: [
    databaseProvider.overrideWith((ref) => storage),
    sharedPreferencesProvider.overrideWith((ref) => preferences),
    appSettingsRepositoryProvider.overrideWith((ref) => settings),
    agentRunManagerProvider.overrideWithValue(runs),
    assistantTaskServiceProvider.overrideWith((ref) => service),
    assistantProfileStoreProvider.overrideWithValue(profileStore),
    chatServiceProvider.overrideWith((ref) => chatService),
    turnHarnessFactoryProvider.overrideWith((ref) => (groupId) {
          final owner = runs.mainTurnForGroup(groupId)!;
          final policy = ToolPolicyService(repository: settings);
          bool ownsExecution() =>
              identical(runs.mainTurnForGroup(groupId), owner);
          Future<AssistantTaskReceipt> assign({
            required String requestId,
            required String prompt,
            required LLMConfig model,
            required bool Function() ownsExecution,
            bool includeAttachments = true,
            String? title,
            int? taskId,
          }) async {
            final accepted = await service.delegate(
              assistantGroupId: groupId,
              sourceTurnId: owner.turnId!,
              callId: requestId,
              prompt: prompt,
              includeAttachments: includeAttachments,
              title: title,
              taskId: taskId,
              ownsExecution: ownsExecution,
              newTaskRuntime: _runtime(groupId),
            );
            return AssistantTaskReceipt(
              taskId: accepted.taskId,
              title: accepted.title,
              queued: accepted.queued,
            );
          }

          final registry = ToolRuntimeRegistry(handlers: [
            if (groupId == service.homeGroupId) ...[
              DelegateAssistantTaskToolHandler(
                ownsExecution: ownsExecution,
                delegate: assign,
              ),
              ContinueAssistantTaskToolHandler(
                ownsExecution: ownsExecution,
                delegate: assign,
              ),
              ListAssistantTasksToolHandler(
                ownsExecution: ownsExecution,
                list: ({required limit}) async => [
                  for (final item in await service.list(limit: limit))
                    AssistantTaskSummary(
                      taskId: item.task.id,
                      title: item.task.title,
                      status: item.status.name,
                    ),
                ],
              ),
              GetAssistantTaskResultToolHandler(
                ownsExecution: ownsExecution,
                readResult: ({required taskId}) async {
                  final result = await service.readResult(taskId);
                  if (result == null) return null;
                  return AssistantTaskResultDetail(
                    taskId: result.taskId,
                    title: result.title,
                    status: result.status.name,
                    resultText: result.resultText,
                    truncated: result.truncated,
                    sources: result.sources,
                    errorReason: result.errorReason,
                  );
                },
              ),
            ] else
              AskUserQuestionToolHandler(),
          ]);
          return TurnHarness(
            plannerService: AgentPlannerService(
              llm: planner,
              toolPolicyService: policy,
              availableTools: registry.getAllDefinitions(),
            ),
            turnRepository: turns,
            turnStepRepository: steps,
            eventRepository: events,
            sessionContextService: sessionContext,
            transcriptBuilderService:
                TranscriptBuilderService(eventRepository: events),
            turnVerifier: TurnVerifier(),
            toolCallService: ToolCallService(
              toolExecutor: ToolExecutor(chatStorage: storage),
              toolPolicyService: policy,
              runtimeRegistry: registry,
            ),
            chatStorage: storage,
            followUpDispatchQueue:
                ref.read(followUpDispatchQueueProvider(groupId)),
          );
        }),
  ]);
  addTearDown(container.dispose);

  final home = await service.openHome();
  final homeId = home.id!;
  final runtime = _runtime(homeId);
  await storage.insertSessionRuntimeConfig(runtime);
  container.read(currentGroupProvider.notifier).state = home;
  container.read(currentSessionRuntimeConfigProvider.notifier).state = runtime;
  return (
    storage: storage,
    steps: steps,
    runs: runs,
    service: service,
    container: container,
    planner: planner,
    home: home,
    homeId: homeId,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test('assistant queues follow-ups and settles them when the worker stops',
      () async {
    final harness = await _createHarness(_ScriptedPlanner.new);
    final storage = harness.storage;
    final steps = harness.steps;
    final runs = harness.runs;
    final service = harness.service;
    final container = harness.container;
    final planner = harness.planner;
    final homeId = harness.homeId;
    addTearDown(() {
      if (!planner.releaseWorker.isCompleted) planner.releaseWorker.complete();
    });

    planner.homeGroupId = homeId;
    final chat = container.read(chatControllerProvider);

    await chat.sendMessage(_delegate).timeout(_waitLimit);
    final workerId = await planner.workerStarted.future.timeout(_waitLimit);
    final initial = (await service.list()).single;
    final initialTurnId = initial.task.latestTurnId;
    expect(initial.status, AssistantTaskViewStatus.running);
    expect(initial.task.groupId, workerId);
    expect(workerId, isNot(homeId));
    expect(initialTurnId, isNotNull);
    expect(container.read(currentGroupProvider)?.id, homeId);

    await container
        .read(assistantDisplayNameProvider.notifier)
        .save(_renamedAssistant);
    planner.homeDisplayName = _renamedAssistant;
    await chat.sendMessage(_quick).timeout(_waitLimit);
    expect(
        (await storage.getTurnsByGroup(homeId)).last.finalResponseText, '四。');
    expect(
        (await service.list()).single.status, AssistantTaskViewStatus.running);

    planner.taskId = initial.task.id;
    await chat.sendMessage(_followUp).timeout(_waitLimit);
    final queued = (await service.list()).single;
    expect(queued.status, AssistantTaskViewStatus.queued);
    expect(queued.task.id, initial.task.id);
    expect(queued.task.groupId, workerId);
    expect(queued.task.latestRequestId, isNot(initial.task.latestRequestId));
    expect(queued.task.latestTurnId, isNull);
    expect((await storage.getTurnsByGroup(workerId)).single.id, initialTurnId);

    planner.releaseWorker.complete();
    final settled = await _waitForTask(
        service,
        (item) =>
            item.status == AssistantTaskViewStatus.completed &&
            runs.mainTurnForGroup(workerId) == null);
    final workerTurns = await storage.getTurnsByGroup(workerId);
    expect(workerTurns.map((turn) => turn.userInput),
        [_workerInput, _workerFollowUp]);
    expect(workerTurns.map((turn) => turn.finalResponseText),
        [_workerAnswer, _workerFollowUpAnswer]);
    expect(settled.task.latestTurnId, workerTurns.last.id);
    expect(container.read(currentGroupProvider)?.id, homeId);

    final homeTurns = await storage.getTurnsByGroup(homeId);
    expect(homeTurns.map((turn) => turn.userInput),
        [_delegate, _quick, _followUp]);
    final firstStep = (await steps.listSteps(homeTurns.first.id!)).single;
    final followUpStep = (await steps.listSteps(homeTurns.last.id!)).single;
    expect(firstStep.status, ChatTurnStepStatus.completed);
    expect(followUpStep.status, ChatTurnStepStatus.completed);
    expect(firstStep.toolName, DelegateAssistantTaskToolHandler.name);
    expect(followUpStep.toolName, ContinueAssistantTaskToolHandler.name);
    expect(firstStep.id, isNot(followUpStep.id));
    expect(followUpStep.toolArgsJson['taskId'], initial.task.id);
    final workerNotices = container.read(inAppTaskNoticesProvider).where(
          (notice) => notice.groupId == workerId,
        );
    final workerMessages = await storage.getMessagesByGroup(workerId);
    expect(workerNotices.map((notice) => notice.turnId),
        unorderedEquals(workerTurns.map((turn) => turn.id)));
    expect(
        workerNotices.map((notice) => notice.messageId),
        unorderedEquals(
            workerMessages.where((m) => m.isAssistant).map((m) => m.id)));
    expect((await storage.getMessagesByGroup(homeId)).map((m) => m.text),
        isNot(contains(_workerFollowUpAnswer)));

    await chat.sendMessage(_needQuestion).timeout(_waitLimit);
    final waiting = await _waitForTask(
        service,
        (item) =>
            item.status == AssistantTaskViewStatus.awaitingUser &&
            runs.mainTurnForGroup(workerId)?.phase == AgentRunPhase.suspended);
    final questionTurnId = waiting.task.latestTurnId;
    expect(questionTurnId, isNotNull);
    await chat.sendMessage(_followUpWhileWaiting).timeout(_waitLimit);
    final pending = (await service.list()).single;
    expect(pending.task.latestRequestId, isNot(waiting.task.latestRequestId));
    expect(pending.task.requestState, AssistantTaskRequestState.queued);
    expect(pending.task.latestTurnId, isNull);

    await chat.selectGroup((await storage.getGroupById(workerId))!);
    final question = container.read(activeAskUserQuestionMessageProvider)!;
    expect(question.payloadJson?['agentTurnId'], questionTurnId);
    await chat.cancelToolInvocation(question).timeout(_waitLimit);
    final interrupted = (await service.list()).single;
    expect(interrupted.status, AssistantTaskViewStatus.interrupted);
    expect(interrupted.task.latestRequestId, pending.task.latestRequestId);
    expect(interrupted.task.latestTurnId, isNull);
    expect((await storage.getTurn(questionTurnId!))?.status,
        ChatTurnStatus.cancelled);
    expect(runs.mainTurnForGroup(workerId), isNull);
    expect(
        (await storage.getTurnsByGroup(workerId)).map((turn) => turn.userInput),
        [_workerInput, _workerFollowUp, _workerAsk]);
    expect((await storage.getMessagesByGroup(workerId)).map((m) => m.text),
        isNot(contains(_discardedInput)));

    final ordinaryId = await storage.insertGroup(ChatGroup(title: '普通会话'));
    await chat.selectGroup((await storage.getGroupById(ordinaryId))!);
    await chat.sendMessage(_quick).timeout(_waitLimit);
    expect((await storage.getTurnsByGroup(ordinaryId)).single.finalResponseText,
        '四。');
  });

  test(
      'assistant reads back multiple completed tasks to synthesize and supports cancel + retry',
      () async {
    final harness = await _createHarness(_ScriptedPlanner.new);
    final storage = harness.storage;
    final runs = harness.runs;
    final service = harness.service;
    final container = harness.container;
    final planner = harness.planner;
    final homeId = harness.homeId;
    planner.homeGroupId = homeId;
    final chat = container.read(chatControllerProvider);

    await chat.sendMessage('同时调研方案A和方案B').timeout(_waitLimit);

    final tasks = await _waitFor(() async {
      final list = await service.list();
      return list.length == 2 &&
              list.every((item) =>
                  item.status == AssistantTaskViewStatus.completed &&
                  runs.mainTurnForGroup(item.task.groupId) == null)
          ? list
          : null;
    });
    expect(
      tasks.map((t) => t.resultPreview),
      unorderedEquals([_taskAAnswer, _taskBAnswer]),
    );
    planner.taskIds = tasks.map((t) => t.task.id).toList()..sort();

    await chat.sendMessage(_synthesizePrompt).timeout(_waitLimit);
    final homeTurns = await storage.getTurnsByGroup(homeId);
    expect(homeTurns.last.finalResponseText, _synthesizedAnswer);
    expect(planner.observedReadbackOutputs,
        containsAll([_taskAAnswer, _taskBAnswer]));

    // Verify explicit cancel followed by explicit retry on an awaiting task.
    await chat.sendMessage('交办需要确认的任务').timeout(_waitLimit);
    final waiting = await _waitFor(() async {
      final list = await service.list();
      final match = list.where((t) => t.task.title == '需确认任务').firstOrNull;
      return match != null &&
              match.status == AssistantTaskViewStatus.awaitingUser &&
              runs.mainTurnForGroup(match.task.groupId)?.phase ==
                  AgentRunPhase.suspended
          ? match
          : null;
    });
    expect(waiting.canCancel, isTrue);
    expect(await service.cancelTask(waiting.task.id), isTrue);
    final cancelled = (await service.find(waiting.task.id))!;
    expect(cancelled.status, AssistantTaskViewStatus.interrupted);
    expect(cancelled.canRetry, isTrue);

    planner.completeRetryDirectly = true;
    expect(await service.retryTask(waiting.task.id), isTrue);
    final retried = await _waitFor(() async {
      final view = (await service.find(waiting.task.id))!;
      return view.status == AssistantTaskViewStatus.completed &&
              runs.mainTurnForGroup(waiting.task.groupId) == null
          ? view
          : null;
    });
    expect(retried.status, AssistantTaskViewStatus.completed);
    expect(
      (await service.readResult(waiting.task.id))?.resultText,
      '重试后已完成确认任务。',
    );
  });
}

SessionRuntimeConfig _runtime(int groupId) => SessionRuntimeConfig(
      groupId: groupId,
      providerId: _providerId,
      modelId: _modelId,
      providerStyle: ChatTurnProviderStyle.openaiChatCompletions,
    );

Future<AssistantTaskView> _waitForTask(AssistantTaskService service,
    bool Function(AssistantTaskView) matches) =>
    _waitFor(() async {
      final item = (await service.list()).single;
      return matches(item) ? item : null;
    });

Future<T> _waitFor<T>(Future<T?> Function() probe) async {
  final stop = DateTime.now().add(_waitLimit);
  while (DateTime.now().isBefore(stop)) {
    final value = await probe();
    if (value != null) return value;
    await Future<void>.delayed(const Duration(milliseconds: 15));
  }
  throw StateError('The delegated task did not reach the expected state');
}

ModelTurnDecision _toolCallsDecision(
  List<(String, String, Map<String, dynamic>)> calls,
) =>
    ModelTurnDecision(
      toolCalls: [
        for (final (index, call) in calls.indexed)
          ModelToolCall(
            providerCallId: call.$1,
            toolName: call.$2,
            arguments: call.$3,
            sequence: index,
          ),
      ],
      assistantMessage: null,
      providerStyle: ChatTurnProviderStyle.openaiChatCompletions,
      providerState: {
        'raw_assistant_message': {
          'role': 'assistant',
          'tool_calls': [
            for (final call in calls)
              {
                'id': call.$1,
                'type': 'function',
                'function': {
                  'name': call.$2,
                  'arguments': jsonEncode(call.$3),
                },
              },
          ],
        },
      },
      isTerminal: false,
    );

ModelTurnDecision _answerDecision(String text) => ModelTurnDecision(
      toolCalls: const [],
      assistantMessage: text,
      providerStyle: ChatTurnProviderStyle.openaiChatCompletions,
      providerState: {
        'raw_assistant_message': {'role': 'assistant', 'content': text},
      },
      isTerminal: true,
    );

class _ScriptedPlanner extends BaseLLM {
  _ScriptedPlanner(this.storage);

  final DatabaseHelper storage;
  final workerStarted = Completer<int>();
  final releaseWorker = Completer<void>();
  final _plannedTurns = <int>{};
  final _roundByTurn = <int, int>{};
  final observedReadbackOutputs = <String>[];
  late int homeGroupId;
  String homeDisplayName = defaultAssistantDisplayName;
  int? taskId;
  List<int> taskIds = const [];
  bool completeRetryDirectly = false;

  @override
  Map<String, dynamic> get config => const {};

  @override
  String getModelName(ChatConfig config) => _modelId;

  @override
  Future<String> summarizeConversation(List<ChatMessage> messages) async => '';

  @override
  Future<ModelTurnDecision?> planTurnDecision({
    required List<PlannerContextCarrier> carriers,
    required ChatTurnProviderStyle activeApiStyle,
    required bool currentTurnRunning,
    required ChatConfig config,
    required List<PlannerToolOption> availableTools,
    void Function(LlmRetryProgress progress)? onRetryScheduled,
  }) async {
    final run = config.run!;
    if (run.groupId == homeGroupId) {
      expect(config.systemPrompt, contains(_profileMarkdown));
      expect(config.systemPrompt,
          contains('Your configured display name is "$homeDisplayName"'));
    } else {
      expect(config.systemPrompt, isNot(contains(_profileMarker)));
      expect(
          config.systemPrompt, isNot(contains('Your configured display name')));
      for (final carrier in carriers) {
        final text = switch (carrier) {
          SyntheticCarrier(:final content) => content,
          RawAssistantCarrier(:final rawJson) => jsonEncode(rawJson),
        };
        expect(text, isNot(contains(_profileMarker)));
        expect(text, isNot(contains(_renamedAssistant)));
      }
    }
    final turn = (await storage.getTurn(run.turnId!))!;
    final firstRound = _plannedTurns.add(turn.id!);
    final round = (_roundByTurn[turn.id!] ?? 0) + 1;
    _roundByTurn[turn.id!] = round;
    final tools = availableTools.map((tool) => tool.name).toSet();
    switch (turn.userInput) {
      case _delegate:
        expect(tools, contains(DelegateAssistantTaskToolHandler.name));
        return firstRound
            ? _call('delegate-new', DelegateAssistantTaskToolHandler.name,
                const {'title': '整理材料', 'prompt': _workerInput})
            : _answer(_assistantReceipt);
      case _followUp:
        expect(tools, contains(ContinueAssistantTaskToolHandler.name));
        return firstRound
            ? _call('delegate-update', ContinueAssistantTaskToolHandler.name,
                {'taskId': taskId, 'prompt': _workerFollowUp})
            : _answer(_assistantReceipt);
      case _needQuestion:
      case _followUpWhileWaiting:
        expect(tools, contains(ContinueAssistantTaskToolHandler.name));
        return firstRound
            ? _call(
                'delegate-${turn.id}', ContinueAssistantTaskToolHandler.name, {
                'taskId': taskId,
                'prompt': turn.userInput == _needQuestion
                    ? _workerAsk
                    : _discardedInput,
              })
            : _answer(_assistantReceipt);
      case _quick:
        return _answer('四。');
      case _workerInput:
        expect(tools, {'ask_user_question'});
        workerStarted.complete(run.groupId);
        await releaseWorker.future;
        return _answer(_workerAnswer);
      case _workerFollowUp:
        expect(tools, {'ask_user_question'});
        final priorAnswers = carriers
            .whereType<RawAssistantCarrier>()
            .map((carrier) => carrier.rawJson['content']);
        expect(priorAnswers, contains(_workerAnswer));
        expect(priorAnswers, isNot(contains('四。')));
        final userInputs = carriers
            .whereType<SyntheticCarrier>()
            .where((carrier) => carrier.role == SyntheticRole.user)
            .map((carrier) => carrier.content);
        expect(userInputs, containsAllInOrder([_workerInput, _workerFollowUp]));
        expect(userInputs, isNot(contains(_delegate)));
        return _answer(_workerFollowUpAnswer);
      case _workerAsk:
        expect(tools, {'ask_user_question'});
        return _call('ask-format', 'ask_user_question', const {
          'questions': [
            {
              'id': 'format',
              'header': '格式',
              'question': '希望使用哪种格式？',
              'multiSelect': false,
              'options': [
                {'label': '列表', 'description': '逐条列出说明'},
                {'label': '段落', 'description': '用段落概述'},
              ],
            },
          ],
        });
      case '同时调研方案A和方案B':
        expect(tools, contains(GetAssistantTaskResultToolHandler.name));
        return round == 1
            ? _toolCallsDecision([
                ('call-a', DelegateAssistantTaskToolHandler.name,
                    const {'title': _taskATitle, 'prompt': _taskAInput}),
                ('call-b', DelegateAssistantTaskToolHandler.name,
                    const {'title': _taskBTitle, 'prompt': _taskBInput}),
              ])
            : _answer(_assistantReceipt);
      case _taskAInput:
        expect(tools, isNot(contains(GetAssistantTaskResultToolHandler.name)));
        return _answer(_taskAAnswer);
      case _taskBInput:
        expect(tools, isNot(contains(GetAssistantTaskResultToolHandler.name)));
        return _answer(_taskBAnswer);
      case _synthesizePrompt:
        if (round == 1) {
          return _toolCallsDecision(
              [('list-all', ListAssistantTasksToolHandler.name, const {})]);
        }
        if (round == 2) {
          return _toolCallsDecision([
            ('read-a', GetAssistantTaskResultToolHandler.name,
                {'taskId': taskIds[0]}),
            ('read-b', GetAssistantTaskResultToolHandler.name,
                {'taskId': taskIds[1]}),
          ]);
        }
        for (final carrier in carriers.whereType<SyntheticCarrier>()) {
          if (carrier.content.contains(_taskAAnswer)) {
            observedReadbackOutputs.add(_taskAAnswer);
          }
          if (carrier.content.contains(_taskBAnswer)) {
            observedReadbackOutputs.add(_taskBAnswer);
          }
        }
        return _answer(_synthesizedAnswer);
      case '交办需要确认的任务':
        return round == 1
            ? _toolCallsDecision([
                ('call-wait', DelegateAssistantTaskToolHandler.name,
                    const {'title': '需确认任务', 'prompt': '执行需确认任务'}),
              ])
            : _answer(_assistantReceipt);
      case '执行需确认任务':
        if (completeRetryDirectly) return _answer('重试后已完成确认任务。');
        return _toolCallsDecision([
          ('ask-confirm', 'ask_user_question', const {
            'questions': [
              {
                'id': 'confirm',
                'header': '确认',
                'question': '是否继续？',
                'multiSelect': false,
                'options': [
                  {'label': '继续', 'description': '按默认继续'},
                ],
              },
            ],
          }),
        ]);
    }
    throw StateError('Unexpected test turn: ${turn.userInput}');
  }

  ModelTurnDecision _call(
          String callId, String toolName, Map<String, dynamic> arguments) =>
      _toolCallsDecision([(callId, toolName, arguments)]);

  ModelTurnDecision _answer(String text) => _answerDecision(text);
}
