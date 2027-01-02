import 'dart:async';
import 'dart:io';

import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/models/agent/chat_turn_step.dart';
import 'package:ai_chat/models/agent/read_only_subagent.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat/assistant_turn_block.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/debug/debug_cache_panel_projection.dart';
import 'package:ai_chat/models/interaction/ask_user_question_request.dart';
import 'package:ai_chat/models/interaction/ask_user_question_response.dart';
import 'package:ai_chat/models/llm/configurable_http_llm.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/providers/streaming_trace_providers.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/artifact_repository.dart';
import 'package:ai_chat/repositories/chat_event_repository.dart';
import 'package:ai_chat/repositories/chat_turn_repository.dart';
import 'package:ai_chat/repositories/session_context_snapshot_repository.dart';
import 'package:ai_chat/repositories/chat_turn_step_repository.dart';
import 'package:ai_chat/services/file_tools/file_tool_budget_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_discovery_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_host_adapters.dart';
import 'package:ai_chat/services/file_tools/file_tool_path_policy.dart';
import 'package:ai_chat/services/file_tools/file_tool_read_formatter.dart';
import 'package:ai_chat/services/file_tools/file_tool_root_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_session_guard.dart';
import 'package:ai_chat/services/file_tools/file_tool_write_service.dart';
import 'package:ai_chat/services/agent_planner_service.dart';
import 'package:ai_chat/services/agent_run_manager.dart';
import 'package:ai_chat/services/application/application_headless_inspector.dart';
import 'package:ai_chat/services/artifact/artifact_file_storage_service.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/chat_trace_recorder.dart';
import 'package:ai_chat/services/default_tool_adapters.dart';
import 'package:ai_chat/services/debug/llm_cache_stats_service.dart';
import 'package:ai_chat/services/model_budget_registry.dart';
import 'package:ai_chat/services/prompt/runtime_user_context_service.dart';
import 'package:ai_chat/services/read_only_subagent_runner.dart';
import 'package:ai_chat/services/session_context_projector.dart';
import 'package:ai_chat/services/session_context_service.dart';
import 'package:ai_chat/services/session_summary_service.dart';
import 'package:ai_chat/services/session_token_budget_service.dart';
import 'package:ai_chat/services/skills/explicit_skill_invocation_parser.dart';
import 'package:ai_chat/services/skills/skill_runtime_service.dart';
import 'package:ai_chat/services/skills/skill_storage_service.dart';
import 'package:ai_chat/services/tool_call_service.dart';
import 'package:ai_chat/services/tool_executor.dart';
import 'package:ai_chat/services/tool_policy_service.dart';
import 'package:ai_chat/services/transcript_builder_service.dart';
import 'package:ai_chat/services/turn_harness.dart';
import 'package:ai_chat/services/turn_verifier.dart';
import 'package:ai_chat/services/web_search/web_search_router.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/tools/adapters/tool_host_adapters.dart';
import 'package:ai_chat/tools/handlers/artifact_source_publisher.dart';
import 'package:ai_chat/tools/handlers/create_artifact_guideline_tool_handler.dart';
import 'package:ai_chat/tools/handlers/create_artifact_tool_handler.dart';
import 'package:ai_chat/tools/handlers/delegate_readonly_tool_handler.dart';
import 'package:ai_chat/tools/default_tool_runtime_registry.dart';
import 'package:ai_chat/utils/logger.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as path;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'chat_send_live_assertions.dart';
import 'chat_send_live_fixture_builder.dart';
import 'chat_send_live_scenario.dart';
import '../../test_utils/local_test_provider_selector.dart';
import '../../testing/browser_application_verifier.dart';
import '../../testing/node_react_compiler.dart';

int _chatSendLiveDatabaseCounter = 0;

class ChatSendLiveTestHarness {
  final ProviderContainer container;
  final DatabaseHelper databaseHelper;
  final AppSettingsRepository settingsRepository;
  final ChatService chatService;
  final String databasePath;
  final ChatSendLiveFixtureBuilder fixtureBuilder;
  final Directory workspaceRoot;
  final ChatTurnProviderStyle activeProviderStyle;
  final HeadlessLiveProviderProfile providerProfile;
  final List<Directory> _workspaceRoots;
  final List<Map<String, dynamic>> _llmTraceEntries;

  ChatSendLiveTestHarness._({
    required this.container,
    required this.databaseHelper,
    required this.settingsRepository,
    required this.chatService,
    required this.databasePath,
    required this.fixtureBuilder,
    required this.workspaceRoot,
    required this.activeProviderStyle,
    required this.providerProfile,
    required List<Directory> workspaceRoots,
    required List<Map<String, dynamic>> llmTraceEntries,
  })  : _workspaceRoots = workspaceRoots,
        _llmTraceEntries = llmTraceEntries;

  /// Check opt-in before reading configuration or creating local test state.
  static Future<ChatSendLiveTestHarness> bootstrap({
    required ChatTurnProviderStyle providerStyle,
    String? modelIdOverride,
    bool enableArtifacts = false,
    bool enablePreviewProjection = false,
    bool enableSubagents = false,
    int subagentMaxParallel = 2,
    ReadOnlySubagentModelMode subagentModelMode =
        ReadOnlySubagentModelMode.parent,
    WebSearcher? webSearcherOverride,
    WebpageFetcher? webpageFetcherOverride,
    Map<String, String> skillFixtures = const {},
    List<String> Function()? platformContextProvider,
  }) async {
    if (!isHeadlessLiveEnabled(providerStyle)) {
      throw StateError(
          'Headless live provider not enabled for $providerStyle.');
    }
    final localDefaults = loadInjectedLocalDefaults();
    final selection = selectHeadlessLiveProvider(
      defaults: localDefaults,
      style: providerStyle,
    );
    final selectedProvider = selection.provider;
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    WidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final settingsRepository = AppSettingsRepository(
      preferences,
      localDefaultsLoader: () async => localDefaults,
    );
    for (final provider in localDefaults.providers) {
      await settingsRepository.saveProvider(provider);
    }
    final requestedModelId = modelIdOverride?.trim();
    final resolvedModelId =
        requestedModelId != null && requestedModelId.isNotEmpty
            ? requestedModelId
            : selectedProvider.models.first.id;
    await settingsRepository.selectProviderAndModel(
      providerId: selectedProvider.id,
      modelId: resolvedModelId,
    );
    debugPrint(
      'Headless live provider selected: ${selectedProvider.id} '
      '(${selection.selectionReason})',
    );

    _chatSendLiveDatabaseCounter += 1;
    final databaseName =
        'chat_send_live_${DateTime.now().microsecondsSinceEpoch}_'
        '$_chatSendLiveDatabaseCounter.db';
    final databaseHelper = DatabaseHelper(databaseName: databaseName);
    await databaseHelper.testDatabaseConnection();

    final traceRecorder = ChatTraceRecorder();
    final llmTraceEntries = <Map<String, dynamic>>[];
    void emitLlmTrace(
      String tag,
      String message, {
      LogLevel level = LogLevel.info,
      Map<String, dynamic>? data,
    }) {
      llmTraceEntries.add({
        'tag': tag,
        'message': message,
        'level': level.name,
        'data': data == null ? null : Map<String, dynamic>.from(data),
      });
      Logger.trace(tag, message, level: level, data: data);
    }

    final llm = ConfigurableHttpLLM(
      settingsRepository: settingsRepository,
      traceEmitter: emitLlmTrace,
    );
    final fixtureBuilder = ChatSendLiveFixtureBuilder();
    final workspaceRoot = await fixtureBuilder.createWorkspaceRoot(
      scenarioId: 'tool_sandbox',
    );
    final fileToolAdapters =
        await _buildTestFileToolHostAdapters(workspaceRoot);
    final skillRuntime = skillFixtures.isEmpty
        ? null
        : SkillRuntimeService(
            storageService: SkillStorageService(
              rootDirectoryProvider: () async => workspaceRoot,
            ),
            settingsRepository: settingsRepository,
          );
    if (skillRuntime != null) {
      await fixtureBuilder.populateWorkspace(root: workspaceRoot, files: {
        for (final entry in skillFixtures.entries)
          'skills/installed/${entry.key}': entry.value,
      });
    }
    final webSearchRouter = WebSearchRouter(
      loadAdditionalConfig: settingsRepository.getAdditionalConfig,
    );
    final effectiveWebSearcher = webSearcherOverride ??
        ({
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
            );
    final effectiveWebpageFetcher =
        webpageFetcherOverride ?? buildDefaultWebpageFetcher(sideModelLlm: llm);
    final runManager = AgentRunManager();
    final toolExecutor = ToolExecutor(
      chatStorage: databaseHelper,
      webSearcher: effectiveWebSearcher,
      webpageFetcher: effectiveWebpageFetcher,
      reminderCreator: buildDefaultReminderCreator(),
      calendarEventCreator: buildDefaultCalendarEventCreator(),
      resultSharer: buildDefaultResultSharer(),
    );
    final artifactFiles = enableArtifacts
        ? ArtifactFileStorageService(rootDirectory: workspaceRoot)
        : null;
    if (enableArtifacts && resolvePlaywrightPython() != null) {
      ApplicationHeadlessInspector.debugTestRunner =
          runHeadlessInspectionInRealBrowser;
    }
    final publisher = artifactFiles == null
        ? null
        : ArtifactSourcePublisher(
            artifactRepository: ArtifactRepository(databaseHelper),
            fileStorageService: artifactFiles,
            compileReact: compileApplicationReactWithNode,
          );
    final delegateReadonlyHandler = !enableSubagents
        ? null
        : DelegateReadonlyToolHandler(
            manager: runManager,
            supportsWebResearch: true,
            supportsWorkspaceExplore: true,
            maxParallel: () async => subagentMaxParallel,
            runChild: (parent, child, task) {
              final execution = parent.localAgentExecution!;
              return runReadOnlySubagent(
                task: task,
                child: child,
                manager: runManager,
                model: execution.model,
                sideModel: parent.sideRuntimeConfigOverride,
                sideModelUnavailable: parent.sideModelUnavailable,
                modelMode: subagentModelMode,
                promptLocale: execution.locale,
                settingsRepository: settingsRepository,
                fileTools: fileToolAdapters,
                workspace: parent.workspace,
                webSearcher: effectiveWebSearcher,
                webpageFetcher: effectiveWebpageFetcher,
                traceEmitter: emitLlmTrace,
              );
            },
          );
    final runtimeRegistry = buildDefaultToolRuntimeRegistry(
      toolExecutor: toolExecutor,
      skillRuntimeService: skillRuntime,
      appSettingsRepository:
          enableArtifacts || skillRuntime != null ? settingsRepository : null,
      // Match the Android catalog used by the planner below, even on a
      // desktop test host. No application is launched during generation.
      applicationPlatformSupported: enableArtifacts,
      applicationPublisher: publisher,
      delegateReadonlyHandler: delegateReadonlyHandler,
      createArtifactGuidelineHandler: enableArtifacts
          ? CreateArtifactGuidelineToolHandler(
              activeThemeSpecProvider: AppThemeSpec.claude,
            )
          : null,
      createArtifactHandler: publisher == null
          ? null
          : CreateArtifactToolHandler.withPublisher(publisher),
    );
    final toolPolicyService = ToolPolicyService(
      repository: settingsRepository,
    );
    final toolCallService = ToolCallService(
      runtimeRegistry: runtimeRegistry,
      traceRecorder: traceRecorder,
      toolExecutor: toolExecutor,
      toolPolicyService: toolPolicyService,
      hostAdapters: ToolHostAdapters(
        fileTools: skillRuntime == null
            ? fileToolAdapters
            : fileToolAdapters
                .withSkillReadPolicy(skillRuntime.modelReadableDirectories),
      ),
    );
    final chatService = ChatService(
      llm: llm,
      toolCallService: toolCallService,
    );
    final turnRepository = ChatTurnRepository(databaseHelper);
    final turnStepRepository = ChatTurnStepRepository(databaseHelper);
    final eventRepository = ChatEventRepository(databaseHelper);
    final sessionContextService = SessionContextService(
      chatTurnRepository: turnRepository,
      chatEventRepository: eventRepository,
      snapshotRepository: SessionContextSnapshotRepository(databaseHelper),
      chatStorage: databaseHelper,
      contextProjector: SessionContextProjector(),
      tokenBudgetService: SessionTokenBudgetService(
        modelBudgetRegistry: ModelBudgetRegistry(),
      ),
      summaryService: SessionSummaryService(chatService: chatService),
      chatService: chatService,
      runtimeUserContextService:
          skillRuntime == null && platformContextProvider == null
              ? null
              : RuntimeUserContextService(
                  skillCatalogProvider:
                      skillRuntime?.listSkillCatalogEntries,
                  platformContextProvider: platformContextProvider,
                ),
    );
    // Mirror app wiring. Every attempt observes the sending group’s queue.
    TurnHarness createHarness(Ref ref, int groupId) => TurnHarness(
          followUpDispatchQueue:
              ref.read(followUpDispatchQueueProvider(groupId)),
          explicitSkillParser: skillRuntime == null
              ? null
              : ExplicitSkillInvocationParser(
                  skillRuntimeService: skillRuntime),
          plannerService: AgentPlannerService(
            llm: llm,
            toolPolicyService: toolPolicyService,
            availableTools:
                runtimeRegistry.getDefinitionsForPlatform('android'),
            onPlannerRuntimeStream: enablePreviewProjection
                ? (event) {
                    final groupId =
                        event.runtimeMetadata?['streamGroupId'] as int?;
                    final runId = event.runtimeMetadata?['streamRunId'] as int?;
                    if (groupId == null || runId == null) return;
                    unawaited(ref
                        .read(turnProjectionDispatcherProvider(groupId))
                        .dispatchPreviewEvent(event, runId: runId));
                  }
                : null,
            onPlannerRequestTrace: enablePreviewProjection
                ? (event) {
                    final coordinator = ref.read(chatSendCoordinatorProvider)
                        as DefaultChatSendCoordinator;
                    coordinator.recordPlannerRequestTrace(event);
                  }
                : null,
          ),
          turnRepository: turnRepository,
          turnStepRepository: turnStepRepository,
          eventRepository: eventRepository,
          transcriptBuilderService: TranscriptBuilderService(
            eventRepository: eventRepository,
          ),
          turnVerifier: TurnVerifier(),
          toolCallService: toolCallService,
          chatStorage: databaseHelper,
          sessionContextService: sessionContextService,
        );

    final container = ProviderContainer(
      overrides: [
        appSettingsRepositoryProvider.overrideWithValue(settingsRepository),
        agentRunManagerProvider.overrideWithValue(runManager),
        databaseProvider.overrideWith((ref) => databaseHelper),
        if (skillRuntime != null)
          skillRuntimeServiceProvider.overrideWithValue(skillRuntime),
        if (artifactFiles != null)
          artifactFileStorageServiceProvider.overrideWithValue(artifactFiles),
        traceRecorderProvider.overrideWithValue(traceRecorder),
        chatServiceFactoryProvider.overrideWithValue(chatService),
        turnHarnessFactoryProvider.overrideWith(
          (ref) => (groupId) => createHarness(ref, groupId),
        ),
        scrollControllerProvider.overrideWith((ref) => ScrollController()),
        textControllerProvider.overrideWith((ref) => TextEditingController()),
        focusNodeProvider.overrideWith((ref) => FocusNode()),
      ],
    );

    final draftRuntime = await container
        .read(sessionRuntimeConfigServiceProvider)
        .createDraftRuntime();
    container.read(currentSessionRuntimeConfigProvider.notifier).state =
        draftRuntime;

    return ChatSendLiveTestHarness._(
      container: container,
      databaseHelper: databaseHelper,
      settingsRepository: settingsRepository,
      chatService: chatService,
      databasePath: databaseName,
      fixtureBuilder: fixtureBuilder,
      workspaceRoot: workspaceRoot,
      activeProviderStyle: providerStyle,
      providerProfile: resolveHeadlessLiveProviderProfile(selectedProvider.id),
      workspaceRoots: <Directory>[workspaceRoot],
      llmTraceEntries: llmTraceEntries,
    );
  }

  Future<void> sendUserMessage(String text) async {
    await _ensureActiveGroup();
    await container.read(chatSendCoordinatorProvider).sendMessage(
          text,
          scheduleAutoSummary: () {},
          cancelActiveStream:
              container.read(chatControllerProvider).cancelStreamSubscription,
        );
  }

  Future<List<ChatMessage>> listMessages() async {
    final group = container.read(currentGroupProvider);
    if (group?.id == null) {
      return const [];
    }
    return databaseHelper.getMessagesByGroup(group!.id!);
  }

  Future<List<ChatTurn>> listTurns() async {
    final group = container.read(currentGroupProvider);
    if (group?.id == null) {
      return const [];
    }
    return ChatTurnRepository(databaseHelper).getTurnsByGroup(group!.id!);
  }

  Future<ChatSendLiveStateSnapshot> snapshotState() async {
    final group = container.read(currentGroupProvider);
    final groupId = group?.id;
    if (groupId == null) {
      return const ChatSendLiveStateSnapshot(
        groupId: null,
        messages: <ChatMessage>[],
        turns: <ChatTurn>[],
        steps: [],
        events: [],
      );
    }

    final messages = await databaseHelper.getMessagesByGroup(groupId);
    final turns = await ChatTurnRepository(databaseHelper).getTurnsByGroup(
      groupId,
    );
    final (steps, events) = await latestRequestLedger(
      groupId: groupId,
      turns: turns,
      readEvents: ChatEventRepository(databaseHelper).listEventsByTurn,
      readSteps: ChatTurnStepRepository(databaseHelper).listSteps,
    );
    return ChatSendLiveStateSnapshot(
      groupId: groupId,
      messages: messages,
      turns: turns,
      steps: steps,
      events: events,
    );
  }

  ChatSendLiveProjectionSample snapshotProjectionSample() {
    final projection = container.read(chatTimelineProjectionProvider);
    final trace = container.read(streamingTraceSnapshotProvider);
    return ChatSendLiveProjectionSample(
      runtimePreviewMessageCount:
          projection.runtimePreviewState.messages.length,
      assistantBlocks: projection.assistantBlocks
          .map(_toProjectionBlockSnapshot)
          .toList(growable: false),
      traceStage: trace?.currentStage,
      traceStatus: trace?.status,
      traceTakeoverAt: trace?.takeoverAt,
    );
  }

  Future<Directory> prepareWorkspaceFixture({
    required String scenarioId,
    Map<String, String> files = const {},
  }) async {
    await fixtureBuilder.populateWorkspace(
      root: workspaceRoot,
      files: files,
    );
    return workspaceRoot;
  }

  Future<void> runScenario(ScenarioCase scenario) async {
    await sendUserMessage(scenario.userMessage);
  }

  Future<ChatSendLiveAutoRunResult> runScenarioWithAutoContinuation(
    ScenarioCase scenario, {
    int maxContinuations = 4,
    bool autoConfirmTools = true,
  }) async {
    await runScenario(scenario);
    return autoContinueCurrentTurn(
      maxContinuations: maxContinuations,
      autoConfirmTools: autoConfirmTools,
    );
  }

  Future<ChatSendLiveDiagnosticRunResult> runScenarioWithTakeoverDiagnostics(
    ScenarioCase scenario, {
    int maxContinuations = 4,
    bool autoConfirmTools = true,
  }) async {
    final samples = [snapshotProjectionSample()];
    // Observe actual UI projection updates across startup and continuation.
    // A short-lived preview can begin and end between timer polls.
    final projection = container.listen(
      chatTimelineProjectionProvider,
      (_, __) => samples.add(snapshotProjectionSample()),
    );
    try {
      await runScenarioWithAutoContinuation(
        scenario,
        maxContinuations: maxContinuations,
        autoConfirmTools: autoConfirmTools,
      );
    } finally {
      projection.close();
    }
    samples.add(snapshotProjectionSample());

    return ChatSendLiveDiagnosticRunResult(
      state: await snapshotState(),
      samples: samples,
    );
  }

  Future<ChatSendLiveAutoRunResult> autoContinueCurrentTurn({
    int maxContinuations = 4,
    bool autoConfirmTools = true,
  }) async {
    final checkpoints = <ChatSendLiveStateSnapshot>[];
    for (var continuation = 0;
        continuation <= maxContinuations;
        continuation += 1) {
      final state = await snapshotState();
      checkpoints.add(state);
      final status = state.latestTurn?.status;
      if (status == null ||
          status == ChatTurnStatus.completed ||
          status == ChatTurnStatus.failed ||
          status == ChatTurnStatus.cancelled ||
          status == ChatTurnStatus.maxIterationsReached) {
        return ChatSendLiveAutoRunResult(checkpoints: checkpoints);
      }

      if (status == ChatTurnStatus.awaitingUserInteraction) {
        final promptMessage = activeAskUserQuestionMessage();
        if (promptMessage == null) {
          throw StateError(
            'Turn is awaiting user interaction but no active question message exists.',
          );
        }
        await submitQuestionAnswers(
          message: promptMessage,
          response: _buildFirstOptionResponse(promptMessage),
        );
        continue;
      }

      if (status == ChatTurnStatus.awaitingToolConfirmation) {
        if (!autoConfirmTools) {
          return ChatSendLiveAutoRunResult(checkpoints: checkpoints);
        }
        final pendingConfirmation = activePendingToolConfirmation();
        if (pendingConfirmation == null) {
          throw StateError(
            'Turn is awaiting tool confirmation but no pending confirmation exists.',
          );
        }
        await confirmToolInvocation(
          message: pendingConfirmation.message,
          trustTool: true,
        );
        continue;
      }

      throw StateError('Unsupported live auto-continuation status: $status');
    }

    return ChatSendLiveAutoRunResult(checkpoints: checkpoints);
  }

  ChatMessage? activeAskUserQuestionMessage() {
    return container.read(activeAskUserQuestionMessageProvider);
  }

  PendingToolConfirmation? activePendingToolConfirmation() {
    return container.read(activePendingToolConfirmationProvider);
  }

  Future<void> submitQuestionAnswers({
    required ChatMessage message,
    required AskUserQuestionResponse response,
  }) async {
    await container.read(chatSendCoordinatorProvider).submitQuestionAnswers(
          message,
          response: response,
        );
  }

  Future<void> confirmToolInvocation({
    required ChatMessage message,
    bool trustTool = true,
  }) async {
    await container.read(chatSendCoordinatorProvider).confirmToolInvocation(
          message,
          trustTool: trustTool,
        );
  }

  bool workspaceFileExists(String relativePath) {
    return File(path.join(workspaceRoot.path, relativePath)).existsSync();
  }

  Future<String> readWorkspaceFile(String relativePath) {
    return File(path.join(workspaceRoot.path, relativePath)).readAsString();
  }

  Future<String> summarizeMessages(List<ChatMessage> messages) {
    return chatService.llm.summarizeConversation(messages);
  }

  void clearLlmTraceEntries() {
    _llmTraceEntries.clear();
  }

  List<Map<String, dynamic>> llmRequestDoneEvents({
    String? label,
    String? apiStyle,
  }) {
    return _llmTraceEntries
        .where((entry) {
          if (entry['message'] != 'llm.request.done') {
            return false;
          }
          final data = entry['data'];
          if (data is! Map<String, dynamic>) {
            return false;
          }
          if (label != null && data['label'] != label) {
            return false;
          }
          if (apiStyle != null && data['apiStyle'] != apiStyle) {
            return false;
          }
          return true;
        })
        .map(Map<String, dynamic>.from)
        .toList(growable: false);
  }

  /// Aggregates provider-reported (or fallback estimated) token usage across
  /// all `llm.request.done` events captured in this harness instance.
  ({
    int requestCount,
    int inputTokens,
    int outputTokens,
    int cachedInputTokens,
    int totalMs,
    String usageSource,
  }) summarizeLlmUsage() {
    final events = llmRequestDoneEvents();
    var inputTokens = 0;
    var outputTokens = 0;
    var cachedInputTokens = 0;
    var totalMs = 0;
    var anyProviderUsage = false;

    for (final entry in events) {
      final data = entry['data'] as Map<String, dynamic>? ?? const {};
      final rawIn = data['inputTokens'];
      final rawOut = data['outputTokens'];
      if (rawIn is int || rawOut is int) {
        anyProviderUsage = true;
        inputTokens += rawIn is int ? rawIn : 0;
        outputTokens += rawOut is int ? rawOut : 0;
      } else if (data['estimatedInputTokens'] is int) {
        inputTokens += data['estimatedInputTokens'] as int;
      }
      final cached = data['cachedInputTokens'] ?? data['cacheReadInputTokens'];
      if (cached is int) cachedInputTokens += cached;
      if (data['totalMs'] is int) totalMs += data['totalMs'] as int;
    }

    return (
      requestCount: events.length,
      inputTokens: inputTokens,
      outputTokens: outputTokens,
      cachedInputTokens: cachedInputTokens,
      totalMs: totalMs,
      usageSource: anyProviderUsage ? 'provider' : 'estimated',
    );
  }

  Future<void> clearLogFile() async {
    final logFilePath = Logger.logFilePath;
    if (logFilePath == null || logFilePath.trim().isEmpty) {
      return;
    }
    final file = File(logFilePath);
    if (!file.existsSync()) {
      return;
    }
    await file.writeAsString('');
  }

  Future<DebugCachePanelProjection> readRecentCacheStats({
    int sampleSize = 100,
  }) {
    return LlmCacheStatsService().readRecentStats(sampleSize: sampleSize);
  }

  Future<String> readLogFileText() async {
    final logFilePath = Logger.logFilePath;
    if (logFilePath == null || logFilePath.trim().isEmpty) {
      return '';
    }
    final file = File(logFilePath);
    if (!file.existsSync()) {
      return '';
    }
    return file.readAsString();
  }

  ChatSendLiveProjectionBlockSnapshot _toProjectionBlockSnapshot(
    AssistantTurnBlock block,
  ) {
    final payload = block.payload ?? const <String, dynamic>{};
    return ChatSendLiveProjectionBlockSnapshot(
      id: block.id,
      type: block.type,
      logicalId: block.logicalId,
      isRuntimePreview: payload['isRuntimePreview'] == true,
      previewMessageId: payload['previewMessageId']?.toString(),
      previewAggregateKind: payload['previewAggregateKind']?.toString(),
      hasReasoning: (block.reasoningText ?? '').trim().isNotEmpty,
    );
  }

  Future<void> dispose() async {
    ApplicationHeadlessInspector.debugTestRunner = null;
    container.dispose();
    for (final workspaceRoot in _workspaceRoots.reversed) {
      if (workspaceRoot.existsSync()) {
        await workspaceRoot.delete(recursive: true);
      }
    }
  }

  Future<void> _ensureActiveGroup() async {
    final currentGroup = container.read(currentGroupProvider);
    if (currentGroup?.id != null) {
      return;
    }
    final groupId = await databaseHelper.insertGroup(
      ChatGroup(
        title: 'Headless Live Test',
      ),
    );
    container.read(currentGroupProvider.notifier).state = ChatGroup(
      id: groupId,
      title: 'Headless Live Test',
    );
    final currentRuntime =
        container.read(currentSessionRuntimeConfigProvider) ??
            await container
                .read(sessionRuntimeConfigServiceProvider)
                .createDraftRuntime();
    final persistedRuntime = currentRuntime.copyWith(groupId: groupId);
    await databaseHelper.insertSessionRuntimeConfig(persistedRuntime);
    container.read(currentSessionRuntimeConfigProvider.notifier).state =
        persistedRuntime;
  }

  AskUserQuestionResponse _buildFirstOptionResponse(ChatMessage message) {
    final payload = message.payloadJson;
    if (payload == null) {
      throw StateError('Ask-user prompt message is missing payloadJson.');
    }
    final request = AskUserQuestionRequest.fromJson(payload);
    final answersByQuestionId = <String, String>{};
    final selectedOptionLabelsByQuestionId = <String, List<String>>{};

    for (final question in request.questions) {
      final firstOption = question.options.firstOrNull;
      if (firstOption == null) {
        throw StateError(
          'Question ${question.id} has no selectable options for auto continuation.',
        );
      }
      answersByQuestionId[question.id] = firstOption.label;
      selectedOptionLabelsByQuestionId[question.id] = [firstOption.label];
    }

    return AskUserQuestionResponse(
      answersByQuestionId: answersByQuestionId,
      selectedOptionLabelsByQuestionId: selectedOptionLabelsByQuestionId,
      freeTextAnswersByQuestionId: const {},
    );
  }
}

class ChatSendLiveAutoRunResult {
  final List<ChatSendLiveStateSnapshot> checkpoints;

  const ChatSendLiveAutoRunResult({
    required this.checkpoints,
  });

  ChatSendLiveStateSnapshot get finalState => checkpoints.last;

  ChatSendLiveStateSnapshot? get firstAwaitingUserInteractionState {
    for (final state in checkpoints) {
      if (state.latestTurn?.status == ChatTurnStatus.awaitingUserInteraction) {
        return state;
      }
    }
    return null;
  }

  ChatSendLiveStateSnapshot? get firstAwaitingToolConfirmationState {
    for (final state in checkpoints) {
      if (state.latestTurn?.status == ChatTurnStatus.awaitingToolConfirmation) {
        return state;
      }
    }
    return null;
  }
}

Future<FileToolHostAdapters> _buildTestFileToolHostAdapters(
  Directory workspaceRoot,
) async {
  final rootService = FileToolRootService(rootDirectory: workspaceRoot);
  await rootService.ensureReady();
  await rootService.resolveDirectory('memories').create(recursive: true);
  await rootService.resolveDirectory('artifacts').create(recursive: true);
  await rootService.resolveDirectory('tmp').create(recursive: true);

  final pathPolicy = FileToolPathPolicy(rootService: rootService);
  final sessionGuard = FileToolSessionGuard();
  const budgetService = FileToolBudgetService();
  const readFormatter = FileToolReadFormatter();
  final discoveryService = FileToolDiscoveryService(
    rootService: rootService,
    pathPolicy: pathPolicy,
    budgetService: budgetService,
  );
  final writeService = FileToolWriteService(
    rootService: rootService,
    sessionGuard: sessionGuard,
  );

  return FileToolHostAdapters(
    rootService: rootService,
    pathPolicy: pathPolicy,
    sessionGuard: sessionGuard,
    budgetService: budgetService,
    readFormatter: readFormatter,
    discoveryService: discoveryService,
    writeService: writeService,
  );
}

/// Read only adjacent auto-compaction continuations of this request. Keep
/// original step indices and provider call IDs in chronological turn order.
Future<(List<ChatTurnStep>, List<ChatEvent>)> latestRequestLedger({
  required int groupId,
  required List<ChatTurn> turns,
  required Future<List<ChatEvent>> Function(int) readEvents,
  required Future<List<ChatTurnStep>> Function(int) readSteps,
}) async {
  final events = <ChatEvent>[];
  final steps = <ChatTurnStep>[];
  int? requestId;
  for (var i = turns.length - 1; i >= 0; i--) {
    final turn = turns[i];
    if (turn.groupId != groupId || turn.id == null) break;
    if (i < turns.length - 1 &&
        (turn.status != ChatTurnStatus.completed ||
            turn.stopReason != 'auto_compacted_continue' ||
            turn.userInput != turns.last.userInput)) {
      break;
    }
    final batch = await readEvents(turn.id!);
    final inputId = ChatEvent.firstInputMessageId(batch, groupId);
    if (requestId != null && inputId != null && inputId != requestId) break;
    requestId ??= inputId;
    events.insertAll(0, batch);
    steps.insertAll(0, await readSteps(turn.id!));
    if (batch.any((event) =>
        event.eventType == ChatEventType.userMessage &&
        event.userMessageKind != ChatEventUserMessageKind.followUp &&
        event.userMessageKind != ChatEventUserMessageKind.systemReminder)) {
      break;
    }
  }
  return (steps, events);
}
