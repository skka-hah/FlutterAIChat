import 'package:flutter/foundation.dart';

import '../services/application/capabilities.dart';
import '../services/calendar/calendar_reader_service.dart';
import '../services/location/host_location_service.dart';
import '../services/tool_executor.dart';
import '../services/tool_policy_service.dart';
import '../services/image_generation_config_resolver.dart';
import '../services/skills/skill_runtime_service.dart';
import '../services/vision/host_vision_service.dart';
import '../repositories/app_settings_repository.dart';
import 'core/request_limiter.dart';
import 'core/tool_handler.dart';
import 'core/tool_runtime_registry.dart';
import 'handlers/artifact_source_publisher.dart';
import 'handlers/ask_user_question_tool_handler.dart';
import 'handlers/assistant_task_tool_handlers.dart';
import 'handlers/call_tool_handler.dart';
import 'handlers/create_application_guideline_tool_handler.dart';
import 'handlers/create_application_tool_handler.dart';
import 'handlers/create_calendar_event_tool_handler.dart';
import 'handlers/create_artifact_tool_handler.dart';
import 'handlers/create_artifact_guideline_tool_handler.dart';
import 'handlers/create_reminder_tool_handler.dart';
import 'handlers/create_personal_task_tool_handler.dart';
import 'handlers/create_skill_tool_handler.dart';
import 'handlers/deep_wiki_structure_tool_handler.dart';
import 'handlers/delete_tool_handler.dart';
import 'handlers/delegate_readonly_tool_handler.dart';
import 'handlers/edit_tool_handler.dart';
import 'handlers/export_document_tool_handler.dart';
import 'handlers/extract_image_text_tool_handler.dart';
import 'handlers/fetch_webpage_tool_handler.dart';
import 'handlers/generate_image_tool_handler.dart';
import 'handlers/get_current_location_tool_handler.dart';
import 'handlers/glob_tool_handler.dart';
import 'handlers/grep_tool_handler.dart';
import 'handlers/image_search_tool_handler.dart';
import 'handlers/inspect_application_tool_handler.dart';
import 'handlers/inspect_document_tool_handler.dart';
import 'handlers/inspect_video_tool_handler.dart';
import 'handlers/list_calendar_events_tool_handler.dart';
import 'handlers/ls_tool_handler.dart';
import 'handlers/read_tool_handler.dart';
import 'handlers/remote_mcp_tool_handler.dart';
import 'handlers/scan_image_code_tool_handler.dart';
import 'handlers/search_chat_history_tool_handler.dart';
import 'handlers/share_result_tool_handler.dart';
import 'handlers/skill_tool_handler.dart';
import 'handlers/tool_search_tool_handler.dart';
import 'handlers/update_assistant_personality_tool_handler.dart';
import 'handlers/web_search_tool_handler.dart';
import 'handlers/write_tool_handler.dart';

/// Builds the default runtime registry by wiring built-in tool handlers to the
/// host adapters exposed by [ToolExecutor].
/// [maxConcurrentSearchRequests] limits outgoing requests across single,
/// batched and image searches in this execution.
ToolRuntimeRegistry buildDefaultToolRuntimeRegistry({
  required ToolExecutor toolExecutor,
  int maxConcurrentSearchRequests = 10,
  SkillRuntimeService? skillRuntimeService,
  AppSettingsRepository? appSettingsRepository,
  CreateArtifactToolHandler? createArtifactHandler,
  CreateArtifactGuidelineToolHandler? createArtifactGuidelineHandler,
  ArtifactSourcePublisher? applicationPublisher,
  bool? applicationPlatformSupported,
  DelegateReadonlyToolHandler? delegateReadonlyHandler,
  DeepWikiStructureToolHandler? deepWikiStructureHandler,
  List<RemoteMcpToolHandler> remoteMcpHandlers = const <RemoteMcpToolHandler>[],
  CalendarEventsReader? calendarEventsReader,
  HostLocationService? hostLocationService,
  HostVisionService? hostVisionService,
  bool? supportsLocation,
  bool? supportsVision,
  CreatePersonalTaskToolHandler? createPersonalTaskHandler,
  DelegateAssistantTaskToolHandler? delegateAssistantTaskHandler,
  ContinueAssistantTaskToolHandler? continueAssistantTaskHandler,
  ListAssistantTasksToolHandler? listAssistantTasksHandler,
  GetAssistantTaskResultToolHandler? getAssistantTaskResultHandler,
  UpdateAssistantPersonalityToolHandler? updateAssistantPersonalityHandler,
  CreateSkillToolHandler? createSkillHandler,
  List<ToolHandler> extraHandlers = const <ToolHandler>[],
  InspectDocumentToolHandler? inspectDocumentHandler,
  InspectVideoToolHandler? inspectVideoHandler,
  ExportDocumentToolHandler? exportDocumentHandler,
  bool enableDeferredToolDiscovery = false,
  ToolPolicyService? toolPolicyService,
  String Function()? runtimePlatformProvider,
}) {
  // Omit both handlers at the registry boundary so a stale call also cannot
  // execute without a supported host, a policy source and local storage.
  final supportsApps =
      applicationPlatformSupported ?? ApplicationCapabilities.platformSupported;
  final locationEnabled = supportsLocation ??
      (hostLocationService != null || _defaultLocationPlatformSupported());
  final resolvedLocationService =
      locationEnabled ? (hostLocationService ?? HostLocationService()) : null;
  final visionEnabled = supportsVision ??
      (hostVisionService != null || HostVisionService.platformSupported);
  final resolvedVisionService =
      visionEnabled ? (hostVisionService ?? HostVisionService()) : null;
  Future<Set<String>> availableModules() async =>
      ApplicationCapabilities.available(
          await appSettingsRepository!.getBlockedToolNames());

  // Count each provider request, including individual queries inside a batch.
  // The batch's own lower cap leaves capacity for independent single lookups.
  final searchSlots = RequestLimiter(maxConcurrentSearchRequests);
  Future<ToolResult> search({
    required String query,
    int? maxResults,
    bool includeImages = false,
    WebSearchOptions? options,
  }) =>
      searchSlots.run(() => toolExecutor.executeWebSearch(
            query: query,
            maxResults: maxResults,
            includeImages: includeImages,
            options: options,
          ));

  late final ToolRuntimeRegistry registry;
  final builtInHandlers = [
    if (enableDeferredToolDiscovery) ...[
      ToolSearchToolHandler(
        registryProvider: () => registry,
        toolPolicyServiceProvider: () => toolPolicyService,
        platformProvider: runtimePlatformProvider,
      ),
      CallToolHandler(
        platformProvider: runtimePlatformProvider,
      ),
    ],
    if (delegateReadonlyHandler != null) delegateReadonlyHandler,
    if (deepWikiStructureHandler != null) deepWikiStructureHandler,
    if (createPersonalTaskHandler != null) createPersonalTaskHandler,
    if (delegateAssistantTaskHandler != null) delegateAssistantTaskHandler,
    if (continueAssistantTaskHandler != null) continueAssistantTaskHandler,
    if (listAssistantTasksHandler != null) listAssistantTasksHandler,
    if (getAssistantTaskResultHandler != null) getAssistantTaskResultHandler,
    if (updateAssistantPersonalityHandler != null)
      updateAssistantPersonalityHandler,
    if (createSkillHandler != null) createSkillHandler,
    if (createArtifactGuidelineHandler != null) createArtifactGuidelineHandler,
    if (createArtifactHandler != null) createArtifactHandler,
    if (supportsApps &&
        applicationPublisher != null &&
        appSettingsRepository != null) ...[
      CreateApplicationGuidelineToolHandler(
          availableModules: availableModules),
      CreateApplicationToolHandler(
        publisher: applicationPublisher,
        availableModules: availableModules,
      ),
      InspectApplicationToolHandler(
        artifactRepository: applicationPublisher.artifactRepository,
        fileStorageService: applicationPublisher.fileStorageService,
        availableModules: availableModules,
        compileReact: applicationPublisher.compileReact,
      ),
    ],
    if (skillRuntimeService != null)
      SkillToolHandler(
        skillRuntimeService: skillRuntimeService,
      ),
    AskUserQuestionToolHandler(),
    SearchChatHistoryToolHandler(
      searcher: toolExecutor.executeSearchChatHistory,
      rangeReader: toolExecutor.readChatHistoryRange,
      sourcesReader: toolExecutor.readChatHistorySources,
    ),
    WebSearchToolHandler(webSearcher: search),
    ImageSearchToolHandler(webSearcher: search),
    FetchWebpageToolHandler(
      webpageFetcher: ({
        required groupId,
        required url,
        required prompt,
        sideRuntimeConfigOverride,
      }) {
        return toolExecutor.executeFetchWebpage(
          groupId: groupId,
          url: url,
          prompt: prompt,
          sideRuntimeConfigOverride: sideRuntimeConfigOverride,
        );
      },
    ),
    GenerateImageToolHandler(
      imageGenerator: ({
        required prompt,
        required model,
        required size,
        required quality,
        format,
        background,
        provider,
        apiKey,
        baseUrl,
        List<ReferenceImageInput> referenceImages =
            const <ReferenceImageInput>[],
      }) async {
        final providers =
            await appSettingsRepository?.getProviders() ?? const [];
        final additionalConfig =
            await appSettingsRepository?.getAdditionalConfig() ?? const {};
        final imageConfig = const ImageGenerationConfigResolver().resolve(
          providers: providers,
          additionalConfig: additionalConfig,
        );
        if (imageConfig == null) {
          return const ToolResult(
            toolName: 'generate_image',
            status: ToolExecutionStatus.failure,
            summary: '生成图片失败',
            data: {'reason': 'image_generation_not_configured'},
            errorMessage: 'image_generation_not_configured',
          );
        }
        return toolExecutor.executeGenerateImage(
          prompt: prompt,
          model: _resolveOptionalString(model) ?? imageConfig.model,
          size: size,
          quality: _resolveOptionalString(quality) ?? imageConfig.qualityDefault,
          format: format,
          background: background,
          provider: _resolveOptionalString(provider) ?? imageConfig.providerId,
          apiKey: apiKey ?? imageConfig.apiKey,
          baseUrl: baseUrl ?? imageConfig.baseUrl,
          referenceImages: referenceImages,
        );
      },
      resolveRuntimeConfig: () async {
        final providers =
            await appSettingsRepository?.getProviders() ?? const [];
        final additionalConfig =
            await appSettingsRepository?.getAdditionalConfig() ?? const {};
        return const ImageGenerationConfigResolver().resolve(
          providers: providers,
          additionalConfig: additionalConfig,
        );
      },
    ),
    LsToolHandler(),
    GlobToolHandler(),
    GrepToolHandler(),
    ReadToolHandler(),
    inspectDocumentHandler ?? InspectDocumentToolHandler(),
    inspectVideoHandler ?? InspectVideoToolHandler(),
    exportDocumentHandler ?? ExportDocumentToolHandler(),
    DeleteToolHandler(),
    WriteToolHandler(
        applicationPublisher: supportsApps ? applicationPublisher : null),
    EditToolHandler(
        applicationPublisher: supportsApps ? applicationPublisher : null),
    CreateReminderToolHandler(
      reminderCreator: ({
        required title,
        dueAt,
        note,
      }) {
        return toolExecutor.executeCreateReminder(
          title: title,
          dueAt: dueAt,
          note: note,
        );
      },
    ),
    ListCalendarEventsToolHandler(
      calendarEventsReader:
          calendarEventsReader ?? const CalendarReaderService().listEvents,
    ),
    CreateCalendarEventToolHandler(
      calendarEventCreator: ({
        required title,
        required startAt,
        endAt,
        location,
        notes,
      }) {
        return toolExecutor.executeCreateCalendarEvent(
          title: title,
          startAt: startAt,
          endAt: endAt,
          location: location,
          notes: notes,
        );
      },
    ),
    ShareResultToolHandler(
      resultSharer: ({
        required text,
        subject,
      }) {
        return toolExecutor.executeShareResult(
          text: text,
          subject: subject,
        );
      },
    ),
    if (resolvedLocationService != null)
      GetCurrentLocationToolHandler(
        locationReader: resolvedLocationService.getCurrentLocation,
      ),
    if (resolvedVisionService != null) ...[
      ExtractImageTextToolHandler(visionService: resolvedVisionService),
      ScanImageCodeToolHandler(visionService: resolvedVisionService),
    ],
  ];
  final reservedNames = {
    for (final handler in builtInHandlers) handler.definition.name,
  };
  final safeRemoteMcpHandlers = [
    for (final handler in remoteMcpHandlers)
      if (reservedNames.add(handler.definition.name)) handler,
  ];
  final safeExtraHandlers = [
    for (final handler in extraHandlers)
      if (reservedNames.add(handler.definition.name)) handler,
  ];
  registry = ToolRuntimeRegistry(
    handlers: [
      ...builtInHandlers,
      ...safeRemoteMcpHandlers,
      ...safeExtraHandlers,
    ],
  );
  return registry;
}

bool _defaultLocationPlatformSupported() =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS);

String? _resolveOptionalString(String? value) {
  final trimmed = value?.trim();
  if (trimmed == null || trimmed.isEmpty) {
    return null;
  }
  return trimmed;
}
