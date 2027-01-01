import 'dart:convert';
import 'dart:io';

import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/mcp/remote_mcp_server.dart';
import 'package:ai_chat/models/tool/tool_definition.dart';
import 'package:ai_chat/models/tool/tool_policy.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/artifact_repository.dart';
import 'package:ai_chat/services/agent_run_manager.dart';
import 'package:ai_chat/services/artifact/artifact_file_storage_service.dart';
import 'package:ai_chat/services/assistant_profile_store.dart';
import 'package:ai_chat/services/assistant_worker_capabilities.dart';
import 'package:ai_chat/services/mcp/deep_wiki_connection.dart';
import 'package:ai_chat/services/mcp/remote_mcp_client.dart';
import 'package:ai_chat/services/mcp/remote_mcp_manager.dart';
import 'package:ai_chat/services/skills/github_skill_fetcher.dart';
import 'package:ai_chat/services/skills/github_skill_source_resolver.dart';
import 'package:ai_chat/services/skills/skill_installer_service.dart';
import 'package:ai_chat/services/skills/skill_runtime_service.dart';
import 'package:ai_chat/services/skills/skill_storage_service.dart';
import 'package:ai_chat/services/tool_executor.dart';
import 'package:ai_chat/services/tool_policy_service.dart';
import 'package:ai_chat/storage/web_chat_storage.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/tools/core/tool_argument_resolution.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/core/tool_handler.dart';
import 'package:ai_chat/tools/core/tool_runtime_registry.dart';
import 'package:ai_chat/tools/default_tool_runtime_registry.dart';
import 'package:ai_chat/tools/handlers/artifact_source_publisher.dart';
import 'package:ai_chat/tools/handlers/assistant_task_tool_handlers.dart';
import 'package:ai_chat/tools/handlers/create_artifact_guideline_tool_handler.dart';
import 'package:ai_chat/tools/handlers/create_artifact_tool_handler.dart';
import 'package:ai_chat/tools/handlers/create_personal_task_tool_handler.dart';
import 'package:ai_chat/tools/handlers/create_skill_tool_handler.dart';
import 'package:ai_chat/tools/handlers/deep_wiki_structure_tool_handler.dart';
import 'package:ai_chat/tools/handlers/delegate_readonly_tool_handler.dart';
import 'package:ai_chat/tools/handlers/remote_mcp_tool_handler.dart';
import 'package:ai_chat/tools/handlers/update_assistant_personality_tool_handler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  Future<
      ({
        AppSettingsRepository settings,
        ToolRuntimeRegistry fullChatRegistry,
        RemoteMcpManager mcpManager,
        RemoteMcpServerConfig server,
        List<RemoteMcpToolHandler> remoteMcpHandlers,
      })> buildFullEnvironment({
    List<Map<String, Object?>> mcpTools = const [
      {
        'name': 'lookup_ticket',
        'title': 'Lookup Ticket',
        'description': 'Reads one ticket.',
        'inputSchema': {'type': 'object', 'properties': <String, Object?>{}},
        'annotations': {'readOnlyHint': true},
      },
      {
        'name': 'list_docs',
        'title': 'List Docs',
        'description': 'Explicitly read-only and non-destructive.',
        'inputSchema': {'type': 'object', 'properties': <String, Object?>{}},
        'annotations': {'readOnlyHint': true, 'destructiveHint': false},
      },
      {
        'name': 'mystery_action',
        'title': 'Mystery Action',
        'description': 'No annotations at all.',
        'inputSchema': {'type': 'object', 'properties': <String, Object?>{}},
      },
      {
        'name': 'update_ticket',
        'title': 'Update Ticket',
        'description': 'Explicitly non-read-only.',
        'inputSchema': {'type': 'object', 'properties': <String, Object?>{}},
        'annotations': {'readOnlyHint': false, 'destructiveHint': false},
      },
      {
        'name': 'delete_ticket',
        'title': 'Delete Ticket',
        'description': 'Destructive tool.',
        'inputSchema': {'type': 'object', 'properties': <String, Object?>{}},
        'annotations': {'destructiveHint': true},
      },
      {
        'name': 'conflicting_delete',
        'title': 'Conflicting Delete',
        'description': 'Claims readOnlyHint=true AND destructiveHint=true.',
        'inputSchema': {'type': 'object', 'properties': <String, Object?>{}},
        'annotations': {'readOnlyHint': true, 'destructiveHint': true},
      },
    ],
  }) async {
    final tempDir =
        await Directory.systemTemp.createTemp('worker-capabilities-test-');
    addTearDown(() => tempDir.delete(recursive: true));

    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final settings = AppSettingsRepository(
      prefs,
      localDefaultsLoader: () async => null,
    );
    final storage = WebChatStorage.inMemory();
    final executor = ToolExecutor(chatStorage: storage);
    final publisher = ArtifactSourcePublisher(
      artifactRepository: ArtifactRepository(storage),
      fileStorageService: ArtifactFileStorageService(rootDirectory: tempDir),
    );
    final skillStorage = SkillStorageService(
      rootDirectoryProvider: () async => tempDir,
    );
    final skillRuntime = SkillRuntimeService(
      storageService: skillStorage,
      settingsRepository: settings,
    );
    final skillInstaller = SkillInstallerService(
      storageService: skillStorage,
      sourceResolver: const GitHubSkillSourceResolver(),
      fetcher: GitHubSkillFetcher(),
    );
    final profileStore = AssistantProfileStore(
      rootDirectoryProvider: () async => tempDir,
    );
    final deepWikiConnection = DeepWikiConnection(settings: settings);
    final mcpClientMock = _buildMockMcpHttpClient(mcpTools);
    final mcpManager = RemoteMcpManager(
      settings: settings,
      createClient: ({required endpoint, required authHeaders}) =>
          RemoteMcpClient(
        endpoint: endpoint,
        authHeaders: authHeaders,
        client: mcpClientMock,
      ),
    );
    addTearDown(mcpManager.dispose);

    final server = await mcpManager.saveAndConnectServer(
      name: 'Tracker MCP',
      endpointUrl: 'https://tracker.example.com/mcp',
      authMode: RemoteMcpAuthMode.none,
    );
    final remoteMcpHandlers = mcpManager.buildToolHandlers();

    Future<AssistantTaskReceipt> noopDelegate({
      required String requestId,
      required String prompt,
      required model,
      bool includeAttachments = true,
      required bool Function() ownsExecution,
      String? title,
      int? taskId,
    }) async =>
        const AssistantTaskReceipt(taskId: 1, title: 't', queued: false);

    final defaultRegistry = buildDefaultToolRuntimeRegistry(
      toolExecutor: executor,
      skillRuntimeService: skillRuntime,
      appSettingsRepository: settings,
      createArtifactGuidelineHandler: CreateArtifactGuidelineToolHandler(
        activeThemeSpecProvider: AppThemeSpec.claude,
      ),
      createArtifactHandler: CreateArtifactToolHandler.withPublisher(publisher),
      applicationPublisher: publisher,
      applicationPlatformSupported: true,
      deepWikiStructureHandler:
          DeepWikiStructureToolHandler(connection: deepWikiConnection),
      remoteMcpHandlers: remoteMcpHandlers,
      delegateAssistantTaskHandler: DelegateAssistantTaskToolHandler(
        ownsExecution: () => true,
        delegate: noopDelegate,
      ),
      continueAssistantTaskHandler: ContinueAssistantTaskToolHandler(
        ownsExecution: () => true,
        delegate: noopDelegate,
      ),
      listAssistantTasksHandler: ListAssistantTasksToolHandler(
        ownsExecution: () => true,
        list: ({required limit}) async => const [],
      ),
      updateAssistantPersonalityHandler: UpdateAssistantPersonalityToolHandler(
        store: profileStore,
        executionOwner: () => null,
        ownsExecution: () => true,
      ),
      createPersonalTaskHandler: CreatePersonalTaskToolHandler(
        ownsExecution: () => true,
        schedule: ({
          required title,
          required prompt,
          required runAt,
          required recurrence,
          required requestId,
        }) async =>
            throw UnimplementedError(),
      ),
      createSkillHandler: CreateSkillToolHandler(
        installer: skillInstaller,
        consumeApproval: (_) => true,
      ),
      delegateReadonlyHandler: DelegateReadonlyToolHandler(
        manager: AgentRunManager(),
        maxParallel: () async => 2,
        runChild: (_, __, ___) async => throw UnimplementedError(),
      ),
    );

    // Also include home/future tools that must never be inherited by workers.
    final fullChatRegistry = ToolRuntimeRegistry(
      handlers: [
        for (final definition in defaultRegistry.getAllDefinitions())
          defaultRegistry.findHandler(definition.name)!,
        _StubToolHandler('get_assistant_task_result'),
        _StubToolHandler('future_mutating_host_tool'),
      ],
    );

    return (
      settings: settings,
      fullChatRegistry: fullChatRegistry,
      mcpManager: mcpManager,
      server: server,
      remoteMcpHandlers: remoteMcpHandlers,
    );
  }

  test(
      'reuses all normal local chat tools and enabled MCP tools while excluding only home-only assistant tools',
      () async {
    final env = await buildFullEnvironment();
    final workerRegistry = buildAssistantWorkerToolRegistry(
      chatRegistry: env.fullChatRegistry,
      remoteMcpHandlers: env.remoteMcpHandlers,
    );

    final workerToolNames =
        workerRegistry.getAllDefinitions().map((d) => d.name).toSet();

    final readOnlyMcp1 = env.server.runtimeToolNameFor('lookup_ticket');
    final readOnlyMcp2 = env.server.runtimeToolNameFor('list_docs');
    final unknownMcp = env.server.runtimeToolNameFor('mystery_action');
    final mutatingMcp = env.server.runtimeToolNameFor('update_ticket');
    final destructiveMcp = env.server.runtimeToolNameFor('delete_ticket');
    final conflictingMcp = env.server.runtimeToolNameFor('conflicting_delete');

    // Workers inherit full normal chat capabilities (including files, skills,
    // subagents, image generation, calendar/reminders, and enabled MCP tools).
    const expectedReusedTools = {
      'web_search',
      'fetch_webpage',
      'image_search',
      'ask_user_question',
      'search_chat_history',
      'create_visualization__guideline',
      'create_visualization',
      'create_application__guideline',
      'create_application',
      'inspect_application',
      'generate_image',
      'skill',
      'create_skill',
      'delegate_readonly',
      'LS',
      'Glob',
      'Grep',
      'Read',
      'Write',
      'Edit',
      'Delete',
      'list_calendar_events',
      'create_calendar_event',
      'create_reminder',
      'share_result',
      'create_personal_task',
      'deepwiki_read_structure',
      'future_mutating_host_tool',
    };

    expect(
      workerToolNames,
      containsAll({
        ...expectedReusedTools,
        readOnlyMcp1,
        readOnlyMcp2,
        unknownMcp,
        mutatingMcp,
        destructiveMcp,
        conflictingMcp,
      }),
    );

    // Structural home-only assistant tools remain strictly excluded.
    for (final excluded in assistantWorkerExcludedToolNames) {
      expect(
        workerRegistry.findHandler(excluded),
        isNull,
        reason: 'Worker registry must strictly exclude "$excluded".',
      );
    }
  });

  test('deduplicates identical tool names when chatRegistry already holds MCP handlers',
      () async {
    final env = await buildFullEnvironment(mcpTools: const [
      {
        'name': 'lookup_ticket',
        'inputSchema': {'type': 'object', 'properties': <String, Object?>{}},
        'annotations': {'readOnlyHint': true},
      },
    ]);

    final validReadOnly = env.remoteMcpHandlers.single;
    final chatWithExisting = ToolRuntimeRegistry(
      handlers: [validReadOnly],
    );
    final workerRegistry = buildAssistantWorkerToolRegistry(
      chatRegistry: chatWithExisting,
      remoteMcpHandlers: [validReadOnly, validReadOnly],
    );

    expect(
      workerRegistry.getAllDefinitions().map((d) => d.name).toList(),
      equals([validReadOnly.runtimeToolName]),
    );
  });

  test('preserves minimal chatRegistry tools when optional platform handlers are absent',
      () {
    final storage = WebChatStorage.inMemory();
    final minimalChatRegistry = buildDefaultToolRuntimeRegistry(
      toolExecutor: ToolExecutor(chatStorage: storage),
      applicationPlatformSupported: false,
    );

    final workerRegistry = buildAssistantWorkerToolRegistry(
      chatRegistry: minimalChatRegistry,
    );

    expect(
      workerRegistry.getAllDefinitions().map((d) => d.name).toSet(),
      equals(minimalChatRegistry.getAllDefinitions().map((d) => d.name).toSet()),
    );
  });

  test(
      'preserves ToolPolicyService blocked-tool, DeepWiki, and Remote MCP availability enforcement',
      () async {
    final env = await buildFullEnvironment(mcpTools: const [
      {
        'name': 'lookup_ticket',
        'inputSchema': {'type': 'object', 'properties': <String, Object?>{}},
        'annotations': {'readOnlyHint': true},
      },
    ]);

    final readOnlyMcpName = env.server.runtimeToolNameFor('lookup_ticket');
    final mcpByName = {
      for (final h in env.remoteMcpHandlers) h.runtimeToolName: h,
    };
    var deepWikiConnected = false;

    final workerRegistry = buildAssistantWorkerToolRegistry(
      chatRegistry: env.fullChatRegistry,
      remoteMcpHandlers: env.remoteMcpHandlers,
    );
    final policy = ToolPolicyService(
      repository: env.settings,
      isDeepWikiAvailable: () async => deepWikiConnected,
      isDynamicToolAvailable: (name) async =>
          await mcpByName[name]?.isAvailable() ?? false,
    );

    // DeepWiki follows live connection state.
    final deepWikiDef =
        workerRegistry.findHandler('deepwiki_read_structure')!.definition;
    expect(
      (await policy.resolveToolAccess(deepWikiDef)).executionDecision,
      ToolPolicyDecision.blocked,
    );
    deepWikiConnected = true;
    expect(
      (await policy.resolveToolAccess(deepWikiDef)).executionDecision,
      ToolPolicyDecision.autoRun,
    );

    // Blocking web_search also blocks image_search.
    await env.settings.addBlockedToolName('web_search');
    expect(
      (await policy.resolveToolAccess(
        workerRegistry.findHandler('web_search')!.definition,
      ))
          .executionDecision,
      ToolPolicyDecision.blocked,
    );
    expect(
      (await policy.resolveToolAccess(
        workerRegistry.findHandler('image_search')!.definition,
      ))
          .executionDecision,
      ToolPolicyDecision.blocked,
    );

    // Blocking create_application blocks the full application tool trio.
    await env.settings.addBlockedToolName('create_application');
    for (final appTool in [
      'create_application',
      'create_application__guideline',
      'inspect_application',
    ]) {
      expect(
        (await policy.resolveToolAccess(
          workerRegistry.findHandler(appTool)!.definition,
        ))
            .executionDecision,
        ToolPolicyDecision.blocked,
      );
    }

    // Blocking list_calendar_events blocks it.
    await env.settings.addBlockedToolName('list_calendar_events');
    expect(
      (await policy.resolveToolAccess(
        workerRegistry.findHandler('list_calendar_events')!.definition,
      ))
          .executionDecision,
      ToolPolicyDecision.blocked,
    );

    // Read-only remote MCP tool runs while connected, then blocks when revoked.
    final mcpDef = workerRegistry.findHandler(readOnlyMcpName)!.definition;
    expect(
      (await policy.resolveToolAccess(mcpDef)).executionDecision,
      ToolPolicyDecision.autoRun,
    );
    await env.mcpManager.disconnectServer(env.server.id);
    expect(
      (await policy.resolveToolAccess(mcpDef)).executionDecision,
      ToolPolicyDecision.blocked,
    );
  });
}

class _StubToolHandler extends ToolHandler {
  _StubToolHandler(this._name);

  final String _name;

  @override
  ToolDefinition get definition => ToolDefinition(
        name: _name,
        title: _name,
        descriptionForModel: 'Stub tool $_name',
      );

  @override
  Future<ToolArgumentResolution> normalizeArguments({
    required Map<String, dynamic> rawArguments,
    required String userMessage,
    required List<ChatMessage> history,
    required DateTime now,
  }) async =>
      ToolArgumentResolution.valid(rawArguments);

  @override
  Future<ToolResult> execute(ToolExecutionContext context) async => ToolResult(
        toolName: _name,
        status: ToolExecutionStatus.success,
        summary: 'ok',
      );
}

http.Client _buildMockMcpHttpClient(List<Map<String, Object?>> tools) {
  return MockClient.streaming((request, body) async {
    final payload =
        jsonDecode(await body.bytesToString()) as Map<String, dynamic>;
    final method = payload['method'] as String;
    if (method == 'notifications/initialized') {
      return http.StreamedResponse(const Stream.empty(), 202);
    }
    final id = payload['id'] as int;
    final result = switch (method) {
      'initialize' => {
          'protocolVersion': '2025-03-26',
          'capabilities': {'tools': <String, Object?>{}},
        },
      'tools/list' => {'tools': tools},
      _ => <String, Object?>{},
    };
    return http.StreamedResponse(
      Stream.value(
        utf8.encode(jsonEncode({'jsonrpc': '2.0', 'id': id, 'result': result})),
      ),
      200,
      headers: const {
        'content-type': 'application/json',
        'mcp-session-id': 'worker-cap-session',
      },
    );
  });
}
