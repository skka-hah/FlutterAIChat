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
import 'package:ai_chat/models/tool/tool_access_snapshot.dart';
import 'package:ai_chat/models/tool/tool_invocation.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/attachments/chat_attachment_host_file_resolver.dart';
import 'package:ai_chat/services/attachments/image_payload_normalizer.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/documents/pdf_document_host_bridge.dart';
import 'package:ai_chat/services/file_tools/file_tool_budget_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_discovery_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_host_adapters.dart';
import 'package:ai_chat/services/file_tools/file_tool_path_policy.dart';
import 'package:ai_chat/services/file_tools/file_tool_read_formatter.dart';
import 'package:ai_chat/services/file_tools/file_tool_root_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_session_guard.dart';
import 'package:ai_chat/services/media/video_media_host_bridge.dart';
import 'package:ai_chat/services/planner_tool_exposure_service.dart';
import 'package:ai_chat/services/prompt/deferred_tool_summary_builder.dart';
import 'package:ai_chat/services/session_context_service.dart';
import 'package:ai_chat/services/tool_executor.dart';
import 'package:ai_chat/services/tool_orchestrator_service.dart';
import 'package:ai_chat/services/tool_policy_service.dart';
import 'package:ai_chat/services/tool_result_context_projector.dart';
import 'package:ai_chat/tools/adapters/tool_host_adapters.dart';
import 'package:ai_chat/tools/core/tool_display_names.dart';
import 'package:ai_chat/tools/core/tool_runtime_registry.dart';
import 'package:ai_chat/tools/default_tool_runtime_registry.dart';
import 'package:ai_chat/tools/handlers/call_tool_handler.dart';
import 'package:ai_chat/tools/handlers/inspect_document_tool_handler.dart';
import 'package:ai_chat/tools/handlers/inspect_video_tool_handler.dart';
import 'package:ai_chat/tools/handlers/tool_search_tool_handler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import '../testing/testing.dart';

Uint8List _validPngBytes(int width, int height, [int marker = 0]) {
  final out = BytesBuilder()
    ..add([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    ..add((ByteData(4)..setUint32(0, 13, Endian.big)).buffer.asUint8List())
    ..add(ascii.encode('IHDR'))
    ..add((ByteData(8)
          ..setUint32(0, width, Endian.big)
          ..setUint32(4, height, Endian.big))
        .buffer
        .asUint8List())
    ..add([8, 2, 0, 0, marker & 0xFF]);
  return out.toBytes();
}

class _FakePdfBridge implements PdfDocumentHostBridge {
  @override
  Future<PdfDocumentInfo?> inspectPdf(String hostFilePath) async =>
      const PdfDocumentInfo(pageCount: 4, title: 'Q2 Board Deck');

  @override
  Future<String?> extractPdfPageText(String hostFilePath, {required int startPage, required int endPage, int maxChars = PdfDocumentHostBridge.defaultMaxExtractChars}) async =>
      'Page $startPage-$endPage summary';

  @override
  Future<List<RenderedPdfPage>> renderPdfPages(String hostFilePath, {required List<int> pages, int maxDimension = PdfDocumentHostBridge.defaultMaxRenderDimension}) async =>
      [for (final page in pages) RenderedPdfPage(pageNumber: page, bytes: _validPngBytes(640, 480, page), mimeType: 'image/png', width: 640, height: 480)];
}

class _FakeVideoBridge implements VideoMediaHostBridge {
  @override
  Future<bool> isAvailable() async => true;

  @override
  Future<VideoProbeInfo> probeVideo(String hostFilePath) async =>
      const VideoProbeInfo(durationMs: 60000, width: 1280, height: 720, hasAudio: true, mimeType: 'video/mp4', byteSize: 4096);

  @override
  Future<List<ExtractedVideoFrame>> extractFrames(String hostFilePath, {required List<int> timestampsMs, required int maxDimension}) async => [
        for (var i = 0; i < timestampsMs.length; i++)
          ExtractedVideoFrame(timestampMs: timestampsMs[i], bytes: _validPngBytes(640, 360, i + 1), mimeType: 'image/png', width: 640, height: 360),
      ];

  @override
  Future<Uint8List?> extractAudioPcm16k(String hostFilePath, {required int maxDurationMs}) async =>
      Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8]);
}

void main() {
  const runtimeConfig = LLMConfig(apiKey: 'test-key', apiUrl: 'https://api.example.com/v1', model: 'test-model');
  final emptyConfig = ChatConfig(systemPrompt: '');
  final passThroughNormalizer = ImagePayloadNormalizer(
    downscaleCallback: ({required bytes, required mimeType, required maxDimension, required maxBytes, dimensions}) async => null,
  );

  late Directory sandboxRoot;
  late FileToolRootService rootService;
  late FileToolHostAdapters fileTools;
  late ToolPolicyService policy;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final settings = AppSettingsRepository(await SharedPreferences.getInstance(), localDefaultsLoader: () async => null);
    policy = ToolPolicyService(repository: settings);
    sandboxRoot = await Directory.systemTemp.createTemp('wave2_int_');
    rootService = FileToolRootService(rootDirectory: sandboxRoot);
    await Directory(p.join(rootService.rootPath, 'workspaces', '.default')).create(recursive: true);
    final pathPolicy = FileToolPathPolicy(rootService: rootService);
    fileTools = FileToolHostAdapters(
      rootService: rootService,
      pathPolicy: pathPolicy,
      budgetService: const FileToolBudgetService(),
      discoveryService: FileToolDiscoveryService(rootService: rootService, pathPolicy: pathPolicy),
      readFormatter: const FileToolReadFormatter(),
      sessionGuard: FileToolSessionGuard(),
    );
  });

  tearDown(() async {
    if (await sandboxRoot.exists()) await sandboxRoot.delete(recursive: true);
  });

  ({ToolRuntimeRegistry registry, ToolOrchestratorService orchestrator}) buildStack() {
    final registry = buildDefaultToolRuntimeRegistry(
      toolExecutor: ToolExecutor(chatStorage: FakeChatStorage()),
      inspectDocumentHandler: InspectDocumentToolHandler(pdfHostBridge: _FakePdfBridge(), imageNormalizer: passThroughNormalizer),
      inspectVideoHandler: InspectVideoToolHandler(
        bridge: _FakeVideoBridge(),
        audioTranscriber: (pcm, {required durationMs}) async => 'Quarterly demo walkthrough highlighting checkout latency.',
        overviewNormalizer: passThroughNormalizer,
        segmentNormalizer: passThroughNormalizer,
      ),
      enableDeferredToolDiscovery: true,
      toolPolicyService: policy,
      runtimePlatformProvider: () => 'android',
    );
    return (
      registry: registry,
      orchestrator: ToolOrchestratorService(runtimeRegistry: registry, toolPolicyService: policy, hostAdapters: ToolHostAdapters(fileTools: fileTools)),
    );
  }

  Future<void> verifyAllThreeAdapters({
    required ToolResult toolResult,
    required String callId,
    required Map<String, dynamic> callToolArgs,
    required String userPrompt,
    required String expectedTextFragment,
    required List<String> expectedBase64List,
  }) async {
    final resolver = ChatAttachmentHostFileResolver(rootService: rootService, normalizer: passThroughNormalizer);
    Future<List<PlannerContextCarrier>> resolveFor(ChatTurnProviderStyle style, Map<String, dynamic> rawAssistant) async {
      final events = [
        ChatEvent(turnId: 1, groupId: 1, sequence: 1, eventType: ChatEventType.userMessage, role: MessageRole.user, content: userPrompt),
        ChatEvent(turnId: 1, groupId: 1, sequence: 2, eventType: ChatEventType.assistantTurnSnapshot, role: MessageRole.assistant, payloadJson: {'apiStyle': style.name, 'rawAssistantMessage': rawAssistant}),
        ChatEvent(turnId: 1, groupId: 1, sequence: 3, eventType: ChatEventType.toolResult, role: MessageRole.system, content: toolResult.summary, payloadJson: {...toolResult.toJson(), 'providerCallId': callId}),
      ];
      return resolver.forRequest(SessionContextService.transcriptCarriers(events));
    }

    // 1. Anthropic Messages adapter.
    final anthropicCarriers = await resolveFor(ChatTurnProviderStyle.anthropicMessages, {
      'role': 'assistant',
      'content': [{'type': 'tool_use', 'id': callId, 'name': CallToolHandler.toolName, 'input': callToolArgs}],
    });
    const anthropicAdapter = SdkAnthropicMessagesAdapter();
    final anthropicMsgs = (anthropicAdapter.buildPlannerPayloadFromCarriers(
      carriers: anthropicCarriers, config: emptyConfig, modelName: 'claude-3-7-sonnet', availableTools: const <PlannerToolOption>[], parallelToolCalls: true,
    )['messages'] as List).cast<Map<String, dynamic>>();
    final anthropicBlock = (anthropicMsgs.last['content'] as List).single as Map;
    expect(anthropicBlock['tool_use_id'], callId);
    final anthropicParts = (anthropicBlock['content'] as List).cast<Map<String, dynamic>>();
    expect(anthropicParts.first['text'], contains(expectedTextFragment));
    final anthropicImages = anthropicParts.where((part) => part['type'] == 'image').toList();
    expect(anthropicImages, hasLength(expectedBase64List.length));
    for (var i = 0; i < expectedBase64List.length; i++) {
      expect(anthropicImages[i]['source'], {'type': 'base64', 'media_type': 'image/png', 'data': expectedBase64List[i]});
    }
    expect(
      anthropicAdapter.buildPlannerRequestSpecFromCarriers(
        carriers: anthropicCarriers, config: emptyConfig, modelName: 'claude-3-7-sonnet', availableTools: const <PlannerToolOption>[], parallelToolCalls: true, runtimeConfig: runtimeConfig, requestOptions: const LlmRequestOptions(maxOutputTokens: 1024),
      ),
      isA<AnthropicMessagesRequestSpec>(),
    );

    // 2. OpenAI Responses adapter.
    final callArgsJson = jsonEncode(callToolArgs);
    final responsesCarriers = await resolveFor(ChatTurnProviderStyle.openaiResponses, {
      'output': [{'type': 'function_call', 'call_id': callId, 'name': CallToolHandler.toolName, 'arguments': callArgsJson}],
    });
    const responsesAdapter = SdkResponsesAdapter();
    final responsesOutputItem = (responsesAdapter.buildPlannerPayloadFromCarriers(
      carriers: responsesCarriers, config: emptyConfig, modelName: 'gpt-5', availableTools: const <PlannerToolOption>[], parallelToolCalls: true,
    )['input'] as List).cast<Map<String, dynamic>>().singleWhere((i) => i['type'] == 'function_call_output' && i['call_id'] == callId);
    final responsesOutput = (responsesOutputItem['output'] as List).cast<Map<String, dynamic>>();
    expect(responsesOutput.first['text'], contains(expectedTextFragment));
    final responsesImages = responsesOutput.where((part) => part['type'] == 'input_image').toList();
    expect(responsesImages, hasLength(expectedBase64List.length));
    for (var i = 0; i < expectedBase64List.length; i++) {
      expect(responsesImages[i]['image_url'], 'data:image/png;base64,${expectedBase64List[i]}');
    }
    expect(
      responsesAdapter.buildPlannerRequestSpecFromCarriers(
        carriers: responsesCarriers, config: emptyConfig, modelName: 'gpt-5', availableTools: const <PlannerToolOption>[], parallelToolCalls: true, runtimeConfig: runtimeConfig,
      ),
      isA<ResponsesRequestSpec>(),
    );

    // 3. OpenAI Chat Completions adapter.
    final chatCarriers = await resolveFor(ChatTurnProviderStyle.openaiChatCompletions, {
      'role': 'assistant',
      'content': '',
      'tool_calls': [{'id': callId, 'type': 'function', 'function': {'name': CallToolHandler.toolName, 'arguments': callArgsJson}}],
    });
    const chatAdapter = SdkChatCompletionsAdapter();
    final chatMsgs = (chatAdapter.buildPlannerPayloadFromCarriers(
      carriers: chatCarriers, config: emptyConfig, modelName: 'gpt-4o', availableTools: const <PlannerToolOption>[], parallelToolCalls: true,
    )['messages'] as List).cast<Map<String, dynamic>>();
    expect(chatMsgs.map((m) => m['role']).toList(), ['user', 'assistant', 'tool', 'user']);
    expect(chatMsgs[2]['tool_call_id'], callId);
    expect(chatMsgs[2]['content'], contains(expectedTextFragment));
    final flushed = (chatMsgs[3]['content'] as List).cast<Map<String, dynamic>>();
    final chatImages = flushed.where((part) => part['type'] == 'image_url').toList();
    expect(chatImages, hasLength(expectedBase64List.length));
    for (var i = 0; i < expectedBase64List.length; i++) {
      expect(chatImages[i]['image_url'], {'url': 'data:image/png;base64,${expectedBase64List[i]}'});
    }
    expect(
      chatAdapter.buildPlannerRequestSpecFromCarriers(
        carriers: chatCarriers, config: emptyConfig, modelName: 'gpt-4o', availableTools: const <PlannerToolOption>[], parallelToolCalls: true, runtimeConfig: runtimeConfig,
      ),
      isA<ChatCompletionsRequestSpec>(),
    );
  }

  group('Wave 2 multimodal extensions integration', () {
    test('defers inspect_document and inspect_video from eager tools, exposes them via summary and tool_search, and executes via call_tool', () async {
      final stack = buildStack();
      final definitions = stack.registry.getDefinitionsForPlatform('android');
      expect(resolveToolDisplayName('inspect_document'), '深度查阅文档');
      expect(resolveToolDisplayName('inspect_video'), '查看视频');

      final snapshots = <ToolAccessSnapshot>[
        for (final def in definitions) await policy.resolveToolAccess(def),
      ];
      final eagerNames = PlannerToolExposureService()
          .selectEagerPlannerToolAccess(visibleTools: snapshots)
          .map((s) => s.definition.name)
          .toList();
      expect(eagerNames, containsAll([ToolSearchToolHandler.toolName, CallToolHandler.toolName]));
      expect(eagerNames, isNot(contains(InspectDocumentToolHandler.toolName)));
      expect(eagerNames, isNot(contains(InspectVideoToolHandler.toolName)));

      final summary = await const DeferredToolSummaryBuilder().buildSummary(definitions: definitions, toolPolicyService: policy);
      expect(summary, allOf(isNotNull, contains('documents: 2 tools (Inspect Document, Export Document)'), contains('media: 1 tool (Inspect Video)')));

      final docSearch = await stack.orchestrator.executeToolInvocation(
        groupId: 1,
        invocation: const ToolInvocation(toolName: ToolSearchToolHandler.toolName, arguments: {'query': 'pdf pptx spreadsheet'}, status: ToolInvocationStatus.running, summary: 'tool_search', requiresConfirmation: false),
      );
      expect(const ToolResultContextProjector().projectToContextText(docSearch.toolResult!), contains('inspect_document'));

      final videoSearch = await stack.orchestrator.executeToolInvocation(
        groupId: 1,
        invocation: const ToolInvocation(toolName: ToolSearchToolHandler.toolName, arguments: {'query': 'video mp4 keyframes'}, status: ToolInvocationStatus.running, summary: 'tool_search', requiresConfirmation: false),
      );
      expect(const ToolResultContextProjector().projectToContextText(videoSearch.toolResult!), contains('inspect_video'));

      await File(p.join(rootService.rootPath, 'workspaces', '.default', 'notes.txt')).writeAsString('Hello Wave 2\nSecond line');
      final callRes = await stack.orchestrator.executeToolInvocation(
        groupId: 1,
        invocation: const ToolInvocation(
          toolName: CallToolHandler.toolName,
          arguments: {'name': 'inspect_document', 'arguments': {'file_path': '/workspaces/.default/notes.txt', 'action': 'outline'}},
          status: ToolInvocationStatus.running,
          summary: 'call_tool',
          requiresConfirmation: false,
        ),
      );
      expect(callRes.toolResult?.status, ToolExecutionStatus.success);
      expect(callRes.toolResult?.toolName, 'inspect_document');
    });

    test('call_tool(inspect_document render_pages) flows rendered PNG pages through projector, transcriptCarriers, and all 3 SDK adapters', () async {
      await File(p.join(rootService.rootPath, 'workspaces', '.default', 'deck.pdf')).writeAsBytes(utf8.encode('%PDF-1.4\n%wave2'));
      final stack = buildStack();
      const callToolArgs = {
        'name': 'inspect_document',
        'arguments': {'file_path': '/workspaces/.default/deck.pdf', 'action': 'render_pages', 'pages': [1, 2]},
      };
      final prep = await stack.orchestrator.executeToolInvocation(
        groupId: 1,
        invocation: const ToolInvocation(toolName: CallToolHandler.toolName, arguments: callToolArgs, status: ToolInvocationStatus.running, summary: 'call_tool', requiresConfirmation: false, providerCallId: 'call_doc_pages_1'),
      );
      final result = prep.toolResult!;
      expect(result.status, ToolExecutionStatus.success);
      expect(result.toolName, 'inspect_document');

      final projected = const ToolResultContextProjector().projectToContext(result);
      expect(projected, isNotNull);
      expect(projected!.text, allOf(contains('page 1 (640x480)'), contains('page 2 (640x480)'), isNot(contains('Result details unavailable.'))));
      expect(projected.attachments, hasLength(2));

      await verifyAllThreeAdapters(
        toolResult: result,
        callId: 'call_doc_pages_1',
        callToolArgs: callToolArgs,
        userPrompt: 'Inspect charts on pages 1 and 2 of deck.pdf',
        expectedTextFragment: 'page 1 (640x480), page 2 (640x480)',
        expectedBase64List: [base64Encode(_validPngBytes(640, 480, 1)), base64Encode(_validPngBytes(640, 480, 2))],
      );
    });

    test('call_tool(inspect_video overview max_frames:4) preserves all 4 keyframes and transcript through projector, transcriptCarriers, and all 3 SDK adapters', () async {
      await File(p.join(rootService.rootPath, 'workspaces', '.default', 'demo.mp4')).writeAsBytes(Uint8List.fromList(List<int>.filled(1024, 7)));
      final stack = buildStack();
      const callToolArgs = {
        'name': 'inspect_video',
        'arguments': {'file_path': '/workspaces/.default/demo.mp4', 'action': 'overview', 'max_frames': 4},
      };
      final prep = await stack.orchestrator.executeToolInvocation(
        groupId: 1,
        invocation: const ToolInvocation(toolName: CallToolHandler.toolName, arguments: callToolArgs, status: ToolInvocationStatus.running, summary: 'call_tool', requiresConfirmation: false, providerCallId: 'call_video_overview_1'),
      );
      final result = prep.toolResult!;
      expect(result.status, ToolExecutionStatus.success);
      expect(result.toolName, 'inspect_video');

      final projected = const ToolResultContextProjector().projectToContext(result);
      expect(projected, isNotNull);
      expect(projected!.text, allOf(contains('Video overview inspection: /workspaces/.default/demo.mp4'), contains('Extracted keyframes (4'), contains('Quarterly demo walkthrough highlighting checkout latency.')));
      expect(projected.attachments, hasLength(4));

      await verifyAllThreeAdapters(
        toolResult: result,
        callId: 'call_video_overview_1',
        callToolArgs: callToolArgs,
        userPrompt: 'Summarize demo.mp4 keyframes and narration',
        expectedTextFragment: 'Quarterly demo walkthrough highlighting checkout latency.',
        expectedBase64List: [for (var i = 1; i <= 4; i++) base64Encode(_validPngBytes(640, 360, i))],
      );
    });
  });
}
