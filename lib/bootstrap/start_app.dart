import 'dart:async';
import 'package:ai_chat/models/chat_turn.dart';

import 'package:ai_chat/bootstrap/app_bootstrap_scope.dart';
import 'package:ai_chat/bootstrap/app_runtime.dart';
import 'package:ai_chat/bootstrap/bootstrap_startup_probe.dart';
import 'package:ai_chat/bootstrap/product_composition.dart';
import 'package:ai_chat/bootstrap/runtime_host_services.dart';
import 'package:ai_chat/constants/route_constant.dart';
import 'package:ai_chat/pages/component_motion_debug_page.dart';
import 'package:ai_chat/pages/debug_hub_page.dart';
import 'package:ai_chat/pages/layout_debug_page.dart';
import 'package:ai_chat/pages/webview_debug_page.dart';
import 'package:ai_chat/pages/test_page.dart';
import 'package:ai_chat/pages/chat_page.dart';
import 'package:ai_chat/pages/settings_page.dart';
import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/models/llm/llm_factory.dart';
import 'package:ai_chat/models/llm/llm_config.dart';
import 'package:ai_chat/models/llm/base_llm.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/providers/deep_wiki_connection_provider.dart';
import 'package:ai_chat/providers/remote_mcp_providers.dart';
import 'package:ai_chat/providers/personal_task_chat_delivery_provider.dart';
import 'package:ai_chat/services/personal_task_worker.dart';
import 'package:ai_chat/services/personal_task_service.dart';
import 'package:ai_chat/repositories/personal_task_repository.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/artifact_repository.dart';
import 'package:ai_chat/repositories/chat_event_repository.dart';
import 'package:ai_chat/repositories/chat_turn_repository.dart';
import 'package:ai_chat/repositories/chat_recovery_repository.dart';
import 'package:ai_chat/repositories/chat_turn_step_repository.dart';
import 'package:ai_chat/repositories/session_context_snapshot_repository.dart';
import 'package:ai_chat/storage/chat_storage.dart';
import 'package:ai_chat/storage/chat_storage_factory.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/theme/app_theme_controller.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/theme/app_ui_font_option.dart';
import 'package:ai_chat/utils/logger.dart';
import 'package:ai_chat/models/agent/agent_loop_limits.dart';
import 'package:ai_chat/models/agent/read_only_subagent.dart';
import 'package:ai_chat/services/agent_planner_service.dart';
import 'package:ai_chat/services/answer_ui/host_answer_ui_engine.dart';
import 'package:ai_chat/services/prompt/deferred_tool_summary_builder.dart';
import 'package:ai_chat/services/prompt/prompt_builder_service.dart';
import 'package:ai_chat/services/agent_run_manager.dart';
import 'package:ai_chat/services/assistant_worker_capabilities.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/chat_trace_recorder.dart';
import 'package:ai_chat/services/default_tool_adapters.dart';
import 'package:ai_chat/services/location/host_location_service.dart';
import 'package:ai_chat/services/model_budget_registry.dart';
import 'package:ai_chat/services/model_capability_resolver.dart';
import 'package:ai_chat/services/model_capability_sources/anthropic_model_capability_source.dart';
import 'package:ai_chat/services/model_capability_sources/deepseek_model_capability_source.dart';
import 'package:ai_chat/services/model_capability_sources/gemini_model_capability_source.dart';
import 'package:ai_chat/services/read_only_subagent_runner.dart';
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
import 'package:ai_chat/services/vision/host_vision_service.dart';
import 'package:ai_chat/services/web_search/web_search_cache.dart';
import 'package:ai_chat/services/web_search/web_search_router.dart';
import 'package:ai_chat/services/workspace/workspace_runtime_service.dart';
import 'package:ai_chat/services/workspace/workspace_tool_host_adapters.dart';
import 'package:ai_chat/services/attachments/image_picker_chat_attachment_picker_service.dart';
import 'package:ai_chat/services/skills/github_skill_fetcher.dart';
import 'package:ai_chat/services/skills/explicit_skill_invocation_parser.dart';
import 'package:ai_chat/services/skills/github_skill_source_resolver.dart';
import 'package:ai_chat/tools/adapters/tool_host_adapters.dart';
import 'package:ai_chat/tools/core/tool_handler.dart';
import 'package:ai_chat/tools/default_tool_runtime_registry.dart';
import 'package:ai_chat/tools/handlers/artifact_source_publisher.dart';
import 'package:ai_chat/tools/handlers/assistant_task_tool_handlers.dart';
import 'package:ai_chat/tools/handlers/create_artifact_guideline_tool_handler.dart';
import 'package:ai_chat/tools/handlers/create_artifact_tool_handler.dart';
import 'package:ai_chat/tools/handlers/create_personal_task_tool_handler.dart';
import 'package:ai_chat/tools/handlers/create_skill_tool_handler.dart';
import 'package:ai_chat/tools/handlers/deep_wiki_structure_tool_handler.dart';
import 'package:ai_chat/tools/handlers/remote_mcp_tool_handler.dart';
import 'package:ai_chat/tools/handlers/delegate_readonly_tool_handler.dart';
import 'package:ai_chat/tools/handlers/update_assistant_personality_tool_handler.dart';
import 'package:ai_chat/models/llm/api_protocol_resolver.dart';
import 'package:ai_chat/models/session/session_runtime_config.dart';
import 'package:ai_chat/models/session/turn_model_binding.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Mounts the chosen product before initialization or the first frame.
void startApp({
  List<Override> overrides = const [],
  bool enablePersonalAssistant = false,
}) {
  LucideIcons.forceCompileTimeTreeShaking();
  WidgetsFlutterBinding.ensureInitialized();
  final startupProbe = BootstrapStartupProbe()..mark('bootstrap.start');
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarDividerColor: Colors.transparent,
    ),
  );

  runApp(
    AppBootstrapScope<AppRuntime>(
      overrides: overrides,
      initializeRuntime: (container) =>
          _initializeRuntime(container, enablePersonalAssistant),
      startupProbe: startupProbe,
      child: const _RootApp(),
    ),
  );
}

Future<AppRuntime> _initializeRuntime(
    ProviderContainer container, bool enablePersonalAssistant) async {
  await Logger.initialize();
  final preferences = await SharedPreferences.getInstance();
  final settingsRepository = AppSettingsRepository(preferences);
  // Public reference data must never delay startup or include credentials.
  unawaited(settingsRepository.modelsDevCatalog.refresh());
  final storage = _createChatStorage(preferences);
  await storage.testDatabaseConnection();
  final chatCompletionsAdapterType =
      await settingsRepository.getChatCompletionsAdapterType();
  ({BaseLLM llm, SessionTokenBudgetService budget}) createModelServices() {
    final modelBudgetRegistry = ModelBudgetRegistry();
    final modelCapabilityResolver = ModelCapabilityResolver(
      settingsRepository: settingsRepository,
      budgetRegistry: modelBudgetRegistry,
      providerSources: [
        AnthropicModelCapabilitySource(),
        DeepSeekModelCapabilitySource(),
        GeminiModelCapabilitySource(),
      ],
    );
    final llm = LLMFactory.createLLM(
      LLMType.configurable,
      settingsRepository: settingsRepository,
      chatCompletionsAdapterType: chatCompletionsAdapterType,
      modelCapabilityResolver: modelCapabilityResolver,
    );
    return (
      llm: llm,
      budget: SessionTokenBudgetService(
        modelBudgetRegistry: modelBudgetRegistry,
        modelCapabilityResolver: modelCapabilityResolver,
      )
    );
  }

  final chatAttachmentPickerService = ImagePickerChatAttachmentPickerService();
  final runtimeAwareWorkspaceService = WorkspaceRuntimeService(
    storage: storage,
    currentGroupReader: () => container.read(currentGroupProvider),
    currentGroupWriter: (group) {
      container.read(currentGroupProvider.notifier).state = group;
    },
    groupsReader: () => container.read(groupsProvider),
    groupsWriter: (groups) {
      container.read(groupsProvider.notifier).setGroups(groups);
    },
  );
  final traceRecorder = ChatTraceRecorder();
  final turnRepository = ChatTurnRepository(storage);
  final eventRepository = ChatEventRepository(storage);
  final checkpoints = await turnRepository.interruptAbandonedTurns(
    recovery: ChatRecoveryRepository(preferences),
  );
  final runManager = container.read(agentRunManagerProvider);
  final assistant = await buildRuntimeAssistantTaskService(
    enabled: enablePersonalAssistant,
    storage: storage,
    turns: turnRepository,
    events: eventRepository,
    runs: runManager,
    dispatch: ({
      required groupId,
      required requestId,
      required prompt,
      attachments = const [],
    }) async {
      final coordinator = container.read(chatSendCoordinatorProvider);
      if (coordinator is! DefaultChatSendCoordinator) {
        throw StateError('Local assistant dispatch is unavailable');
      }
      await coordinator.sendAssistantTask(
        groupId: groupId,
        requestId: requestId,
        prompt: prompt,
        attachments: attachments,
      );
    },
  );
  final assistantProfile = buildRuntimeAssistantProfileStore(
    isWeb: kIsWeb,
    assistant: assistant,
    preferences: preferences,
  );
  PersonalTaskService? personalTaskService;
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
    await registerPersonalTaskWorkerHost(
      settings: settingsRepository,
      runs: runManager,
      onFinished: (groupId, resultTurnId) async {
        if (!container.read(isBootstrapReadyProvider)) return;
        try {
          if (resultTurnId != null) {
            await container
                .read(personalTaskChatDeliveryProvider)
                .publish(groupId: groupId, turnId: resultTurnId);
          }
        } catch (_) {
          Logger.w('PersonalTask', 'Could not project a saved task result');
        } finally {
          final coordinator = container.read(chatSendCoordinatorProvider);
          if (coordinator is DefaultChatSendCoordinator) {
            unawaited(coordinator
                .resumeQueuedAfterScheduledTask(groupId)
                .catchError((Object _) {
              Logger.w('PersonalTask', 'Could not resume queued chat input');
            }));
          }
        }
      },
    );
    if (storage is DatabaseHelper) {
      personalTaskService = await PersonalTaskService.startIfSupported(
        repository: PersonalTaskRepository(storage),
      );
    }
  }
  final hostServices = await buildRuntimeHostServices(
    isWeb: kIsWeb,
    storage: storage,
    settingsRepository: settingsRepository,
    supportsPersonalTaskScheduling: personalTaskService != null,
  );
  for (final turn in checkpoints) {
    runManager.restoreSuspendedTurn(groupId: turn.groupId, turnId: turn.id!);
    if (turn.status == ChatTurnStatus.awaitingToolConfirmation) {
      container
          .read(chatSendStateForGroupProvider(turn.groupId).notifier)
          .setPhase(ChatSendPhase.awaitingConfirmation);
    }
  }
  final turnStepRepository = ChatTurnStepRepository(storage);
  final webSearchCache = WebSearchCache();
  // Shared host capability singletons preserve cross-turn single-flight
  // interactive locking (location) and FIFO inference serialization (vision).
  final supportsMobileHostLocation = !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);
  final hostLocationService =
      supportsMobileHostLocation ? HostLocationService() : null;
  final hostVisionService =
      HostVisionService.platformSupported ? HostVisionService() : null;
  // Warm up optional product tool providers during bootstrap (no-op in Standard).
  container.read(productToolHandlersProvider);

  TurnHarness createTurnHarness(int groupId) {
    final (:llm, :budget) = createModelServices();
    final artifactRepository = ArtifactRepository(storage);
    final createArtifactGuidelineHandler = CreateArtifactGuidelineToolHandler(
      activeThemeSpecProvider: () {
        final storedThemeId = settingsRepository.getThemeIdSync();
        final baseTheme = AppThemeSpec.resolveById(storedThemeId ?? '') ??
            AppThemeSpec.claude();
        final storedFontId = settingsRepository.getUiFontIdSync();
        final resolvedFont = storedFontId == null
            ? null
            : AppUiFontOption.resolveById(storedFontId);
        return resolvedFont == null
            ? baseTheme
            : baseTheme.withUiFontFamily(resolvedFont.fontFamily);
      },
    );
    // Bind once. A queued operation cannot inherit a later run in this group.
    final owner = runManager.mainTurnForGroup(groupId);
    bool ownsExecution() =>
        owner?.phase == AgentRunPhase.running &&
        identical(runManager.mainTurnForGroup(groupId), owner);
    bool ownsTaskExecution() =>
        ownsExecution() && owner?.isCancellationRequested == false;
    final assistantHome = assistant != null && assistant.homeGroupId == groupId;
    Future<AssistantTaskReceipt> submitAssistantTask({
      required String requestId,
      required String prompt,
      required LLMConfig model,
      required bool Function() ownsExecution,
      bool includeAttachments = true,
      String? title,
      int? taskId,
    }) async {
      final binding = TurnModelBinding.capture(model, primary: true);
      if (assistant == null || (taskId == null && binding == null)) {
        throw StateError('Assistant task model is unavailable');
      }
      final receipt = await assistant.delegate(
        assistantGroupId: groupId,
        sourceTurnId: owner!.turnId!,
        callId: requestId,
        prompt: prompt,
        includeAttachments: includeAttachments,
        title: title,
        taskId: taskId,
        ownsExecution: ownsExecution,
        newTaskRuntime: binding == null
            ? null
            : SessionRuntimeConfig(
                groupId: groupId,
                providerId: binding.providerId,
                modelId: binding.modelId,
                providerStyle: binding.style.toChatTurnProviderStyle(),
                reasoningEffort: binding.reasoningEffort,
              ),
      );
      return AssistantTaskReceipt(
          taskId: receipt.taskId, title: receipt.title, queued: receipt.queued);
    }

    final tasks = personalTaskService;
    final consumedSkillApprovals = <String>{};
    final deepWikiHandler = kIsWeb || owner == null || groupId <= 0
        ? null
        : DeepWikiStructureToolHandler(
            connection: container.read(deepWikiConnectionProvider),
            ownerActive: ownsExecution,
            ownerCancellation: owner.cancellationRequested,
          );
    final remoteMcpHandlers = kIsWeb || owner == null || groupId <= 0
        ? const <RemoteMcpToolHandler>[]
        : container.read(remoteMcpManagerProvider).buildToolHandlers(
              ownerActive: ownsExecution,
              ownerCancellation: owner.cancellationRequested,
            );
    final remoteMcpHandlersByName = {
      for (final handler in remoteMcpHandlers) handler.runtimeToolName: handler,
    };
    final productToolsFactory = container.read(productToolHandlersProvider);
    final productTurnCleanup = container.read(productTurnCleanupProvider);
    final productSessionId = 'group_$groupId';
    final productRunId = owner == null ? '' : 'run_${owner.runId}';
    final productToolHandlers =
        owner == null || groupId <= 0 || productToolsFactory == null
            ? const <ToolHandler>[]
            : productToolsFactory(
                groupId: groupId,
                sessionId: productSessionId,
                runId: productRunId,
                ownerActive: ownsExecution,
                ownerCancellation: owner.cancellationRequested,
              );
    if (owner != null && groupId > 0 && productTurnCleanup != null) {
      var cleanedUp = false;
      void triggerProductCleanup({required bool cancelled}) {
        if (cleanedUp) return;
        cleanedUp = true;
        unawaited(
          productTurnCleanup(
            sessionId: productSessionId,
            runId: productRunId,
            cancelled: cancelled,
          ).catchError((Object _) {}),
        );
      }

      unawaited(
        owner.cancellationRequested
            .then<void>((_) => triggerProductCleanup(cancelled: true)),
      );
      unawaited(
        owner.done.then<void>(
          (_) => triggerProductCleanup(
            cancelled: owner.isCancellationRequested,
          ),
          onError: (Object _) => triggerProductCleanup(
            cancelled: owner.isCancellationRequested,
          ),
        ),
      );
    }
    final publisher = hostServices.artifactFileStorageService == null
        ? null
        : ArtifactSourcePublisher(
            artifactRepository: artifactRepository,
            fileStorageService: hostServices.artifactFileStorageService!,
            active: ownsExecution,
          );
    final webSearchRouter = WebSearchRouter(
      loadAdditionalConfig: settingsRepository.getAdditionalConfig,
      canStartRequest: ownsExecution,
      cache: webSearchCache,
    );
    final toolExecutor = ToolExecutor(
      chatStorage: storage,
      webSearcher: ({
        required query,
        maxResults,
        includeImages = false,
        options,
      }) =>
          webSearchRouter.search(
            query: query,
            maxResults: maxResults,
            includeImages: includeImages,
            options: options,
          ),
      webpageFetcher: buildDefaultWebpageFetcher(sideModelLlm: llm),
      reminderCreator: buildDefaultReminderCreator(),
      calendarEventCreator: buildDefaultCalendarEventCreator(),
      resultSharer: buildDefaultResultSharer(),
      imageGenerator: buildOpenAIImageGenerator(
        storage: hostServices.chatAttachmentStorageService?.forWorkspace(
          () async => (await storage.getGroupById(groupId))?.workspaceId,
        ),
      ),
    );
    final fileTools =
        container.read(fileToolHostAdaptersForGroupProvider(groupId));
    final isAssistantWorkerGroup = assistant?.isWorkerGroup(groupId) == true;
    final toolPolicyService = ToolPolicyService(
      repository: settingsRepository,
      isDeepWikiAvailable: deepWikiHandler?.isAvailable,
      isDynamicToolAvailable: (toolName) async =>
          await remoteMcpHandlersByName[toolName]?.isAvailable() ?? false,
    );
    final chatRegistry = buildDefaultToolRuntimeRegistry(
      toolExecutor: toolExecutor,
      skillRuntimeService: hostServices.skillRuntimeService,
      appSettingsRepository: settingsRepository,
      enableDeferredToolDiscovery: true,
      toolPolicyService: toolPolicyService,
      runtimePlatformProvider: _resolveRuntimePlatform,
      createArtifactGuidelineHandler: createArtifactGuidelineHandler,
      createArtifactHandler: publisher == null
          ? null
          : CreateArtifactToolHandler.withPublisher(publisher),
      applicationPublisher: publisher,
      hostLocationService: isAssistantWorkerGroup ? null : hostLocationService,
      supportsLocation:
          isAssistantWorkerGroup ? false : supportsMobileHostLocation,
      hostVisionService: hostVisionService,
      supportsVision: HostVisionService.platformSupported,
      deepWikiStructureHandler: deepWikiHandler,
      remoteMcpHandlers: remoteMcpHandlers,
      extraHandlers: productToolHandlers,
      delegateAssistantTaskHandler: !assistantHome
          ? null
          : DelegateAssistantTaskToolHandler(
              ownsExecution: ownsTaskExecution,
              delegate: submitAssistantTask,
            ),
      continueAssistantTaskHandler: !assistantHome
          ? null
          : ContinueAssistantTaskToolHandler(
              ownsExecution: ownsTaskExecution,
              delegate: submitAssistantTask,
            ),
      listAssistantTasksHandler: !assistantHome
          ? null
          : ListAssistantTasksToolHandler(
              ownsExecution: ownsTaskExecution,
              list: ({required limit}) async => [
                for (final item in await assistant.list(limit: limit))
                  AssistantTaskSummary(
                      taskId: item.task.id,
                      title: item.task.title,
                      status: item.status.name),
              ],
            ),
      getAssistantTaskResultHandler: !assistantHome
          ? null
          : GetAssistantTaskResultToolHandler(
              ownsExecution: ownsTaskExecution,
              readResult: ({required taskId}) async {
                final result = await assistant.readResult(taskId);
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
      updateAssistantPersonalityHandler:
          !assistantHome || assistantProfile == null
              ? null
              : UpdateAssistantPersonalityToolHandler(
                  store: assistantProfile,
                  executionOwner: () => owner,
                  ownsExecution: ownsTaskExecution,
                ),
      createPersonalTaskHandler: tasks == null || owner == null || groupId <= 0
          ? null
          : CreatePersonalTaskToolHandler(
              ownsExecution: ownsTaskExecution,
              schedule: ({
                required title,
                required prompt,
                required runAt,
                required recurrence,
                required requestId,
              }) =>
                  tasks.schedule(
                title: title,
                prompt: prompt,
                runAt: runAt,
                recurrence: recurrence,
                requestId: requestId,
                canCreate: ownsTaskExecution,
              ),
            ),
      createSkillHandler: kIsWeb || owner == null || groupId <= 0
          ? null
          : CreateSkillToolHandler(
              installer: hostServices.skillInstallerService,
              consumeApproval: (context) {
                final callId = context.callId;
                return ownsExecution() &&
                    identical(context.localAgentExecution?.run, owner) &&
                    callId != null &&
                    consumedSkillApprovals.add(callId);
              },
            ),
      delegateReadonlyHandler: owner == null || groupId <= 0
          ? null
          : DelegateReadonlyToolHandler(
              manager: runManager,
              supportsWebResearch: true,
              supportsWorkspaceExplore: fileTools != null,
              maxParallel: () async {
                final options = await settingsRepository.getAdditionalConfig();
                return resolveReadOnlySubagentParallelism(
                    options[readOnlySubagentParallelismKey]);
              },
              runChild: (parent, child, task) async {
                final group = await storage.getGroupById(groupId);
                if (group?.isLocal != true || child.isCancellationRequested) {
                  throw StateError('Local subagent owner is unavailable');
                }
                final execution = parent.localAgentExecution!;
                final options = await settingsRepository.getAdditionalConfig();
                final childWebSearchRouter = WebSearchRouter(
                  loadAdditionalConfig: settingsRepository.getAdditionalConfig,
                  canStartRequest: () =>
                      !child.isCancellationRequested &&
                      identical(runManager.mainTurnForGroup(groupId), owner),
                  cache: webSearchCache,
                );
                return runReadOnlySubagent(
                  task: task,
                  child: child,
                  manager: runManager,
                  model: execution.model,
                  sideModel: parent.sideRuntimeConfigOverride,
                  sideModelUnavailable: parent.sideModelUnavailable,
                  modelMode: resolveReadOnlySubagentModelMode(
                      options[readOnlySubagentModelModeKey]),
                  promptLocale: execution.locale,
                  settingsRepository: settingsRepository,
                  fileTools: fileTools,
                  workspace: parent.workspace,
                  webSearcher: ({
                    required query,
                    maxResults,
                    includeImages = false,
                    options,
                  }) =>
                      childWebSearchRouter.search(
                    query: query,
                    maxResults: maxResults,
                    includeImages: includeImages,
                    options: options,
                  ),
                  webpageFetcher: toolExecutor.executeFetchWebpage,
                );
              },
            ),
    );
    final runtimeRegistry = isAssistantWorkerGroup
        ? buildAssistantWorkerToolRegistry(
            chatRegistry: chatRegistry,
            remoteMcpHandlers: remoteMcpHandlers,
          )
        : chatRegistry;
    final platform = _resolveRuntimePlatform();
    final toolCallService = ToolCallService(
      runtimeRegistry: runtimeRegistry,
      traceRecorder: traceRecorder,
      toolExecutor: toolExecutor,
      toolPolicyService: toolPolicyService,
      hostAdapters: ToolHostAdapters(
        fileTools: fileTools,
        workspace: WorkspaceToolHostAdapters(
          resolveWorkspaceForGroup:
              runtimeAwareWorkspaceService.resolveWorkspaceForGroup,
          ensureWorkspaceForLongLivedOutput:
              runtimeAwareWorkspaceService.ensureWorkspaceForLongLivedOutput,
        ),
      ),
    );
    final runChatService = ChatService(llm: llm);
    const deferredSummaryBuilder = DeferredToolSummaryBuilder();
    final runtimeUserContextService = container
        .read(runtimeUserContextServiceProvider)
        .withDeferredToolSummaryProvider(
          (_) => deferredSummaryBuilder.buildSummary(
            definitions: runtimeRegistry.getDefinitionsForPlatform(platform),
            toolPolicyService: toolPolicyService,
          ),
        );
    final sessionContextService = SessionContextService(
      chatTurnRepository: turnRepository,
      chatEventRepository: eventRepository,
      snapshotRepository: SessionContextSnapshotRepository(storage),
      chatStorage: storage,
      contextProjector: SessionContextProjector(),
      tokenBudgetService: budget,
      summaryService: SessionSummaryService(chatService: runChatService),
      chatService: runChatService,
      runtimeUserContextService: runtimeUserContextService,
      settingsRepository: settingsRepository,
    );
    return TurnHarness(
      limits: AgentLoopLimits.localChat,
      explicitSkillParser: ExplicitSkillInvocationParser(
        skillRuntimeService: hostServices.skillRuntimeService,
      ),
      plannerService: AgentPlannerService(
        llm: llm,
        photoResolver: container.read(chatAttachmentHostFileResolverProvider),
        toolPolicyService: toolPolicyService,
        promptBuilder: PromptBuilderService(
          answerUiEngine: container.read(answerUiEngineProvider),
        ),
        answerUiDensityReader: () => container.read(answerUiDensityProvider),
        availableTools: runtimeRegistry.getDefinitionsForPlatform(platform),
        onPlannerRuntimeStream: (entries) {
          final groupId = entries.runtimeMetadata?['streamGroupId'] as int?;
          final runId = entries.runtimeMetadata?['streamRunId'] as int?;
          if (groupId == null || runId == null) return;
          unawaited(
            container
                .read(turnProjectionDispatcherProvider(groupId))
                .dispatchPreviewEvent(
                  entries,
                  runId: runId,
                ),
          );
        },
        onPlannerRequestTrace: (event) {
          final coordinator = container.read(chatSendCoordinatorProvider)
              as DefaultChatSendCoordinator;
          coordinator.recordPlannerRequestTrace(event);
        },
      ),
      turnRepository: turnRepository,
      turnStepRepository: turnStepRepository,
      eventRepository: eventRepository,
      transcriptBuilderService: TranscriptBuilderService(
        eventRepository: eventRepository,
      ),
      turnVerifier: TurnVerifier(),
      toolCallService: toolCallService,
      chatStorage: storage,
      sessionContextService: sessionContextService,
      followUpDispatchQueue:
          container.read(followUpDispatchQueueProvider(groupId)),
    );
  }

  return AppRuntime(
    sharedPreferences: preferences,
    appSettingsRepository: settingsRepository,
    chatStorage: storage,
    chatEventRepository: eventRepository,
    chatAttachmentPickerService: chatAttachmentPickerService,
    chatAttachmentStorageService: hostServices.chatAttachmentStorageService,
    artifactFileStorageService: hostServices.artifactFileStorageService,
    fileToolHostAdapters: hostServices.fileToolAdapters,
    skillStorageService: hostServices.skillStorageService,
    gitHubSkillSourceResolver: const GitHubSkillSourceResolver(),
    gitHubSkillFetcher: GitHubSkillFetcher(),
    skillIndexService: hostServices.skillIndexService,
    skillRuntimeService: hostServices.skillRuntimeService,
    skillInstallerService: hostServices.skillInstallerService,
    traceRecorder: traceRecorder,
    chatService: ChatService(llm: createModelServices().llm),
    createTurnHarness: createTurnHarness,
    personalTaskService: personalTaskService,
    assistantTaskService: assistant,
    assistantProfileStore: assistantProfile,
  );
}

ChatStorage _createChatStorage(SharedPreferences preferences) {
  return ChatStorageFactory.create(preferences);
}

class _RootApp extends ConsumerWidget {
  const _RootApp();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final activeTheme = ref.watch(appThemeControllerProvider);
    final routes = _buildRouteMap();
    return MaterialApp(
      routes: routes,
      initialRoute: _resolveInitialRoute(routes),
      title: 'AI Chat',
      theme: AppTheme.fromSpec(activeTheme),
    );
  }

  Map<String, WidgetBuilder> _buildRouteMap({bool debug = kDebugMode}) {
    return {
      RouteConstant.chatPage: (context) => const ChatPage(title: 'AI Chat'),
      RouteConstant.settingsPage: (context) => const SettingsPage(),
      if (debug) ...{
        RouteConstant.testPage: (context) => const TestPage(),
        RouteConstant.debugHubPage: (context) => const DebugHubPage(),
        RouteConstant.componentMotionDebugPage: (context) =>
            const ComponentMotionDebugPage(),
        RouteConstant.layoutDebugPage: (context) => const LayoutDebugPage(),
        RouteConstant.webviewDebugPage: (context) => const WebviewDebugPage(),
      },
    };
  }
}

String _resolveInitialRoute(Map<String, WidgetBuilder> routes) {
  final routeName = WidgetsBinding.instance.platformDispatcher.defaultRouteName;
  return _resolveInitialRouteName(
    routeName,
    routes.keys,
    currentUri: Uri.base,
  );
}

String _resolveInitialRouteName(String? routeName, Iterable<String> validRoutes,
    {Uri? currentUri}) {
  final normalized = routeName?.trim();
  if (normalized != null &&
      normalized.isNotEmpty &&
      validRoutes.contains(normalized)) {
    return normalized;
  }
  final uriRoute = _routeNameFromUri(currentUri, validRoutes);
  if (uriRoute != null) {
    return uriRoute;
  }
  return RouteConstant.chatPage;
}

String? _routeNameFromUri(Uri? currentUri, Iterable<String> validRoutes) {
  if (currentUri == null) {
    return null;
  }
  final pathCandidate = currentUri.path.trim();
  if (pathCandidate.isNotEmpty &&
      pathCandidate != '/' &&
      validRoutes.contains(pathCandidate)) {
    return pathCandidate;
  }
  final fragmentCandidate = currentUri.fragment.trim();
  if (fragmentCandidate.isEmpty) {
    return null;
  }
  final normalizedFragment = fragmentCandidate.startsWith('/')
      ? fragmentCandidate
      : '/$fragmentCandidate';
  if (validRoutes.contains(normalizedFragment)) {
    return normalizedFragment;
  }
  return null;
}

/// Runs against the actual product routes, including the requested build mode.
@visibleForTesting
String debugResolveInitialRouteForTest(String? routeName,
        {bool debug = kDebugMode}) =>
    _resolveInitialRouteName(
        routeName, const _RootApp()._buildRouteMap(debug: debug).keys);

/// Resolves both path and fragment using the same allowlist as MaterialApp.
@visibleForTesting
String debugResolveInitialRouteFromUriForTest(Uri? currentUri,
        {bool debug = kDebugMode}) =>
    _resolveInitialRouteName(
      null,
      const _RootApp()._buildRouteMap(debug: debug).keys,
      currentUri: currentUri,
    );

String _resolveRuntimePlatform() {
  if (kIsWeb) {
    return 'web';
  }
  switch (defaultTargetPlatform) {
    case TargetPlatform.android:
      return 'android';
    case TargetPlatform.iOS:
      return 'ios';
    case TargetPlatform.macOS:
      return 'macos';
    case TargetPlatform.windows:
      return 'windows';
    case TargetPlatform.linux:
      return 'linux';
    case TargetPlatform.fuchsia:
      return 'android';
  }
}
