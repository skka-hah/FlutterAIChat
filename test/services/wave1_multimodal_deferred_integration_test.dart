@Tags(['unit'])
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ai_chat/models/agent/planner_tool_option.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/models/llm/adapters/sdk_anthropic_messages_adapter.dart';
import 'package:ai_chat/models/llm/adapters/sdk_chat_completions_adapter.dart';
import 'package:ai_chat/models/llm/adapters/sdk_responses_adapter.dart';
import 'package:ai_chat/models/llm/llm_config.dart';
import 'package:ai_chat/models/llm/llm_request_options.dart';
import 'package:ai_chat/models/llm/runtime/protocol_request_spec.dart';
import 'package:ai_chat/models/mcp/remote_mcp_server.dart';
import 'package:ai_chat/models/tool/tool_access_snapshot.dart';
import 'package:ai_chat/models/tool/tool_invocation.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/attachments/chat_attachment_host_file_resolver.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_root_service.dart';
import 'package:ai_chat/services/mcp/remote_mcp_client.dart';
import 'package:ai_chat/services/mcp/remote_mcp_manager.dart';
import 'package:ai_chat/services/planner_tool_exposure_service.dart';
import 'package:ai_chat/services/session_context_service.dart';
import 'package:ai_chat/services/tool_executor.dart';
import 'package:ai_chat/services/tool_orchestrator_service.dart';
import 'package:ai_chat/services/tool_policy_service.dart';
import 'package:ai_chat/services/tool_result_context_projector.dart';
import 'package:ai_chat/tools/default_tool_runtime_registry.dart';
import 'package:ai_chat/tools/handlers/call_tool_handler.dart';
import 'package:ai_chat/tools/handlers/tool_search_tool_handler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../testing/testing.dart';

Uint8List _validPngBytes(int width, int height) {
  final out = BytesBuilder()
    ..add([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    ..add((ByteData(4)..setUint32(0, 13, Endian.big)).buffer.asUint8List())
    ..add(ascii.encode('IHDR'))
    ..add((ByteData(8)
          ..setUint32(0, width, Endian.big)
          ..setUint32(4, height, Endian.big))
        .buffer
        .asUint8List())
    ..add([8, 2, 0, 0, 0]);
  return out.toBytes();
}

http.StreamedResponse _json(Map<String, Object?> body, {Map<String, String> headers = const {}}) =>
    http.StreamedResponse(
      Stream.value(utf8.encode(jsonEncode(body))),
      200,
      headers: {'content-type': 'application/json', ...headers},
    );

http.Client _mockMcpClient({required String pngBase64, required List<Map<String, dynamic>> receivedArgs}) {
  return MockClient.streaming((request, body) async {
    final payload = jsonDecode(await body.bytesToString()) as Map<String, dynamic>;
    final method = payload['method'] as String;
    if (method == 'notifications/initialized') return http.StreamedResponse(const Stream.empty(), 202);
    final id = payload['id'] as int;
    return switch (method) {
      'initialize' => _json({
          'jsonrpc': '2.0',
          'id': id,
          'result': {'protocolVersion': '2025-03-26', 'capabilities': {'tools': <String, Object?>{}}},
        }, headers: const {'mcp-session-id': 'wave1-mcp-session'}),
      'tools/list' => _json({
          'jsonrpc': '2.0',
          'id': id,
          'result': {
            'tools': const [
              {
                'name': 'render_kpi_chart',
                'title': 'Render KPI Chart',
                'description': 'Renders a KPI chart snapshot as PNG.',
                'inputSchema': {
                  'type': 'object',
                  'properties': {'metric': {'type': 'string'}},
                  'required': ['metric'],
                },
                'annotations': {'readOnlyHint': true},
              },
            ],
          },
        }),
      'tools/call' => () {
          final params = Map<String, dynamic>.from(payload['params'] as Map);
          receivedArgs.add(Map<String, dynamic>.from(params['arguments'] as Map? ?? const {}));
          return _json({
            'jsonrpc': '2.0',
            'id': id,
            'result': {
              'content': [
                {'type': 'text', 'text': 'KPI chart rendered for Q1 revenue.'},
                {'type': 'image', 'mimeType': 'image/png', 'data': pngBase64},
              ],
            },
          });
        }(),
      _ => _json({'jsonrpc': '2.0', 'id': id, 'result': <String, Object?>{}}),
    };
  });
}

void main() {
  const runtimeConfig = LLMConfig(apiKey: 'test-key', apiUrl: 'https://api.example.com/v1', model: 'test-model');
  final emptyConfig = ChatConfig(systemPrompt: '');

  Future<AppSettingsRepository> createSettings() async {
    SharedPreferences.setMockInitialValues({});
    return AppSettingsRepository(await SharedPreferences.getInstance(), localDefaultsLoader: () async => null);
  }

  group('Wave 1 multimodal + deferred tool discovery integration', () {
    test('ToolResultContextProjector projects tool_search with names, categories, approval flags, and JSON inputSchema',
        () {
      const projector = ToolResultContextProjector();
      const result = ToolResult(
        toolName: ToolSearchToolHandler.toolName,
        status: ToolExecutionStatus.success,
        summary: 'Found 3 deferred tools',
        data: {
          'query': 'chart calendar',
          'totalMatched': 3,
          'tools': [
            {
              'name': 'mcp__viz__render_chart',
              'title': 'Viz MCP · Render Chart',
              'category': 'mcp',
              'description': 'Renders a KPI chart image from dataset ID.',
              'requiresConfirmation': false,
              'requiresExplicitApproval': false,
              'inputSchema': {'type': 'object', 'properties': {'datasetId': {'type': 'string'}}, 'required': ['datasetId']},
            },
            {
              'name': 'create_calendar_event',
              'title': 'Create Calendar Event',
              'category': 'calendar',
              'description': 'Schedules an event on the system calendar.',
              'requiresConfirmation': true,
              'requiresExplicitApproval': false,
              'inputSchema': {'type': 'object', 'properties': {'title': {'type': 'string'}, 'startAt': {'type': 'string'}}, 'required': ['title', 'startAt']},
            },
            {
              'name': 'mcp__viz__purge_charts',
              'title': 'Viz MCP · Purge Charts',
              'category': 'mcp',
              'description': 'Permanently deletes cached charts.',
              'requiresConfirmation': true,
              'requiresExplicitApproval': true,
              'inputSchema': {'type': 'object', 'properties': {'scope': {'type': 'string'}}, 'required': ['scope']},
            },
          ],
        },
      );

      final projected = projector.projectToContext(result);
      expect(projected, isNotNull);
      expect(projected!.attachments, isEmpty);
      expect(projector.projectToContextText(result), projected.text);
      expect(projected.text, isNot(contains('Result details unavailable.')));
      expect(projected.text, allOf([
        contains('mcp__viz__render_chart'),
        contains('category: mcp, auto_run'),
        contains('"datasetId"'),
        contains('create_calendar_event'),
        contains('category: calendar, confirmation_required'),
        contains('"startAt"'),
        contains('mcp__viz__purge_charts'),
        contains('category: mcp, explicit_approval_required'),
        contains('"scope"'),
      ]));
    });

    test('discovers deferred MCP tool via tool_search, invokes via call_tool with PNG image, and emits multimodal payloads across all 3 SDK adapters',
        () async {
      final settings = await createSettings();
      final pngBase64 = base64Encode(_validPngBytes(320, 180));
      final receivedRemoteArgs = <Map<String, dynamic>>[];

      final mcpManager = RemoteMcpManager(
        settings: settings,
        createClient: ({required endpoint, required authHeaders}) => RemoteMcpClient(
          endpoint: endpoint,
          authHeaders: authHeaders,
          client: _mockMcpClient(pngBase64: pngBase64, receivedArgs: receivedRemoteArgs),
        ),
      );
      addTearDown(mcpManager.dispose);

      final server = await mcpManager.saveAndConnectServer(
        name: 'Analytics MCP',
        endpointUrl: 'https://analytics.example.com/mcp',
        authMode: RemoteMcpAuthMode.none,
      );
      final mcpToolName = server.runtimeToolNameFor('render_kpi_chart');
      final mcpHandlers = mcpManager.buildToolHandlers();
      final mcpByName = {for (final h in mcpHandlers) h.runtimeToolName: h};

      final policy = ToolPolicyService(
        repository: settings,
        isDynamicToolAvailable: (name) async => await mcpByName[name]?.isAvailable() ?? false,
      );
      final registry = buildDefaultToolRuntimeRegistry(
        toolExecutor: ToolExecutor(chatStorage: FakeChatStorage()),
        remoteMcpHandlers: mcpHandlers,
        enableDeferredToolDiscovery: true,
        toolPolicyService: policy,
        runtimePlatformProvider: () => 'android',
      );

      // 1. Eager wire tools exclude mcp__* while retaining tool_search and call_tool.
      final visibleSnapshots = <ToolAccessSnapshot>[
        for (final def in registry.getDefinitionsForPlatform('android')) await policy.resolveToolAccess(def),
      ];
      final eagerNames = PlannerToolExposureService()
          .selectEagerPlannerToolAccess(visibleTools: visibleSnapshots)
          .map((s) => s.definition.name)
          .toList();
      expect(eagerNames, containsAll([ToolSearchToolHandler.toolName, CallToolHandler.toolName]));
      expect(eagerNames, isNot(contains(mcpToolName)));

      // 2. Discover MCP tool via tool_search and verify projected context text.
      final orchestrator = ToolOrchestratorService(runtimeRegistry: registry, toolPolicyService: policy);
      final searchPrep = await orchestrator.executeToolInvocation(
        groupId: 1,
        invocation: const ToolInvocation(
          toolName: ToolSearchToolHandler.toolName,
          arguments: {'query': 'kpi chart'},
          status: ToolInvocationStatus.running,
          summary: 'tool_search',
          requiresConfirmation: false,
          providerCallId: 'call_search_kpi',
        ),
      );
      final projectedSearch = const ToolResultContextProjector().projectToContext(searchPrep.toolResult!);
      expect(projectedSearch, isNotNull);
      expect(projectedSearch!.attachments, isEmpty);
      expect(projectedSearch.text, allOf(contains(mcpToolName), contains('category: mcp, auto_run'), contains('"metric"')));
      expect(projectedSearch.text, isNot(contains('Result details unavailable.')));

      // 3. Execute call_tool -> deferred MCP tool returning text + PNG image.
      const callId = 'call_mcp_chart_1';
      final callPrep = await orchestrator.executeToolInvocation(
        groupId: 1,
        invocation: ToolInvocation(
          toolName: CallToolHandler.toolName,
          arguments: {'name': mcpToolName, 'arguments': const {'metric': 'q1_revenue'}},
          status: ToolInvocationStatus.running,
          summary: 'call_tool',
          requiresConfirmation: false,
          providerCallId: callId,
        ),
      );
      expect(receivedRemoteArgs, [const {'metric': 'q1_revenue'}]);
      final mcpResult = callPrep.toolResult!;
      expect(mcpResult.status, ToolExecutionStatus.success);
      expect(mcpResult.toolName, mcpToolName);

      // 4. Project ChatEvent.toolResult -> transcriptCarriers -> host file resolver.
      final tempDir = await Directory.systemTemp.createTemp('wave1_int_');
      addTearDown(() async {
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });
      final resolver = ChatAttachmentHostFileResolver(rootService: FileToolRootService(rootDirectory: tempDir));

      Future<List<PlannerContextCarrier>> resolveFor(ChatTurnProviderStyle style, Map<String, dynamic> rawAssistant) async {
        final events = [
          ChatEvent(turnId: 1, groupId: 1, sequence: 1, eventType: ChatEventType.userMessage, role: MessageRole.user, content: 'Show Q1 revenue chart'),
          ChatEvent(turnId: 1, groupId: 1, sequence: 2, eventType: ChatEventType.assistantTurnSnapshot, role: MessageRole.assistant, payloadJson: {'apiStyle': style.name, 'rawAssistantMessage': rawAssistant}),
          ChatEvent(turnId: 1, groupId: 1, sequence: 3, eventType: ChatEventType.toolResult, role: MessageRole.system, content: mcpResult.summary, payloadJson: {...mcpResult.toJson(), 'providerCallId': callId}),
        ];
        return resolver.forRequest(SessionContextService.transcriptCarriers(events));
      }

      // 5a. Anthropic Messages adapter.
      final anthropicCarriers = await resolveFor(ChatTurnProviderStyle.anthropicMessages, {
        'role': 'assistant',
        'content': [
          {'type': 'tool_use', 'id': callId, 'name': CallToolHandler.toolName, 'input': {'name': mcpToolName, 'arguments': {'metric': 'q1_revenue'}}},
        ],
      });
      const anthropicAdapter = SdkAnthropicMessagesAdapter();
      final anthropicMsgs = (anthropicAdapter.buildPlannerPayloadFromCarriers(
        carriers: anthropicCarriers, config: emptyConfig, modelName: 'claude-3-7-sonnet', availableTools: const <PlannerToolOption>[], parallelToolCalls: true,
      )['messages'] as List).cast<Map<String, dynamic>>();
      expect(anthropicMsgs.map((m) => m['role']).toList(), ['user', 'assistant', 'user']);
      final anthropicBlock = (anthropicMsgs.last['content'] as List).single as Map;
      expect(anthropicBlock['type'], 'tool_result');
      expect(anthropicBlock['tool_use_id'], callId);
      final anthropicParts = (anthropicBlock['content'] as List).cast<Map<String, dynamic>>();
      expect(anthropicParts[0]['text'], contains('KPI chart rendered for Q1 revenue.'));
      expect(anthropicParts[1], {'type': 'image', 'source': {'type': 'base64', 'media_type': 'image/png', 'data': pngBase64}});
      expect(
        anthropicAdapter.buildPlannerRequestSpecFromCarriers(
          carriers: anthropicCarriers, config: emptyConfig, modelName: 'claude-3-7-sonnet', availableTools: const <PlannerToolOption>[], parallelToolCalls: true, runtimeConfig: runtimeConfig, requestOptions: const LlmRequestOptions(maxOutputTokens: 1024),
        ),
        isA<AnthropicMessagesRequestSpec>(),
      );

      // 5b. OpenAI Responses adapter.
      final callArgsJson = jsonEncode({'name': mcpToolName, 'arguments': {'metric': 'q1_revenue'}});
      final responsesCarriers = await resolveFor(ChatTurnProviderStyle.openaiResponses, {
        'output': [
          {'type': 'function_call', 'call_id': callId, 'name': CallToolHandler.toolName, 'arguments': callArgsJson},
        ],
      });
      const responsesAdapter = SdkResponsesAdapter();
      final responsesOutputItem = (responsesAdapter.buildPlannerPayloadFromCarriers(
        carriers: responsesCarriers, config: emptyConfig, modelName: 'gpt-5', availableTools: const <PlannerToolOption>[], parallelToolCalls: true,
      )['input'] as List).cast<Map<String, dynamic>>().singleWhere((i) => i['type'] == 'function_call_output' && i['call_id'] == callId);
      final responsesOutput = (responsesOutputItem['output'] as List).cast<Map<String, dynamic>>();
      expect(responsesOutput[0]['type'], 'input_text');
      expect(responsesOutput[0]['text'], contains('KPI chart rendered for Q1 revenue.'));
      expect(responsesOutput[1], {'type': 'input_image', 'image_url': 'data:image/png;base64,$pngBase64'});
      expect(
        responsesAdapter.buildPlannerRequestSpecFromCarriers(
          carriers: responsesCarriers, config: emptyConfig, modelName: 'gpt-5', availableTools: const <PlannerToolOption>[], parallelToolCalls: true, runtimeConfig: runtimeConfig,
        ),
        isA<ResponsesRequestSpec>(),
      );

      // 5c. OpenAI Chat Completions adapter (strict tool sequencing + flushed user image).
      final chatCarriers = await resolveFor(ChatTurnProviderStyle.openaiChatCompletions, {
        'role': 'assistant',
        'content': '',
        'tool_calls': [
          {'id': callId, 'type': 'function', 'function': {'name': CallToolHandler.toolName, 'arguments': callArgsJson}},
        ],
      });
      const chatAdapter = SdkChatCompletionsAdapter();
      final chatMsgs = (chatAdapter.buildPlannerPayloadFromCarriers(
        carriers: chatCarriers, config: emptyConfig, modelName: 'gpt-4o', availableTools: const <PlannerToolOption>[], parallelToolCalls: true,
      )['messages'] as List).cast<Map<String, dynamic>>();
      expect(chatMsgs.map((m) => m['role']).toList(), ['user', 'assistant', 'tool', 'user']);
      expect(chatMsgs[2]['tool_call_id'], callId);
      expect(chatMsgs[2]['content'], contains('KPI chart rendered for Q1 revenue.'));
      final flushed = (chatMsgs[3]['content'] as List).cast<Map<String, dynamic>>();
      expect(flushed[0]['text'], contains(callId));
      expect(flushed[1], {'type': 'image_url', 'image_url': {'url': 'data:image/png;base64,$pngBase64'}});
      expect(
        chatAdapter.buildPlannerRequestSpecFromCarriers(
          carriers: chatCarriers, config: emptyConfig, modelName: 'gpt-4o', availableTools: const <PlannerToolOption>[], parallelToolCalls: true, runtimeConfig: runtimeConfig,
        ),
        isA<ChatCompletionsRequestSpec>(),
      );
    });
  });
}
