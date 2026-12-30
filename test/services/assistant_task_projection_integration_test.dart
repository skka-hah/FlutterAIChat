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
const _renamedAssistant = '星澜';
const _profileMarker = 'assistant-home-only-profile-marker';
const _profileMarkdown = '# Preferences\n\n- $_profileMarker';
const _providerId = 'assistant-test-provider';
const _modelId = 'assistant-test-model';
const _waitLimit = Duration(seconds: 6);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test('assistant queues follow-ups and settles them when the worker stops',
      () async {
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
    await profileStore.save(_profileMarkdown,
        expectedRevision: (await profileStore.read()).revision);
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
    final planner = _ScriptedPlanner(storage);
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
      runs: runs,
      dispatch: ({required groupId, required requestId, required prompt}) =>
          (container.read(chatSendCoordinatorProvider)
                  as DefaultChatSendCoordinator)
              .sendAssistantTask(
                  groupId: groupId, requestId: requestId, prompt: prompt),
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
              String? title,
              int? taskId,
            }) async {
              final accepted = await service.delegate(
                assistantGroupId: groupId,
                sourceTurnId: owner.turnId!,
                callId: requestId,
                prompt: prompt,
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
    addTearDown(() {
      if (!planner.releaseWorker.isCompleted) planner.releaseWorker.complete();
    });

    final home = await service.openHome();
    final homeId = home.id!;
    planner.homeGroupId = homeId;
    final runtime = _runtime(homeId);
    await storage.insertSessionRuntimeConfig(runtime);
    container.read(currentGroupProvider.notifier).state = home;
    container.read(currentSessionRuntimeConfigProvider.notifier).state =
        runtime;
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
}

SessionRuntimeConfig _runtime(int groupId) => SessionRuntimeConfig(
      groupId: groupId,
      providerId: _providerId,
      modelId: _modelId,
      providerStyle: ChatTurnProviderStyle.openaiChatCompletions,
    );

Future<AssistantTaskView> _waitForTask(AssistantTaskService service,
    bool Function(AssistantTaskView) matches) async {
  final stop = DateTime.now().add(_waitLimit);
  while (DateTime.now().isBefore(stop)) {
    final item = (await service.list()).single;
    if (matches(item)) return item;
    await Future<void>.delayed(const Duration(milliseconds: 15));
  }
  throw StateError('The delegated task did not reach the expected state');
}

class _ScriptedPlanner extends BaseLLM {
  _ScriptedPlanner(this.storage);

  final DatabaseHelper storage;
  final workerStarted = Completer<int>();
  final releaseWorker = Completer<void>();
  final _plannedTurns = <int>{};
  late int homeGroupId;
  String homeDisplayName = defaultAssistantDisplayName;
  int? taskId;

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
    }
    throw StateError('Unexpected test turn');
  }

  ModelTurnDecision _call(
          String callId, String toolName, Map<String, dynamic> arguments) =>
      ModelTurnDecision(
        toolCalls: [
          ModelToolCall(
            providerCallId: callId,
            toolName: toolName,
            arguments: arguments,
            sequence: 0,
          ),
        ],
        assistantMessage: null,
        providerStyle: ChatTurnProviderStyle.openaiChatCompletions,
        providerState: {
          'raw_assistant_message': {
            'role': 'assistant',
            'tool_calls': [
              {
                'id': callId,
                'type': 'function',
                'function': {
                  'name': toolName,
                  'arguments': jsonEncode(arguments),
                },
              },
            ],
          },
        },
        isTerminal: false,
      );

  ModelTurnDecision _answer(String text) => ModelTurnDecision(
        toolCalls: const [],
        assistantMessage: text,
        providerStyle: ChatTurnProviderStyle.openaiChatCompletions,
        providerState: {
          'raw_assistant_message': {'role': 'assistant', 'content': text},
        },
        isTerminal: true,
      );
}
