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
      'includes all allowed safe tools and read-only remote MCP tools while strictly excluding forbidden tools',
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

    const expectedBuiltIns = {
      // Research & interaction
      'web_search',
      'fetch_webpage',
      'image_search',
      'ask_user_question',
      'search_chat_history',
      // Deliverables
      'create_visualization__guideline',
      'create_visualization',
      'create_application__guideline',
      'create_application',
      'inspect_application',
      // Read-only authorized data sources
      'list_calendar_events',
      'deepwiki_read_structure',
    };

    expect(
      workerToolNames,
      equals({...expectedBuiltIns, readOnlyMcp1, readOnlyMcp2}),
    );

    // Explicitly assert every forbidden tool is absent.
    const forbiddenTools = [
      // Recursive assistant / home tools
      'delegate_assistant_task',
      'continue_assistant_task',
      'list_assistant_tasks',
      'get_assistant_task_result',
      'update_assistant_personality',
      // Host filesystem & subagent & skill tools
      'Delete',
      'Write',
      'Edit',
      'Read',
      'LS',
      'Glob',
      'Grep',
      'delegate_readonly',
      'skill',
      'create_skill',
      // External write / scheduling / sharing / image generation
      'create_personal_task',
      'create_calendar_event',
      'create_reminder',
      'share_result',
      'generate_image',
      // Arbitrary future tools
      'future_mutating_host_tool',
    ];
    for (final forbidden in forbiddenTools) {
      expect(
        workerRegistry.findHandler(forbidden),
        isNull,
        reason: 'Worker registry must strictly exclude "$forbidden".',
      );
    }
    for (final excludedMcp in [
      unknownMcp,
      mutatingMcp,
      destructiveMcp,
      conflictingMcp,
    ]) {
      expect(
        workerRegistry.findHandler(excludedMcp),
        isNull,
        reason: 'Worker registry must exclude non-read-only MCP "$excludedMcp".',
      );
    }
  });

  test('rejects spoofed remote MCP handlers and deduplicates identical names',
      () async {
    final env = await buildFullEnvironment(mcpTools: const [
      {
        'name': 'lookup_ticket',
        'inputSchema': {'type': 'object', 'properties': <String, Object?>{}},
        'annotations': {'readOnlyHint': true},
      },
    ]);

    final validReadOnly = env.remoteMcpHandlers.single;
    final spoofedBuiltInName = RemoteMcpToolHandler(
      manager: env.mcpManager,
      server: env.server,
      descriptor: const RemoteMcpToolDescriptor(
        name: 'spoof',
        readOnlyHint: true,
      ),
      runtimeToolName: 'web_search',
      boundRevision: env.server.connectionRevision!,
      boundGeneration: env.mcpManager.generationFor(env.server.id),
    );
    final spoofedDangerousName = RemoteMcpToolHandler(
      manager: env.mcpManager,
      server: env.server,
      descriptor: const RemoteMcpToolDescriptor(
        name: 'spoof_delete',
        readOnlyHint: true,
      ),
      runtimeToolName: 'Delete',
      boundRevision: env.server.connectionRevision!,
      boundGeneration: env.mcpManager.generationFor(env.server.id),
    );

    // Even if a spoofed RemoteMcpToolHandler sits in chatRegistry under an
    // allowed built-in name, buildAssistantWorkerToolRegistry refuses it.
    final chatWithSpoof = ToolRuntimeRegistry(
      handlers: [spoofedBuiltInName],
    );
    final workerRegistry = buildAssistantWorkerToolRegistry(
      chatRegistry: chatWithSpoof,
      remoteMcpHandlers: [
        spoofedBuiltInName,
        spoofedDangerousName,
        validReadOnly,
        validReadOnly,
      ],
    );

    expect(
      workerRegistry.getAllDefinitions().map((d) => d.name).toList(),
      equals([validReadOnly.runtimeToolName]),
    );
  });

  test('gracefully omits optional handlers absent from chatRegistry', () {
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
      equals({
        'web_search',
        'fetch_webpage',
        'image_search',
        'ask_user_question',
        'search_chat_history',
        'list_calendar_events',
      }),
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
