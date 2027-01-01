import 'dart:async';
import 'dart:io';

import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/models/agent/chat_turn_step.dart';
import 'package:ai_chat/models/agent/model_turn_decision.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/models/llm/api_protocol_resolver.dart';
import 'package:ai_chat/models/llm/llm_provider_config.dart';
import 'package:ai_chat/models/llm/llm_provider_model.dart';
import 'package:ai_chat/models/session/session_runtime_config.dart';
import 'package:ai_chat/providers/assistant_task_providers.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/providers/memory_providers.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/assistant_task_repository.dart';
import 'package:ai_chat/repositories/chat_event_repository.dart';
import 'package:ai_chat/repositories/chat_turn_repository.dart';
import 'package:ai_chat/repositories/chat_turn_step_repository.dart';
import 'package:ai_chat/repositories/llm_local_defaults.dart';
import 'package:ai_chat/repositories/session_context_snapshot_repository.dart';
import 'package:ai_chat/services/agent_planner_service.dart';
import 'package:ai_chat/services/agent_run_manager.dart';
import 'package:ai_chat/services/assistant_task_service.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_budget_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_discovery_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_host_adapters.dart';
import 'package:ai_chat/services/file_tools/file_tool_path_policy.dart';
import 'package:ai_chat/services/file_tools/file_tool_read_formatter.dart';
import 'package:ai_chat/services/file_tools/file_tool_root_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_session_guard.dart';
import 'package:ai_chat/services/file_tools/file_tool_write_service.dart';
import 'package:ai_chat/services/memory/memory_store.dart';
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

import '../testing/fakes/fake_base_llm.dart';

const _providerId = 'assistant-worker-memory-provider';
const _modelId = 'assistant-worker-memory-model';
const _waitLimit = Duration(seconds: 10);

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test(
      'delegated worker recalls saved memory read-only and respects assistant home memory pause',
      () async {
    final filename =
        'assistant-worker-memory-${DateTime.now().microsecondsSinceEpoch}.db';
    final storage = DatabaseHelper(databaseName: filename);
    final db = await storage.database;
    addTearDown(() async {
      await db.close();
      await databaseFactory
          .deleteDatabase(path.join(await getDatabasesPath(), filename));
    });
    final memoryRoot =
        await Directory.systemTemp.createTemp('assistant-worker-memory-');
    addTearDown(() => memoryRoot.delete(recursive: true));
    final rootService = FileToolRootService(rootDirectory: memoryRoot);
    final guard = FileToolSessionGuard();
    final pathPolicy = FileToolPathPolicy(rootService: rootService);
    final memoryStore = MemoryStore(FileToolHostAdapters(
      rootService: rootService,
      sessionGuard: guard,
      pathPolicy: pathPolicy,
      budgetService: const FileToolBudgetService(),
      readFormatter: const FileToolReadFormatter(),
      discoveryService: FileToolDiscoveryService(
        rootService: rootService,
        pathPolicy: pathPolicy,
      ),
      writeService: FileToolWriteService(
        rootService: rootService,
        sessionGuard: guard,
      ),
    ));
    await memoryStore.save(
      name: '口味',
      description: '餐食偏好',
      type: 'user',
      text: '少放盐',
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
    await settings.saveMemoryAccess(recall: true, save: true);

    final turns = ChatTurnRepository(storage);
    final steps = ChatTurnStepRepository(storage);
    final events = ChatEventRepository(storage);
    final runs = AgentRunManager(maxConcurrentRuns: 2);
    var seenWorkerContext = '';
    var memorySaveDecisionCalls = 0;
    final llm = FakeBaseLLM(
      modelName: _modelId,
      onPlanTurnDecision: (call) async {
        if (!call.currentTurnRunning && call.availableTools.isEmpty) {
          if (call.config.systemPrompt.contains('Select up to two')) {
            return const ModelTurnDecision(
              toolCalls: [],
              assistantMessage: '{"ignore":false,"ids":[0]}',
              providerState: {},
              isTerminal: true,
            );
          }
          memorySaveDecisionCalls++;
          return const ModelTurnDecision(
            toolCalls: [],
            assistantMessage:
                '{"id":null,"name":"忌口","description":"餐食","type":"user","text":"不吃香菜"}',
            providerState: {},
            isTerminal: true,
          );
        }
        seenWorkerContext = call.carriers
            .whereType<SyntheticCarrier>()
            .map((carrier) => carrier.content)
            .join('\n');
        return const ModelTurnDecision(
          toolCalls: [],
          assistantMessage: '建议清蒸鲈鱼配清炒时蔬。',
          providerStyle: ChatTurnProviderStyle.openaiChatCompletions,
          providerState: {
            'raw_assistant_message': {
              'role': 'assistant',
              'content': '建议清蒸鲈鱼配清炒时蔬。',
            },
          },
          isTerminal: true,
        );
      },
    );
    final chatService = ChatService(llm: llm);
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
      memoryStoreProvider.overrideWithValue(memoryStore),
      chatServiceProvider.overrideWith((ref) => chatService),
      turnHarnessFactoryProvider.overrideWith((ref) => (groupId) {
            final policy = ToolPolicyService(repository: settings);
            final registry =
                ToolRuntimeRegistry(handlers: [AskUserQuestionToolHandler()]);
            return TurnHarness(
              plannerService: AgentPlannerService(
                llm: llm,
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
    final homeTurnId = await turns.createTurn(ChatTurn(
      groupId: homeId,
      status: ChatTurnStatus.running,
      providerStyle: ChatTurnProviderStyle.openaiChatCompletions,
      userInput: '帮我安排晚餐',
    ));

    // 1. Worker recalls saved note read-only and never forms new memories.
    final delegateStepId = await steps.createStep(ChatTurnStep(
      turnId: homeTurnId,
      stepIndex: 0,
      toolName: DelegateAssistantTaskToolHandler.name,
      toolArgsJson: const {'title': '晚餐建议'},
      status: ChatTurnStepStatus.running,
    ));
    final accepted = await service.delegate(
      assistantGroupId: homeId,
      sourceTurnId: homeTurnId,
      callId: '$homeTurnId:$delegateStepId',
      prompt: '推荐晚餐菜单，记住我以后不吃香菜',
      title: '晚餐建议',
      ownsExecution: () => true,
      newTaskRuntime: SessionRuntimeConfig(
        groupId: homeId,
        providerId: _providerId,
        modelId: _modelId,
        providerStyle: ChatTurnProviderStyle.openaiChatCompletions,
      ),
    );
    await _waitForTaskSettled(
      service,
      runs,
      accepted.taskId,
      (item) => item.status == AssistantTaskViewStatus.completed,
    );
    expect(seenWorkerContext, contains('少放盐'));
    expect(memorySaveDecisionCalls, 0);
    expect((await memoryStore.list()).map((t) => t.text), ['少放盐']);

    // 2. Pausing memory on the assistant home group disables worker recall too.
    await container.read(memoryPausedProvider(homeId).notifier).setPaused(true);
    seenWorkerContext = '';
    final continueStepId = await steps.createStep(ChatTurnStep(
      turnId: homeTurnId,
      stepIndex: 1,
      toolName: ContinueAssistantTaskToolHandler.name,
      toolArgsJson: {'taskId': accepted.taskId},
      status: ChatTurnStepStatus.running,
    ));
    await service.delegate(
      assistantGroupId: homeId,
      sourceTurnId: homeTurnId,
      callId: '$homeTurnId:$continueStepId',
      taskId: accepted.taskId,
      prompt: '再推荐一个汤',
      ownsExecution: () => true,
    );
    await _waitForTaskSettled(
      service,
      runs,
      accepted.taskId,
      (item) =>
          item.status == AssistantTaskViewStatus.completed &&
          item.task.latestPrompt == '再推荐一个汤',
    );
    expect(seenWorkerContext, isNot(contains('少放盐')));
    expect(memorySaveDecisionCalls, 0);
  });
}

Future<AssistantTaskView> _waitForTaskSettled(
  AssistantTaskService service,
  AgentRunManager runs,
  int taskId,
  bool Function(AssistantTaskView) matches,
) async {
  final done = Completer<AssistantTaskView>();
  Future<void> check() async {
    if (done.isCompleted) return;
    final view = await service.find(taskId);
    if (view == null || !matches(view)) return;
    final active = runs.mainTurnForGroup(view.task.groupId);
    if (active != null) {
      unawaited(active.done.then((_) => check()));
      return;
    }
    if (!done.isCompleted) done.complete(view);
  }

  void onChange() => unawaited(check());
  service.addListener(onChange);
  try {
    await check();
    return await done.future.timeout(_waitLimit);
  } finally {
    service.removeListener(onChange);
  }
}
