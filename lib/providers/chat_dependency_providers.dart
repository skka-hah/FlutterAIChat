import 'package:ai_chat/providers/speech_recognition_providers.dart';
import 'package:ai_chat/bootstrap/app_bootstrap_state.dart';
import 'package:ai_chat/providers/composer_draft_providers.dart';
import 'package:ai_chat/services/file_tools/file_tool_host_adapters.dart';
import 'package:ai_chat/bootstrap/app_runtime.dart';
import 'package:ai_chat/bootstrap/bootstrap_startup_probe.dart';
import 'package:ai_chat/bootstrap/product_composition.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/chat_recovery_repository.dart';
import 'package:ai_chat/models/chat/tool_workflow_step.dart';
import 'package:ai_chat/models/skill/skill_catalog_entry.dart';
import 'package:ai_chat/models/speech/speech_input_config.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/services/audio/audio_capture_service.dart';
import 'package:ai_chat/services/audio/record_audio_capture_service.dart';
import 'package:ai_chat/services/attachments/chat_attachment_picker_service.dart';
import 'package:ai_chat/services/attachments/chat_attachment_gallery_save_service.dart';
import 'package:ai_chat/services/attachments/chat_attachment_host_file_resolver.dart';
import 'package:ai_chat/services/attachments/chat_attachment_storage_service.dart';
import 'package:ai_chat/services/artifact/artifact_file_storage_service.dart';
import 'package:ai_chat/services/artifact/artifact_guideline_contract_builder.dart';
import 'package:ai_chat/services/artifact/artifact_theme_token_mapper.dart';
import 'package:ai_chat/services/artifact/artifact_turn_resolver.dart';
import 'package:ai_chat/services/active_turn_status_resolver.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/answer_ui/host_answer_ui_engine.dart';
import 'package:ai_chat/services/chat_timeline_projection_service.dart';
import 'package:ai_chat/services/chat_timeline_order_anchor_store.dart';
import 'package:ai_chat/services/chat_trace_recorder.dart';
import 'package:ai_chat/services/follow_up_dispatch_queue.dart';
import 'package:ai_chat/services/personal_task_service.dart';
import 'package:ai_chat/services/latest_message_running_status_resolver.dart';
import 'package:ai_chat/services/model_budget_registry.dart';
import 'package:ai_chat/services/model_capability_resolver.dart';
import 'package:ai_chat/services/model_capability_sources/anthropic_model_capability_source.dart';
import 'package:ai_chat/services/model_capability_sources/deepseek_model_capability_source.dart';
import 'package:ai_chat/services/model_capability_sources/gemini_model_capability_source.dart';
import 'package:ai_chat/repositories/session_runtime_config_repository.dart';
import 'package:ai_chat/repositories/session_runtime_marker_repository.dart';
import 'package:ai_chat/services/prompt/runtime_user_context_service.dart';
import 'package:ai_chat/services/session_context_projector.dart';
import 'package:ai_chat/services/session_context_inspector_service.dart';
import 'package:ai_chat/services/session_llm_config_resolver.dart';
import 'package:ai_chat/services/session_context_service.dart';
import 'package:ai_chat/services/session_runtime_config_service.dart';
import 'package:ai_chat/services/session_runtime_marker_service.dart';
import 'package:ai_chat/services/session_summary_service.dart';
import 'package:ai_chat/services/session_token_budget_service.dart';
import 'package:ai_chat/services/skills/github_skill_fetcher.dart';
import 'package:ai_chat/services/skills/github_skill_source_resolver.dart';
import 'package:ai_chat/services/skills/skill_index_service.dart';
import 'package:ai_chat/services/skills/skill_installer_service.dart';
import 'package:ai_chat/services/skills/skill_runtime_service.dart';
import 'package:ai_chat/services/skills/skill_storage_service.dart';
import 'package:ai_chat/services/speech/aliyun_realtime_asr_client.dart';
import 'package:ai_chat/services/speech/speech_recognition_factory.dart';
import 'package:ai_chat/services/speech/speech_to_text_service.dart';
import 'package:ai_chat/services/tool_presentation_block_projector.dart';
import 'package:ai_chat/services/tool_ui_renderer_registry.dart';
import 'package:ai_chat/services/turn_harness.dart';
import 'package:ai_chat/services/file_tools/file_tool_root_service.dart';
import 'package:ai_chat/services/workspace/workspace_binding_service.dart';
import 'package:ai_chat/services/workspace/workspace_display_path.dart';
import 'package:ai_chat/storage/chat_storage.dart';
import 'package:ai_chat/widgets/tool_renderers/compact_tool_row_renderer.dart';
import 'package:ai_chat/widgets/tool_renderers/create_artifact_guideline_tool_renderer.dart';
import 'package:ai_chat/widgets/tool_renderers/create_artifact_tool_renderer.dart';
import 'package:ai_chat/widgets/tool_renderers/assistant_task_tool_renderer.dart';
import 'package:ai_chat/widgets/tool_renderers/create_personal_task_tool_renderer.dart';
import 'package:ai_chat/widgets/tool_renderers/delegate_readonly_tool_renderer.dart';
import 'package:ai_chat/widgets/tool_renderers/edit_tool_renderer.dart';
import 'package:ai_chat/widgets/tool_renderers/fetch_webpage_tool_workflow_card.dart';
import 'package:ai_chat/widgets/tool_renderers/generate_image_tool_renderer.dart';
import 'package:ai_chat/widgets/tool_renderers/skill_read_tool_renderer.dart';
import 'package:ai_chat/widgets/tool_renderers/web_search_tool_workflow_card.dart';
import 'package:ai_chat/widgets/tool_renderers/write_tool_renderer.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ai_chat/repositories/chat_event_repository.dart';
import 'package:ai_chat/repositories/chat_turn_repository.dart';
import 'package:ai_chat/repositories/session_context_snapshot_repository.dart';

// 数据库提供者（实际实现在 main.dart 中通过 override 注入）
final databaseProvider = Provider<ChatStorage>((ref) {
  final runtime = ref.watch(appBootstrapRuntimeProvider);
  if (runtime != null) {
    return runtime.chatStorage;
  }
  throw UnimplementedError('bootstrap runtime 尚未完成，databaseProvider 不可用');
});

class AppBootstrapStateNotifier
    extends StateNotifier<AppBootstrapState<Object?>> {
  AppBootstrapStateNotifier([
    super.initialState = const AppBootstrapState<Object?>.ready(null),
  ]);

  void update(AppBootstrapState<Object?> nextState) {
    state = nextState;
  }
}

final appBootstrapStateNotifierProvider = StateNotifierProvider<
    AppBootstrapStateNotifier, AppBootstrapState<Object?>>((ref) {
  return AppBootstrapStateNotifier();
});

final appBootstrapStateProvider = Provider<AppBootstrapState<Object?>>((ref) {
  return ref.watch(appBootstrapStateNotifierProvider);
});

final appBootstrapRuntimeProvider = Provider<AppRuntime?>((ref) {
  final state = ref.watch(appBootstrapStateProvider);
  final runtime = state.runtime;
  if (runtime is AppRuntime) {
    return runtime;
  }
  return null;
});

final isBootstrapReadyProvider = Provider<bool>((ref) {
  return ref.watch(appBootstrapStateProvider).isReady;
});

final bootstrapStartupProbeProvider = Provider<BootstrapStartupProbe>((ref) {
  return BootstrapStartupProbe();
});

/// App-wide shared preferences used for lightweight UI state only.
final sharedPreferencesProvider = Provider<SharedPreferences>((ref) {
  final runtime = ref.watch(appBootstrapRuntimeProvider);
  if (runtime != null) {
    return runtime.sharedPreferences;
  }
  throw UnimplementedError(
    'bootstrap runtime 尚未完成，sharedPreferencesProvider 不可用',
  );
});

/// Shared recovery checkpoints are available when bootstrap supplies storage.
final chatRecoveryRepositoryProvider = Provider<ChatRecoveryRepository>((ref) {
  try {
    return ChatRecoveryRepository(ref.watch(sharedPreferencesProvider));
  } on UnimplementedError {
    return ChatRecoveryRepository(null);
  }
});

final appSettingsRepositoryProvider = Provider<AppSettingsRepository>((ref) {
  final runtime = ref.watch(appBootstrapRuntimeProvider);
  if (runtime != null) {
    return runtime.appSettingsRepository;
  }
  throw UnimplementedError(
    'bootstrap runtime 尚未完成，appSettingsRepositoryProvider 不可用',
  );
});

/// The composer mounts before startup finishes. Load speech settings once the
/// runtime is ready and follow changes to the settings repository.
final speechInputConfigProvider =
    FutureProvider<SpeechInputConfig?>((ref) async {
  if (!ref.watch(isBootstrapReadyProvider)) return null;
  return ref.watch(resolvedSpeechInputConfigProvider.future);
});

final audioCaptureServiceProvider = Provider<AudioCaptureService?>((ref) {
  final config = ref.watch(speechInputConfigProvider).valueOrNull;
  if (config == null || !config.isValid) {
    return null;
  }
  // A recorder and its recognition stream must have the same draft owner.
  ref.watch(activeComposerDraftProvider);
  final service = RecordAudioCaptureService();
  ref.onDispose(service.dispose);
  return service;
});

final chatAttachmentPickerServiceProvider =
    Provider<ChatAttachmentPickerService?>((ref) {
  return ref.watch(appBootstrapRuntimeProvider)?.chatAttachmentPickerService;
});

final chatAttachmentStorageServiceProvider =
    Provider<ChatAttachmentStorageService?>((ref) {
  return ref.watch(appBootstrapRuntimeProvider)?.chatAttachmentStorageService;
});

final fileToolRootServiceProvider = Provider<FileToolRootService?>((ref) {
  return ref.watch(appBootstrapRuntimeProvider)?.fileToolRootService;
});

final fileToolHostAdaptersForGroupProvider =
    Provider.family<FileToolHostAdapters?, int>((ref, groupId) {
  return ref
      .watch(appBootstrapRuntimeProvider)
      ?.fileToolHostAdapters
      ?.forSession();
});

final chatAttachmentHostFileResolverProvider =
    Provider<ChatAttachmentHostFileResolver?>((ref) {
  final rootService = ref.watch(fileToolRootServiceProvider);
  if (rootService == null) {
    return null;
  }
  return ChatAttachmentHostFileResolver(rootService: rootService);
});

final chatAttachmentGallerySaveServiceProvider =
    Provider<ChatAttachmentGallerySaveService?>((ref) {
  final resolver = ref.watch(chatAttachmentHostFileResolverProvider);
  if (resolver == null) {
    return null;
  }
  return ChatAttachmentGallerySaveService(hostFileResolver: resolver);
});

final aliyunRealtimeAsrClientProvider = Provider<AliyunRealtimeAsrClient?>(
  (ref) {
    final config = ref.watch(speechInputConfigProvider).valueOrNull;
    if (config == null || !config.isValid) {
      return null;
    }
    if (config.provider != 'aliyun') {
      return null;
    }

    ref.watch(activeComposerDraftProvider);
    final client = DashScopeAliyunRealtimeAsrClient(config: config);
    ref.onDispose(() {
      client.close();
    });
    return client;
  },
);

final speechToTextServiceProvider = Provider<SpeechToTextService?>((ref) {
  final config = ref.watch(speechInputConfigProvider).valueOrNull;
  if (config == null || !config.isValid) return null;
  ref.watch(activeComposerDraftProvider);
  final supportsApple = ref.watch(appleSpeechSupportedPlatformProvider);
  final service = createSpeechRecognizer(
    config,
    supportsApple: supportsApple,
    cloudClient:
        supportsApple ? null : ref.watch(aliyunRealtimeAsrClientProvider),
  );
  ref.onDispose(service.close);
  return service;
});

final traceRecorderProvider = Provider<ChatTraceRecorder>((ref) {
  final runtime = ref.watch(appBootstrapRuntimeProvider);
  if (runtime != null) {
    return runtime.traceRecorder;
  }
  return ChatTraceRecorder();
});

/// Pending input belongs to the target session across execution attempts.
final followUpDispatchQueueProvider =
    Provider.family<FollowUpDispatchQueue, int>((ref, groupId) {
  return ref.watch(chatRecoveryRepositoryProvider).followUps(groupId);
});

/// A new conversation can receive input while its first database write waits.
/// Keep separate drafts isolated until the coordinator transfers the queue.
final draftFollowUpDispatchQueueProvider = Provider.autoDispose
    .family<FollowUpDispatchQueue, DateTime>((ref, createdAt) {
  return ref.watch(chatRecoveryRepositoryProvider).draftFollowUps(createdAt);
});

final activeTurnStatusResolverProvider =
    Provider<ActiveTurnStatusResolver>((ref) {
  return const ActiveTurnStatusResolver();
});

final latestMessageRunningStatusResolverProvider =
    Provider<LatestMessageRunningStatusResolver>((ref) {
  return const LatestMessageRunningStatusResolver();
});

/// Local schedule service used by saved Personal Task receipts.
final personalTaskChatServiceProvider = Provider<PersonalTaskService?>(
    (ref) => ref.watch(appBootstrapRuntimeProvider)?.personalTaskService);

final toolUiRendererRegistryProvider = Provider<ToolUiRendererRegistry>((ref) {
  return const ToolUiRendererRegistry(
    renderers: [
      CompactToolRowToolUiRenderer(
        toolName: 'Read',
        workflowMapper: _buildReadWorkflowRow,
        resultMapper: _buildReadResultRow,
      ),
      CompactToolRowToolUiRenderer(
        toolName: 'LS',
        workflowMapper: _buildLsWorkflowRow,
        resultMapper: _buildLsResultRow,
      ),
      CompactToolRowToolUiRenderer(
        toolName: 'Grep',
        workflowMapper: _buildGrepWorkflowRow,
        resultMapper: _buildGrepResultRow,
      ),
      CompactToolRowToolUiRenderer(
        toolName: 'Glob',
        workflowMapper: _buildGlobWorkflowRow,
        resultMapper: _buildGlobResultRow,
      ),
      ...hostCapabilityCompactToolRenderers,
      WriteToolUiRenderer(),
      EditToolUiRenderer(),
      CreateArtifactGuidelineToolUiRenderer(),
      CreateArtifactToolUiRenderer(),
      CreateArtifactGuidelineToolUiRenderer.application(),
      CreateArtifactToolUiRenderer.application(),
      WebSearchToolUiRenderer(),
      FetchWebpageToolUiRenderer(),
      GenerateImageToolUiRenderer(),
      SkillReadToolUiRenderer(),
      CreatePersonalTaskToolUiRenderer(),
      AssistantTaskToolUiRenderer(),
      DelegateReadonlyToolUiRenderer(),
    ],
  );
});

final chatTimelineProjectionServiceProvider =
    Provider<ChatTimelineProjectionService>((ref) => _timelineService(ref,
        order: ref.watch(chatTimelineOrderAnchorStoreProvider)));

/// Saved pages must never retire ordering anchors belonging to a live response.
final savedTimelineServiceProvider =
    Provider.autoDispose<ChatTimelineProjectionService>(
        (ref) => _timelineService(ref));

ChatTimelineProjectionService _timelineService(Ref ref,
    {ChatTimelineOrderAnchorStore? order}) {
  final artifactFileStorage = ref.watch(artifactFileStorageServiceProvider);
  return ChatTimelineProjectionService(
    artifactTurnResolver: artifactFileStorage == null
        ? null
        : ArtifactTurnResolver(fileStorageService: artifactFileStorage),
    toolBlockProjector: ToolPresentationBlockProjector(
      registry: ref.watch(toolUiRendererRegistryProvider),
    ),
    orderAnchorStore: order,
    answerUiEngine: ref.watch(answerUiEngineProvider),
  );
}

final chatTimelineOrderAnchorStoreProvider =
    Provider<ChatTimelineOrderAnchorStore>(
  (ref) => ChatTimelineOrderAnchorStore(),
);

final artifactFileStorageServiceProvider =
    Provider<ArtifactFileStorageService?>((ref) {
  return ref.watch(appBootstrapRuntimeProvider)?.artifactFileStorageService;
});

final artifactThemeTokenMapperProvider = Provider<ArtifactThemeTokenMapper>(
    (ref) => const ArtifactThemeTokenMapper());

final artifactGuidelineContractBuilderProvider =
    Provider<ArtifactGuidelineContractBuilder>(
  (ref) => const ArtifactGuidelineContractBuilder(),
);

// 聊天服务提供者
final chatServiceProvider = Provider<ChatService>((ref) {
  return ref.watch(chatServiceFactoryProvider);
});

// 聊天服务工厂提供者
final chatServiceFactoryProvider = Provider<ChatService>((ref) {
  final runtime = ref.watch(appBootstrapRuntimeProvider);
  if (runtime != null) {
    return runtime.chatService;
  }
  throw UnimplementedError('bootstrap runtime 尚未完成，chatService 不可用');
});

final chatTurnRepositoryProvider = Provider<ChatTurnRepository>((ref) {
  return ChatTurnRepository(ref.watch(databaseProvider));
});

final chatEventRepositoryProvider = Provider<ChatEventRepository>((ref) {
  return ref.watch(appBootstrapRuntimeProvider)?.chatEventRepository ??
      ChatEventRepository(ref.watch(databaseProvider));
});

final sessionContextSnapshotRepositoryProvider =
    Provider<SessionContextSnapshotRepository>((ref) {
  return SessionContextSnapshotRepository(ref.watch(databaseProvider));
});

final sessionRuntimeMarkerRepositoryProvider =
    Provider<SessionRuntimeMarkerRepository>((ref) {
  return SessionRuntimeMarkerRepository(ref.watch(databaseProvider));
});

final sessionRuntimeConfigRepositoryProvider =
    Provider<SessionRuntimeConfigRepository>((ref) {
  return SessionRuntimeConfigRepository(ref.watch(databaseProvider));
});

final sessionRuntimeConfigServiceProvider =
    Provider<SessionRuntimeConfigService>((ref) {
  AppSettingsRepository? settingsRepository;
  SessionRuntimeConfigRepository? runtimeConfigRepository;
  try {
    settingsRepository = ref.watch(appSettingsRepositoryProvider);
  } on UnimplementedError {
    settingsRepository = null;
  }
  try {
    runtimeConfigRepository = ref.watch(sessionRuntimeConfigRepositoryProvider);
  } on UnimplementedError {
    runtimeConfigRepository = null;
  }
  return SessionRuntimeConfigService(
    settingsRepository: settingsRepository,
    runtimeConfigRepository: runtimeConfigRepository,
  );
});

final sessionLlmConfigResolverProvider =
    Provider<SessionLlmConfigResolver>((ref) {
  return SessionLlmConfigResolver(ref.watch(appSettingsRepositoryProvider));
});

final sessionContextProjectorProvider =
    Provider<SessionContextProjector>((ref) => SessionContextProjector());

final workspaceBindingServiceProvider = Provider<WorkspaceBindingService>(
  (ref) => WorkspaceBindingService(),
);

final runtimeUserContextServiceProvider = Provider<RuntimeUserContextService>(
  (ref) => RuntimeUserContextService(
    skillCatalogProvider: () async {
      return ref.read(skillRuntimeServiceProvider).listSkillCatalogEntries();
    },
    workspaceIdResolver: (groupId) async {
      if (groupId == null) {
        return null;
      }
      return (await ref.read(databaseProvider).getGroupById(groupId))
          ?.workspaceId;
    },
    additionalSectionsProvider: ref.watch(productRuntimeContextProvider),
    workspaceBindingService: ref.watch(workspaceBindingServiceProvider),
  ),
);

final enabledSkillCatalogProvider =
    FutureProvider<List<SkillCatalogEntry>>((ref) {
  return ref.read(skillRuntimeServiceProvider).listUserInvocableSkills();
});

final skillStorageServiceProvider = Provider<SkillStorageService>((ref) {
  final runtime = ref.watch(appBootstrapRuntimeProvider);
  if (runtime != null) {
    return runtime.skillStorageService;
  }
  return SkillStorageService();
});

final gitHubSkillSourceResolverProvider =
    Provider<GitHubSkillSourceResolver>((ref) {
  final runtime = ref.watch(appBootstrapRuntimeProvider);
  if (runtime != null) {
    return runtime.gitHubSkillSourceResolver;
  }
  return const GitHubSkillSourceResolver();
});

final gitHubSkillFetcherProvider = Provider<GitHubSkillFetcher>((ref) {
  final runtime = ref.watch(appBootstrapRuntimeProvider);
  if (runtime != null) {
    return runtime.gitHubSkillFetcher;
  }
  return GitHubSkillFetcher();
});

final skillIndexServiceProvider = Provider<SkillIndexService>((ref) {
  final runtime = ref.watch(appBootstrapRuntimeProvider);
  if (runtime != null) {
    return runtime.skillIndexService;
  }
  return SkillIndexService(
    storageService: ref.watch(skillStorageServiceProvider),
  );
});

final skillRuntimeServiceProvider = Provider<SkillRuntimeService>((ref) {
  final runtime = ref.watch(appBootstrapRuntimeProvider);
  if (runtime != null) {
    return runtime.skillRuntimeService;
  }
  return SkillRuntimeService(
    storageService: ref.watch(skillStorageServiceProvider),
    settingsRepository: ref.watch(appSettingsRepositoryProvider),
    indexService: ref.watch(skillIndexServiceProvider),
  );
});

final skillInstallerServiceProvider = Provider<SkillInstallerService>((ref) {
  final runtime = ref.watch(appBootstrapRuntimeProvider);
  if (runtime != null) {
    return runtime.skillInstallerService;
  }
  return SkillInstallerService(
    storageService: ref.watch(skillStorageServiceProvider),
    sourceResolver: ref.watch(gitHubSkillSourceResolverProvider),
    fetcher: ref.watch(gitHubSkillFetcherProvider),
  );
});

final sessionRuntimeMarkerServiceProvider =
    Provider<SessionRuntimeMarkerService>((ref) {
  return SessionRuntimeMarkerService(
    repository: ref.watch(sessionRuntimeMarkerRepositoryProvider),
  );
});

final modelBudgetRegistryProvider =
    Provider<ModelBudgetRegistry>((ref) => ModelBudgetRegistry());

final modelCapabilityResolverProvider =
    Provider<ModelCapabilityResolver>((ref) {
  return ModelCapabilityResolver(
    settingsRepository: ref.watch(appSettingsRepositoryProvider),
    budgetRegistry: ref.watch(modelBudgetRegistryProvider),
    providerSources: [
      AnthropicModelCapabilitySource(),
      DeepSeekModelCapabilitySource(),
      GeminiModelCapabilitySource(),
    ],
  );
});

final sessionTokenBudgetServiceProvider = Provider<SessionTokenBudgetService>(
  (ref) => SessionTokenBudgetService(
    modelBudgetRegistry: ref.watch(modelBudgetRegistryProvider),
    modelCapabilityResolver: ref.watch(modelCapabilityResolverProvider),
  ),
);

final sessionSummaryServiceProvider = Provider<SessionSummaryService>((ref) {
  return SessionSummaryService(chatService: ref.watch(chatServiceProvider));
});

final sessionContextServiceProvider = Provider<SessionContextService>((ref) {
  return SessionContextService(
    chatTurnRepository: ref.watch(chatTurnRepositoryProvider),
    chatEventRepository: ref.watch(chatEventRepositoryProvider),
    snapshotRepository: ref.watch(sessionContextSnapshotRepositoryProvider),
    chatStorage: ref.watch(databaseProvider),
    contextProjector: ref.watch(sessionContextProjectorProvider),
    tokenBudgetService: ref.watch(sessionTokenBudgetServiceProvider),
    summaryService: ref.watch(sessionSummaryServiceProvider),
    chatService: ref.watch(chatServiceProvider),
    runtimeUserContextService: ref.watch(runtimeUserContextServiceProvider),
    settingsRepository: ref.watch(appSettingsRepositoryProvider),
    runtimeConfigRepository: ref.watch(sessionRuntimeConfigRepositoryProvider),
    runtimeConfigResolver: ref.watch(sessionLlmConfigResolverProvider),
  );
});

final sessionContextInspectorServiceProvider =
    Provider<SessionContextInspectorService>((ref) {
  return SessionContextInspectorService(
    sessionContextService: ref.watch(sessionContextServiceProvider),
    tokenBudgetService: ref.watch(sessionTokenBudgetServiceProvider),
    chatTurnRepository: ref.watch(chatTurnRepositoryProvider),
    chatEventRepository: ref.watch(chatEventRepositoryProvider),
  );
});

final turnHarnessFactoryProvider = Provider<TurnHarness Function(int)?>((ref) {
  return ref.watch(appBootstrapRuntimeProvider)?.createTurnHarness;
});

CompactToolRowModel _buildReadWorkflowRow(List<ToolWorkflowStep> steps) {
  final latestStep = steps.isEmpty ? null : steps.last;
  final filePath = latestStep == null
      ? ''
      : workspaceDisplayPath(
          (latestStep.details['file_path'] ?? '').toString().trim());
  return CompactToolRowModel(
    actionLabel: '读取',
    primaryText: filePath.isEmpty ? '文件' : filePath,
    targetHint: filePath.isEmpty ? null : filePath,
    statusLabel: latestStep == null ? '已提议' : _statusLabelForStep(latestStep),
    status: _statusForStep(latestStep),
    isRunning: latestStep?.status == ToolWorkflowStepStatus.running,
  );
}

CompactToolRowModel _buildReadResultRow(ToolResult result) {
  final filePath =
      workspaceDisplayPath((result.data['filePath'] ?? '').toString().trim());
  return CompactToolRowModel(
    actionLabel: '读取',
    primaryText: filePath.isNotEmpty
        ? filePath
        : result.status == ToolExecutionStatus.success
            ? '已读取文件'
            : '文件',
    targetHint: filePath.isEmpty ? null : filePath,
    statusLabel: result.statusLabel,
    status: _statusForResult(result),
    isRunning: false,
  );
}

CompactToolRowModel _buildLsWorkflowRow(List<ToolWorkflowStep> steps) {
  final latestStep = steps.isEmpty ? null : steps.last;
  final pathValue =
      latestStep == null ? '' : (latestStep.details['path'] ?? '').toString();
  return CompactToolRowModel(
    actionLabel: '列目录',
    primaryText: _compactDirectoryPath(pathValue),
    statusLabel: latestStep == null ? '已提议' : _statusLabelForStep(latestStep),
    status: _statusForStep(latestStep),
    isRunning: latestStep?.status == ToolWorkflowStepStatus.running,
  );
}

CompactToolRowModel _buildLsResultRow(ToolResult result) {
  final pathValue = (result.data['path'] ?? '').toString();
  return CompactToolRowModel(
    actionLabel: '列目录',
    primaryText: _compactDirectoryPath(pathValue),
    statusLabel: result.statusLabel,
    status: _statusForResult(result),
    isRunning: false,
  );
}

CompactToolRowModel _buildGrepWorkflowRow(List<ToolWorkflowStep> steps) {
  final latestStep = steps.isEmpty ? null : steps.last;
  final pattern = latestStep == null
      ? ''
      : (latestStep.details['pattern'] ?? '').toString();
  final pathValue =
      latestStep == null ? '' : (latestStep.details['path'] ?? '').toString();
  return CompactToolRowModel(
    actionLabel: '搜索',
    primaryText: _grepPrimaryText(pattern: pattern, pathValue: pathValue),
    statusLabel: latestStep == null ? '已提议' : _statusLabelForStep(latestStep),
    status: _statusForStep(latestStep),
    isRunning: latestStep?.status == ToolWorkflowStepStatus.running,
  );
}

CompactToolRowModel _buildGrepResultRow(ToolResult result) {
  return CompactToolRowModel(
    actionLabel: '搜索',
    primaryText: _grepPrimaryText(
      pattern: (result.data['pattern'] ?? '').toString(),
      pathValue: (result.data['path'] ?? '').toString(),
    ),
    statusLabel: result.statusLabel,
    status: _statusForResult(result),
    isRunning: false,
  );
}

CompactToolRowModel _buildGlobWorkflowRow(List<ToolWorkflowStep> steps) {
  final latestStep = steps.isEmpty ? null : steps.last;
  final pattern = latestStep == null
      ? ''
      : (latestStep.details['pattern'] ?? '').toString();
  final pathValue =
      latestStep == null ? '' : (latestStep.details['path'] ?? '').toString();
  return CompactToolRowModel(
    actionLabel: '查找文件',
    primaryText: _globPrimaryText(pattern: pattern, pathValue: pathValue),
    statusLabel: latestStep == null ? '已提议' : _statusLabelForStep(latestStep),
    status: _statusForStep(latestStep),
    isRunning: latestStep?.status == ToolWorkflowStepStatus.running,
  );
}

CompactToolRowModel _buildGlobResultRow(ToolResult result) {
  return CompactToolRowModel(
    actionLabel: '查找文件',
    primaryText: _globPrimaryText(
      pattern: (result.data['pattern'] ?? '').toString(),
      pathValue: (result.data['path'] ?? '').toString(),
    ),
    statusLabel: result.statusLabel,
    status: _statusForResult(result),
    isRunning: false,
  );
}

String _statusLabelForStep(ToolWorkflowStep step) {
  switch (step.status) {
    case ToolWorkflowStepStatus.awaitingConfirmation:
      return '待确认';
    case ToolWorkflowStepStatus.running:
      return '执行中';
    case ToolWorkflowStepStatus.completed:
      return '完成';
    case ToolWorkflowStepStatus.failed:
      return '失败';
    case ToolWorkflowStepStatus.cancelled:
      return '已取消';
    case ToolWorkflowStepStatus.proposed:
      return '已提议';
  }
}

/// 将工作流 step 映射到紧凑工具行的语义状态。
/// 颜色由 widget 端从主题 token 解析，不在这里烘焙具体 Color。
CompactToolRowStatus _statusForStep(ToolWorkflowStep? step) {
  switch (step?.status) {
    case ToolWorkflowStepStatus.completed:
      return CompactToolRowStatus.success;
    case ToolWorkflowStepStatus.failed:
    case ToolWorkflowStepStatus.cancelled:
      return CompactToolRowStatus.warning;
    case ToolWorkflowStepStatus.awaitingConfirmation:
    case ToolWorkflowStepStatus.running:
    case ToolWorkflowStepStatus.proposed:
    case null:
      return CompactToolRowStatus.running;
  }
}

/// 将工具最终结果映射到紧凑工具行的语义状态。
CompactToolRowStatus _statusForResult(ToolResult result) {
  return result.status == ToolExecutionStatus.success
      ? CompactToolRowStatus.success
      : CompactToolRowStatus.warning;
}

String _compactDirectoryPath(String rawPath) {
  final normalized = workspaceDisplayPath(rawPath).trim().replaceAll('\\', '/');
  if (normalized.isEmpty) {
    return '.';
  }

  final segments = normalized
      .split('/')
      .where((segment) => segment.trim().isNotEmpty)
      .toList();
  if (segments.isEmpty) {
    return normalized;
  }
  return _compactDirectory(segments);
}

String _grepPrimaryText({
  required String pattern,
  required String pathValue,
}) {
  final trimmedPattern = pattern.trim();
  final trimmedPath = pathValue.trim();
  if (trimmedPattern.isEmpty && trimmedPath.isEmpty) {
    return '文件内容';
  }
  if (trimmedPattern.isEmpty) {
    return _compactDirectoryPath(trimmedPath);
  }
  final quotedPattern = '"${_compactPattern(trimmedPattern)}"';
  if (trimmedPath.isEmpty) {
    return quotedPattern;
  }
  return '$quotedPattern · ${_compactDirectoryPath(trimmedPath)}';
}

String _globPrimaryText({
  required String pattern,
  required String pathValue,
}) {
  final trimmedPattern = pattern.trim();
  final trimmedPath = pathValue.trim();
  if (trimmedPattern.isEmpty && trimmedPath.isEmpty) {
    return '匹配路径';
  }
  if (trimmedPattern.isEmpty) {
    return _compactDirectoryPath(trimmedPath);
  }
  final compactPattern = _compactPattern(trimmedPattern);
  if (trimmedPath.isEmpty) {
    return compactPattern;
  }
  return '$compactPattern · ${_compactDirectoryPath(trimmedPath)}';
}

String _compactDirectory(List<String> segments) {
  if (segments.isEmpty) {
    return '';
  }
  if (segments.length <= 3) {
    return segments.join('/');
  }
  return '${segments.first}/${segments[1]}/.../${segments.last}';
}

String _compactPattern(String value) {
  if (value.length <= 32) {
    return value;
  }
  return '${value.substring(0, 14)}...${value.substring(value.length - 12)}';
}
