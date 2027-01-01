import 'dart:async';
import 'dart:convert';

import 'package:ai_chat/models/agent/model_tool_call.dart';
import 'package:ai_chat/models/agent/model_turn_decision.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/models/llm/llm_config.dart';
import 'package:ai_chat/models/mcp/remote_mcp_server.dart';
import 'package:ai_chat/models/tool/tool_invocation.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/chat_event_repository.dart';
import 'package:ai_chat/repositories/chat_turn_repository.dart';
import 'package:ai_chat/repositories/chat_turn_step_repository.dart';
import 'package:ai_chat/services/agent_planner_service.dart';
import 'package:ai_chat/services/agent_run_manager.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/mcp/remote_mcp_client.dart';
import 'package:ai_chat/services/mcp/remote_mcp_manager.dart';
import 'package:ai_chat/services/tool_call_service.dart';
import 'package:ai_chat/services/tool_executor.dart' show ToolExecutor;
import 'package:ai_chat/services/tool_policy_service.dart';
import 'package:ai_chat/services/transcript_builder_service.dart';
import 'package:ai_chat/services/turn_harness.dart';
import 'package:ai_chat/services/turn_verifier.dart';
import 'package:ai_chat/storage/web_chat_storage.dart';
import 'package:ai_chat/tools/default_tool_runtime_registry.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../testing/testing.dart';

void main() {
  test(
      'persists servers outside additionalConfig, discovers tools, and runs read-only MCP tool in TurnHarness',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final settings =
        AppSettingsRepository(prefs, localDefaultsLoader: () async => null);
    final serverMock = _StubRemoteMcpBackend(
      tools: const [
        {
          'name': 'lookup_ticket',
          'title': 'Lookup Ticket',
          'description': 'Reads one issue ticket by key.',
          'inputSchema': {
            'type': 'object',
            'properties': {
              'key': {'type': 'string', 'description': 'Ticket key'},
            },
            'required': ['key'],
          },
          'annotations': {'readOnlyHint': true},
        },
        {
          'name': 'update_ticket',
          'title': 'Update Ticket',
          'description': 'Updates one issue ticket.',
          'inputSchema': {
            'type': 'object',
            'properties': {
              'key': {'type': 'string'},
              'status': {'type': 'string'},
            },
            'required': ['key', 'status'],
          },
        },
      ],
      callHandler: (name, args) async => 'Ticket ${args['key']}: In Progress',
    );
    final manager = RemoteMcpManager(
      settings: settings,
      createClient: ({required endpoint, required authHeaders}) =>
          RemoteMcpClient(
        endpoint: endpoint,
        authHeaders: authHeaders,
        client: serverMock.client,
      ),
    );
    addTearDown(manager.dispose);

    final saved = await manager.saveAndConnectServer(
      name: 'Issue Tracker',
      endpointUrl: 'https://tracker.example.com/mcp',
      authMode: RemoteMcpAuthMode.bearer,
      authSecret: 'secret-tracker-token',
    );

    expect(saved.isConnected, isTrue);
    expect(saved.discoveredTools, hasLength(2));
    // Secrets must never leak into LLM additionalConfig.
    final additionalConfig = await settings.getAdditionalConfig();
    expect(jsonEncode(additionalConfig), isNot(contains('secret-tracker-token')));

    final storage = WebChatStorage.inMemory();
    final groupId = await storage.insertGroup(ChatGroup(title: 'MCP'));
    final turnRepo = ChatTurnRepository(storage);
    final stepRepo = ChatTurnStepRepository(storage);
    final eventRepo = ChatEventRepository(storage);
    final runManager = AgentRunManager();

    final turn = ChatTurn(
      groupId: groupId,
      status: ChatTurnStatus.running,
      providerStyle: ChatTurnProviderStyle.openaiChatCompletions,
      userInput: '帮我查 PROJ-42 状态',
    );
    final turnId = await turnRepo.createTurn(turn);

    final readToolName = saved.runtimeToolNameFor('lookup_ticket');
    final writeToolName = saved.runtimeToolNameFor('update_ticket');

    var round = 0;
    final llm = FakeBaseLLM(
      modelName: 'remote-mcp-test-planner',
      onPlanTurnDecision: (call) async {
        if (round++ == 0) {
          expect(
            call.availableTools.map((t) => t.name),
            containsAll([readToolName, writeToolName]),
          );
          return ModelTurnDecision(
            toolCalls: [
              ModelToolCall(
                providerCallId: 'call_mcp_1',
                toolName: readToolName,
                sequence: 0,
                arguments: const {'key': 'PROJ-42'},
              ),
            ],
            assistantMessage: null,
            providerState: const {},
            isTerminal: false,
          );
        }
        final receipt = call.carriers
            .whereType<SyntheticCarrier>()
            .singleWhere((c) => c.role == SyntheticRole.toolResult);
        expect(receipt.toolCallId, 'call_mcp_1');
        expect(receipt.content, contains('Ticket PROJ-42: In Progress'));
        expect(receipt.content, contains('untrusted external data'));
        return const ModelTurnDecision(
          toolCalls: [],
          assistantMessage: 'PROJ-42 当前状态为 In Progress。',
          providerState: {},
          isTerminal: true,
        );
      },
    );

    final run = runManager.start(
      groupId: groupId,
      execute: (activeRun) async {
        activeRun.bindTurn(turnId);
        final handlers = manager.buildToolHandlers(
          ownerActive: () => activeRun.phase == AgentRunPhase.running,
          ownerCancellation: activeRun.cancellationRequested,
        );
        final readHandler =
            handlers.firstWhere((h) => h.runtimeToolName == readToolName);
        final writeHandler =
            handlers.firstWhere((h) => h.runtimeToolName == writeToolName);
        expect(readHandler.definition.requiresConfirmation, isFalse);
        expect(readHandler.definition.isConcurrencySafe, isTrue);
        expect(writeHandler.definition.requiresConfirmation, isTrue);
        expect(writeHandler.definition.requiresBoundApproval, isTrue);

        final handlersByName = {for (final h in handlers) h.runtimeToolName: h};
        final executor = ToolExecutor(chatStorage: storage);
        final registry = buildDefaultToolRuntimeRegistry(
          toolExecutor: executor,
          remoteMcpHandlers: handlers,
        );
        final policy = ToolPolicyService(
          repository: settings,
          isDynamicToolAvailable: (name) async =>
              await handlersByName[name]?.isAvailable() ?? false,
        );
        final harness = TurnHarness(
          plannerService: AgentPlannerService(
            llm: llm,
            toolPolicyService: policy,
            availableTools: registry.getDefinitionsForPlatform('android'),
          ),
          turnRepository: turnRepo,
          turnStepRepository: stepRepo,
          eventRepository: eventRepo,
          transcriptBuilderService:
              TranscriptBuilderService(eventRepository: eventRepo),
          turnVerifier: TurnVerifier(),
          toolCallService: ToolCallService(
            runtimeRegistry: registry,
            toolExecutor: executor,
            toolPolicyService: policy,
          ),
          chatStorage: storage,
        );
        await harness
            .runTurn(
              turn: turn.copyWith(id: turnId),
              config: ChatConfig(systemPrompt: '', run: activeRun),
            )
            .drain<void>();
        return AgentRunOutcome.completed;
      },
    )!;

    expect(await run.done, AgentRunOutcome.completed);
    final updatedTurn = await turnRepo.getTurn(turnId);
    expect(updatedTurn?.status, ChatTurnStatus.completed);
    expect(serverMock.calledTools, ['lookup_ticket']);
  });

  test(
      'suspends mutating MCP tool for confirmation and blocks execution if disconnected before approval',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final settings =
        AppSettingsRepository(prefs, localDefaultsLoader: () async => null);
    final serverMock = _StubRemoteMcpBackend(
      tools: const [
        {
          'name': 'update_ticket',
          'description': 'Updates a ticket.',
          'inputSchema': {
            'type': 'object',
            'properties': {
              'key': {'type': 'string'},
            },
            'required': ['key'],
          },
        },
      ],
      callHandler: (name, args) async => 'Updated ${args['key']}',
    );
    final manager = RemoteMcpManager(
      settings: settings,
      createClient: ({required endpoint, required authHeaders}) =>
          RemoteMcpClient(
        endpoint: endpoint,
        authHeaders: authHeaders,
        client: serverMock.client,
      ),
    );
    addTearDown(manager.dispose);

    final saved = await manager.saveAndConnectServer(
      name: 'Issue Tracker',
      endpointUrl: 'https://tracker.example.com/mcp',
      authMode: RemoteMcpAuthMode.none,
    );
    final writeToolName = saved.runtimeToolNameFor('update_ticket');

    final storage = WebChatStorage.inMemory();
    final groupId = await storage.insertGroup(ChatGroup(title: 'MCP Confirm'));
    final turnRepo = ChatTurnRepository(storage);
    final stepRepo = ChatTurnStepRepository(storage);
    final eventRepo = ChatEventRepository(storage);

    final turn = ChatTurn(
      groupId: groupId,
      status: ChatTurnStatus.running,
      providerStyle: ChatTurnProviderStyle.openaiChatCompletions,
      userInput: '把 PROJ-99 关掉',
    );
    final turnId = await turnRepo.createTurn(turn);

    final handlers = manager.buildToolHandlers();
    final handlersByName = {for (final h in handlers) h.runtimeToolName: h};
    final executor = ToolExecutor(chatStorage: storage);
    final registry = buildDefaultToolRuntimeRegistry(
      toolExecutor: executor,
      remoteMcpHandlers: handlers,
    );
    final policy = ToolPolicyService(
      repository: settings,
      isDynamicToolAvailable: (name) async =>
          await handlersByName[name]?.isAvailable() ?? false,
    );

    var round = 0;
    final llm = FakeBaseLLM(
      modelName: 'remote-mcp-test-planner',
      onPlanTurnDecision: (call) async {
        if (round++ == 0) {
          return ModelTurnDecision(
            toolCalls: [
              ModelToolCall(
                providerCallId: 'call_write_1',
                toolName: writeToolName,
                sequence: 0,
                arguments: const {'key': 'PROJ-99'},
              ),
            ],
            assistantMessage: null,
            providerState: const {},
            isTerminal: false,
          );
        }
        return const ModelTurnDecision(
          toolCalls: [],
          assistantMessage: '服务已断开，未能执行更新。',
          providerState: {},
          isTerminal: true,
        );
      },
    );

    final harness = TurnHarness(
      plannerService: AgentPlannerService(
        llm: llm,
        toolPolicyService: policy,
        availableTools: registry.getDefinitionsForPlatform('android'),
      ),
      turnRepository: turnRepo,
      turnStepRepository: stepRepo,
      eventRepository: eventRepo,
      transcriptBuilderService:
          TranscriptBuilderService(eventRepository: eventRepo),
      turnVerifier: TurnVerifier(),
      toolCallService: ToolCallService(
        runtimeRegistry: registry,
        toolExecutor: executor,
        toolPolicyService: policy,
      ),
      chatStorage: storage,
    );

    final runManager = AgentRunManager();
    final run1 = runManager.start(
      groupId: groupId,
      execute: (activeRun) async {
        activeRun.bindTurn(turnId);
        await harness
            .runTurn(
              turn: turn.copyWith(id: turnId),
              config: ChatConfig(
                systemPrompt: '',
                run: activeRun,
                runtimeConfigOverride: const LLMConfig(
                  apiKey: 'k',
                  apiUrl: 'https://example.com/v1',
                  model: 'test-model',
                ),
              ),
            )
            .drain<void>();
        return AgentRunOutcome.suspended;
      },
    )!;
    expect(await run1.done, AgentRunOutcome.suspended);

    final suspended = await turnRepo.getTurn(turnId);
    expect(suspended?.status, ChatTurnStatus.awaitingToolConfirmation);
    expect(serverMock.calledTools, isEmpty);

    // Disconnect server before the user approves the stale confirmation.
    await manager.disconnectServer(saved.id);

    final pendingSteps = await stepRepo.listSteps(turnId);
    final pendingStep = pendingSteps.single;
    final run2 = runManager.resume(
      groupId: groupId,
      turnId: turnId,
      execute: (activeRun) async {
        await harness
            .resumeAfterConfirmation(
              turnId: turnId,
              invocation: ToolInvocation(
                toolName: writeToolName,
                arguments: const {'key': 'PROJ-99'},
                status: ToolInvocationStatus.awaitingConfirmation,
                summary: pendingStep.toolName,
                requiresConfirmation: true,
                providerCallId: pendingStep.providerCallId,
                stepId: pendingStep.id,
              ),
              config: ChatConfig(
                systemPrompt: '',
                run: activeRun,
                runtimeConfigOverride: const LLMConfig(
                  apiKey: 'k',
                  apiUrl: 'https://example.com/v1',
                  model: 'test-model',
                ),
              ),
            )
            .drain<void>();
        return AgentRunOutcome.completed;
      },
    )!;
    expect(await run2.done, AgentRunOutcome.completed);

    expect(serverMock.calledTools, isEmpty);
    final events = await eventRepo.listEventsByTurn(turnId);
    final toolErrorEvents =
        events.where((e) => e.eventType == ChatEventType.toolError).toList();
    expect(toolErrorEvents, hasLength(1));
    final decoded = ToolResult.fromJson(
      toolErrorEvents.single.payloadJson!,
    );
    expect(decoded.status, ToolExecutionStatus.failure);
    expect(decoded.errorMessage, 'tool_blocked');
  });

  test(
      'disabling an individual tool revokes old handlers and preserves toggle across refresh',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final settings =
        AppSettingsRepository(prefs, localDefaultsLoader: () async => null);
    final serverMock = _StubRemoteMcpBackend(
      tools: const [
        {
          'name': 'alpha',
          'inputSchema': {'type': 'object', 'properties': <String, Object?>{}},
          'annotations': {'readOnlyHint': true},
        },
        {
          'name': 'beta',
          'inputSchema': {'type': 'object', 'properties': <String, Object?>{}},
          'annotations': {'readOnlyHint': true},
        },
      ],
    );
    final manager = RemoteMcpManager(
      settings: settings,
      createClient: ({required endpoint, required authHeaders}) =>
          RemoteMcpClient(
        endpoint: endpoint,
        authHeaders: authHeaders,
        client: serverMock.client,
      ),
    );
    addTearDown(manager.dispose);

    final saved = await manager.saveAndConnectServer(
      name: 'Toolbox',
      endpointUrl: 'https://tools.example.com/mcp',
      authMode: RemoteMcpAuthMode.none,
    );
    final initialHandlers = manager.buildToolHandlers();
    expect(initialHandlers, hasLength(2));
    final alphaHandler =
        initialHandlers.firstWhere((h) => h.descriptor.name == 'alpha');
    final betaHandler =
        initialHandlers.firstWhere((h) => h.descriptor.name == 'beta');

    await manager.setToolEnabled(saved.id, 'beta', false);
    expect(await betaHandler.isAvailable(), isFalse);
    expect(await alphaHandler.isAvailable(), isTrue);
    expect(manager.buildToolHandlers(), hasLength(1));

    // Reconnecting refreshes tool list while keeping beta disabled.
    final refreshed = await manager.connectServer(saved.id);
    final beta =
        refreshed.discoveredTools.firstWhere((tool) => tool.name == 'beta');
    expect(beta.enabled, isFalse);
  });

  test(
      'refuses reusing stored secret when editing endpoint origin or auth mode and rejects CRLF secrets',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final settings =
        AppSettingsRepository(prefs, localDefaultsLoader: () async => null);
    final seenAuthHeaders = <Map<String, String>>[];
    final serverMock = _StubRemoteMcpBackend(
      tools: const [
        {
          'name': 'ping',
          'inputSchema': {'type': 'object', 'properties': <String, Object?>{}},
          'annotations': {'readOnlyHint': true},
        },
      ],
    );
    final manager = RemoteMcpManager(
      settings: settings,
      createClient: ({required endpoint, required authHeaders}) {
        seenAuthHeaders.add(Map<String, String>.from(authHeaders));
        return RemoteMcpClient(
          endpoint: endpoint,
          authHeaders: authHeaders,
          client: serverMock.client,
        );
      },
    );
    addTearDown(manager.dispose);

    final saved = await manager.saveAndConnectServer(
      name: 'Origin A',
      endpointUrl: 'https://a.example.com/mcp',
      authMode: RemoteMcpAuthMode.bearer,
      authSecret: 'origin-a-secret',
    );
    final oldToolName = saved.runtimeToolNameFor('ping');

    // Editing to a different origin with keepExistingSecret=true must fail
    // rather than forwarding origin A's token to origin B.
    await expectLater(
      manager.saveAndConnectServer(
        existingId: saved.id,
        name: 'Origin B',
        endpointUrl: 'https://b.example.com/mcp',
        authMode: RemoteMcpAuthMode.bearer,
        keepExistingSecret: true,
      ),
      throwsA(isA<RemoteMcpException>()
          .having((e) => e.code, 'code', 'mcp_missing_secret')),
    );
    expect(seenAuthHeaders, hasLength(1));

    // CRLF in secret is rejected before sending any HTTP request.
    await expectLater(
      manager.saveAndConnectServer(
        existingId: saved.id,
        name: 'Origin B',
        endpointUrl: 'https://b.example.com/mcp',
        authMode: RemoteMcpAuthMode.bearer,
        authSecret: 'bad\r\nX-Injected: 1',
      ),
      throwsA(isA<RemoteMcpException>()
          .having((e) => e.code, 'code', 'mcp_invalid_secret')),
    );
    expect(seenAuthHeaders, hasLength(1));

    // Supplying a fresh secret for origin B produces a new runtime tool name
    // so previously saved tool trust does not carry across origins.
    final updated = await manager.saveAndConnectServer(
      existingId: saved.id,
      name: 'Origin B',
      endpointUrl: 'https://b.example.com/mcp',
      authMode: RemoteMcpAuthMode.bearer,
      authSecret: 'origin-b-secret',
    );
    expect(updated.runtimeToolNameFor('ping'), isNot(equals(oldToolName)));
  });

  test(
      'supports queryParam auth end-to-end across save, refresh, and tool calls without leaking secret',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final settings =
        AppSettingsRepository(prefs, localDefaultsLoader: () async => null);
    final seenUris = <Uri>[];
    final seenHeaders = <Map<String, String>>[];
    final serverMock = _StubRemoteMcpBackend(
      tools: const [
        {
          'name': 'maps_text_search',
          'title': 'POI Search',
          'inputSchema': {
            'type': 'object',
            'properties': {
              'keywords': {'type': 'string'},
            },
            'required': ['keywords'],
          },
          'annotations': {'readOnlyHint': true},
        },
      ],
      callHandler: (name, args) async => 'Found POI for ${args['keywords']}',
      onRequest: (request) {
        seenUris.add(request.url);
        seenHeaders.add(Map<String, String>.from(request.headers));
      },
    );
    final manager = RemoteMcpManager(
      settings: settings,
      createClientWithAuth: ({
        required endpoint,
        required authHeaders,
        required authQueryParams,
      }) =>
          RemoteMcpClient(
        endpoint: endpoint,
        authHeaders: authHeaders,
        authQueryParams: authQueryParams,
        client: serverMock.client,
      ),
    );
    addTearDown(manager.dispose);

    // Rejects invalid query parameter name before making any request.
    await expectLater(
      manager.saveAndConnectServer(
        name: '高德地图 MCP',
        endpointUrl: 'https://mcp.amap.com/mcp',
        authMode: RemoteMcpAuthMode.queryParam,
        authQueryParamName: 'bad key!',
        authSecret: 'amap-test-key',
      ),
      throwsA(isA<RemoteMcpException>()
          .having((e) => e.code, 'code', 'mcp_invalid_query_param')),
    );
    expect(seenUris, isEmpty);

    // Rejects secret embedded directly in endpointUrl.
    await expectLater(
      manager.saveAndConnectServer(
        name: '高德地图 MCP',
        endpointUrl: 'https://mcp.amap.com/mcp?key=inline-secret',
        authMode: RemoteMcpAuthMode.queryParam,
        authQueryParamName: 'key',
        authSecret: 'amap-test-key',
      ),
      throwsA(isA<RemoteMcpException>()
          .having((e) => e.code, 'code', 'mcp_invalid_url')),
    );
    expect(seenUris, isEmpty);

    final saved = await manager.saveAndConnectServer(
      name: '高德地图 MCP',
      endpointUrl: 'https://mcp.amap.com/mcp',
      authMode: RemoteMcpAuthMode.queryParam,
      authQueryParamName: 'key',
      authSecret: 'amap-test-key',
    );
    expect(saved.isConnected, isTrue);
    expect(saved.authMode, RemoteMcpAuthMode.queryParam);
    expect(saved.authQueryParamName, 'key');
    expect(saved.endpointUrl, 'https://mcp.amap.com/mcp');
    expect(saved.originPreview, 'https://mcp.amap.com');
    expect(saved.authSummary, '查询参数 key（已安全隐藏）');
    expect(saved.toString(), isNot(contains('amap-test-key')));

    final additionalConfig = await settings.getAdditionalConfig();
    expect(jsonEncode(additionalConfig), isNot(contains('amap-test-key')));

    expect(seenUris, isNotEmpty);
    for (final uri in seenUris) {
      expect(uri.queryParameters['key'], 'amap-test-key');
    }
    for (final headers in seenHeaders) {
      expect(headers.keys.map((k) => k.toLowerCase()),
          isNot(contains('authorization')));
    }

    // Reconnecting preserves authQueryParamName and stored secret.
    seenUris.clear();
    final refreshed = await manager.connectServer(saved.id);
    expect(refreshed.authQueryParamName, 'key');
    expect(seenUris, isNotEmpty);
    expect(seenUris.first.queryParameters['key'], 'amap-test-key');

    // Tool call attaches queryParam credential per request.
    seenUris.clear();
    final outcome = await manager.callTool(
      serverId: refreshed.id,
      remoteToolName: 'maps_text_search',
      arguments: const {'keywords': '西湖'},
      expectedRevision: refreshed.connectionRevision!,
      expectedGeneration: manager.generationFor(refreshed.id),
    );
    expect(outcome.isError, isFalse);
    expect(outcome.content, 'Found POI for 西湖');
    expect(seenUris, isNotEmpty);
    expect(seenUris.first.queryParameters['key'], 'amap-test-key');
  });
}

class _StubRemoteMcpBackend {
  _StubRemoteMcpBackend({
    required this.tools,
    this.callHandler,
    this.onRequest,
  });

  final List<Map<String, Object?>> tools;
  final Future<String> Function(String name, Map<String, dynamic> args)?
      callHandler;
  final void Function(http.BaseRequest request)? onRequest;
  final calledTools = <String>[];

  late final http.Client client = MockClient.streaming((request, body) async {
    onRequest?.call(request);
    if (request.method == 'DELETE') {
      return http.StreamedResponse(const Stream.empty(), 204);
    }
    final payload =
        jsonDecode(await body.bytesToString()) as Map<String, dynamic>;
    final method = payload['method'] as String;
    if (method == 'notifications/initialized') {
      return http.StreamedResponse(const Stream.empty(), 202);
    }
    final id = payload['id'] as int;
    if (method == 'initialize') {
      return _json(
        {
          'jsonrpc': '2.0',
          'id': id,
          'result': {
            'protocolVersion': '2025-03-26',
            'capabilities': {'tools': <String, Object?>{}},
          },
        },
        headers: const {'mcp-session-id': 'stub-session'},
      );
    }
    if (method == 'tools/list') {
      return _json({
        'jsonrpc': '2.0',
        'id': id,
        'result': {'tools': tools},
      });
    }
    if (method == 'tools/call') {
      final params = Map<String, dynamic>.from(payload['params'] as Map);
      final name = params['name'] as String;
      final args = Map<String, dynamic>.from(
          params['arguments'] as Map? ?? const <String, dynamic>{});
      calledTools.add(name);
      final text =
          callHandler != null ? await callHandler!(name, args) : 'ok:$name';
      return _json({
        'jsonrpc': '2.0',
        'id': id,
        'result': {
          'content': [
            {'type': 'text', 'text': text},
          ],
        },
      });
    }
    return _json({'jsonrpc': '2.0', 'id': id, 'result': <String, Object?>{}});
  });

  http.StreamedResponse _json(
    Map<String, Object?> body, {
    Map<String, String> headers = const {},
  }) =>
      http.StreamedResponse(
        Stream.value(utf8.encode(jsonEncode(body))),
        200,
        headers: {'content-type': 'application/json', ...headers},
      );
}
