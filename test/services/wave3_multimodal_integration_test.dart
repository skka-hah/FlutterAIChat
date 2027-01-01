@Tags(['unit'])
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ai_chat/models/agent/planner_tool_option.dart';
import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/models/llm/adapters/gemini_generate_content_adapter.dart';
import 'package:ai_chat/models/tool/tool_access_snapshot.dart';
import 'package:ai_chat/models/tool/tool_invocation.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/attachments/chat_attachment_host_file_resolver.dart';
import 'package:ai_chat/services/attachments/image_payload_normalizer.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_budget_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_discovery_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_host_adapters.dart';
import 'package:ai_chat/services/file_tools/file_tool_path_policy.dart';
import 'package:ai_chat/services/file_tools/file_tool_read_formatter.dart';
import 'package:ai_chat/services/file_tools/file_tool_root_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_session_guard.dart';
import 'package:ai_chat/services/multimodal_context_governor.dart';
import 'package:ai_chat/services/planner_tool_exposure_service.dart';
import 'package:ai_chat/services/session_context_service.dart';
import 'package:ai_chat/services/tool_call_service.dart';
import 'package:ai_chat/services/tool_executor.dart';
import 'package:ai_chat/services/tool_orchestrator_service.dart';
import 'package:ai_chat/services/tool_policy_service.dart';
import 'package:ai_chat/services/tool_result_context_projector.dart';
import 'package:ai_chat/tools/adapters/tool_host_adapters.dart';
import 'package:ai_chat/tools/core/tool_display_names.dart';
import 'package:ai_chat/tools/default_tool_runtime_registry.dart';
import 'package:ai_chat/tools/handlers/call_tool_handler.dart';
import 'package:ai_chat/tools/handlers/export_document_tool_handler.dart';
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

ChatAttachment _imageAttachment(String id, String fileName, String b64, int w, int h, {String? agentPath}) =>
    ChatAttachment(
      localId: id,
      kind: ChatAttachmentKind.image,
      source: ChatAttachmentSource.providerFile,
      fileName: fileName,
      mimeType: 'image/png',
      status: ChatAttachmentStatus.ready,
      providerFileRefJson: {
        'data_url': 'data:image/png;base64,$b64',
        if (agentPath != null) 'agent_path': agentPath,
        'width': w,
        'height': h,
      },
    );

void main() {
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
    sandboxRoot = await Directory.systemTemp.createTemp('wave3_int_');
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

  group('Wave 3 multimodal integration', () {
    test('defers export_document, discovers via tool_search, exports multi-sheet xlsx via call_tool, projects result, and reads back exact aggregation via inspect_document', () async {
      final registry = buildDefaultToolRuntimeRegistry(
        toolExecutor: ToolExecutor(chatStorage: FakeChatStorage()),
        enableDeferredToolDiscovery: true,
        toolPolicyService: policy,
        runtimePlatformProvider: () => 'android',
      );
      final orchestrator = ToolOrchestratorService(
        runtimeRegistry: registry,
        toolPolicyService: policy,
        hostAdapters: ToolHostAdapters(fileTools: fileTools),
      );
      expect(resolveToolDisplayName('export_document'), '导出文档');

      final definitions = registry.getDefinitionsForPlatform('android');
      final snapshots = <ToolAccessSnapshot>[for (final def in definitions) await policy.resolveToolAccess(def)];
      final eagerNames = PlannerToolExposureService().selectEagerPlannerToolAccess(visibleTools: snapshots).map((s) => s.definition.name).toList();
      expect(eagerNames, containsAll([ToolSearchToolHandler.toolName, CallToolHandler.toolName]));
      expect(eagerNames, isNot(contains(ExportDocumentToolHandler.toolName)));

      Future<ToolPreparationResult> invoke(String name, Map<String, dynamic> args) => orchestrator.executeToolInvocation(
            groupId: 1,
            invocation: ToolInvocation(toolName: name, arguments: args, status: ToolInvocationStatus.running, summary: name, requiresConfirmation: false),
          );

      final searchPrep = await invoke(ToolSearchToolHandler.toolName, {'query': 'export xlsx spreadsheet'});
      expect(const ToolResultContextProjector().projectToContextText(searchPrep.toolResult!), contains('export_document'));

      final exportPrep = await invoke(CallToolHandler.toolName, {
        'name': 'export_document',
        'arguments': {
          'format': 'xlsx',
          'file_name': 'q3_finance',
          'sheets': [
            {
              'name': 'Revenue',
              'headers': ['Region', 'Amount'],
              'rows': [['APAC', 120.5], ['EMEA', 230.25], ['APAC', 49.5]],
            },
            {
              'name': 'Notes',
              'headers': ['Key', 'Detail'],
              'rows': [['Currency', 'USD']],
            },
          ],
        },
      });
      final exportResult = exportPrep.toolResult!;
      expect(exportResult.status, ToolExecutionStatus.success);
      expect(exportResult.toolName, 'export_document');
      final exportedPath = exportResult.data['filePath'] as String;
      expect(exportedPath, allOf(startsWith('/workspaces/.default/exports/'), endsWith('.xlsx')));
      expect(
        const ToolResultContextProjector().projectToContextText(exportResult),
        allOf(isNotNull, contains('Document exported successfully:'), contains(exportedPath), contains('format: xlsx'), contains('sheets: 2')),
      );

      final outlinePrep = await invoke(CallToolHandler.toolName, {
        'name': 'inspect_document',
        'arguments': {'file_path': exportedPath, 'action': 'outline'},
      });
      expect(const ToolResultContextProjector().projectToContextText(outlinePrep.toolResult!), allOf(contains('Revenue'), contains('Notes')));

      final queryPrep = await invoke(CallToolHandler.toolName, {
        'name': 'inspect_document',
        'arguments': {
          'file_path': exportedPath,
          'action': 'query_table',
          'sheet': 'Revenue',
          'filter_column': 'Region',
          'filter_equals': 'APAC',
          'aggregate_column': 'Amount',
        },
      });
      final queryResult = queryPrep.toolResult!;
      expect(queryResult.status, ToolExecutionStatus.success);
      final aggregate = queryResult.data['aggregation'] as Map<String, dynamic>;
      expect(aggregate['numericCount'], 2);
      expect(aggregate['sum'], closeTo(170.0, 1e-9));
      expect(aggregate['avg'], closeTo(85.0, 1e-9));
      expect(aggregate['min'], closeTo(49.5, 1e-9));
      expect(aggregate['max'], closeTo(120.5, 1e-9));
    });

    test('decays older visual turn into re-readable stub while preserving recent inline image and Gemini native multimodal functionResponse parts', () async {
      final oldB64 = base64Encode(_validPngBytes(800, 600, 1));
      final recentB64 = base64Encode(_validPngBytes(640, 480, 2));
      final toolB64 = base64Encode(_validPngBytes(512, 384, 3));

      final decayedSegments = const MultimodalContextGovernor().applyHistoryVisualDecay(
        [
          SessionContextTurnSegment(
            turnId: 1,
            messages: const <ChatMessage>[],
            carriers: [
              SyntheticCarrier.user('Check Q1 chart', attachments: [_imageAttachment('old', 'old_chart.png', oldB64, 800, 600, agentPath: '/workspaces/.default/old_chart.png')]),
              const RawAssistantCarrier(apiStyle: ChatTurnProviderStyle.geminiGenerateContent, rawJson: {'role': 'model', 'parts': [{'text': 'Q1 steady.'}]}),
            ],
            estimatedTokens: 300,
          ),
          SessionContextTurnSegment(
            turnId: 2,
            messages: const <ChatMessage>[],
            carriers: [
              SyntheticCarrier.user('Check Q2 slide', attachments: [_imageAttachment('recent', 'recent_slide.png', recentB64, 640, 480, agentPath: '/workspaces/.default/recent_slide.png')]),
              const RawAssistantCarrier(apiStyle: ChatTurnProviderStyle.geminiGenerateContent, rawJson: {'role': 'model', 'parts': [{'text': 'Q2 noted.'}]}),
            ],
            estimatedTokens: 300,
          ),
        ],
        keepRecentVisualTurns: 1,
      );

      final toolAttachment = _imageAttachment('tool_img', 'page_1.png', toolB64, 512, 384);
      final currentTurnEvents = [
        ChatEvent(turnId: 3, groupId: 1, sequence: 1, eventType: ChatEventType.userMessage, role: MessageRole.user, content: 'Render page 1'),
        ChatEvent(
          turnId: 3,
          groupId: 1,
          sequence: 2,
          eventType: ChatEventType.assistantTurnSnapshot,
          role: MessageRole.assistant,
          payloadJson: const {
            'apiStyle': 'geminiGenerateContent',
            'rawAssistantMessage': {
              'role': 'model',
              'parts': [{'functionCall': {'id': 'gemini_call_doc_1', 'name': 'inspect_document', 'args': {'file_path': '/workspaces/.default/deck.pdf', 'action': 'render_pages', 'pages': [1]}}}],
            },
          },
        ),
        ChatEvent(
          turnId: 3,
          groupId: 1,
          sequence: 3,
          eventType: ChatEventType.toolResult,
          role: MessageRole.system,
          content: 'Rendered page 1',
          payloadJson: {
            'toolName': 'inspect_document',
            'status': ToolExecutionStatus.success.name,
            'summary': 'Rendered page 1',
            'providerCallId': 'gemini_call_doc_1',
            'data': {
              'action': 'render_pages',
              'filePath': '/workspaces/.default/deck.pdf',
              'renderedPages': [{'page': 1, 'width': 512, 'height': 384}],
              'multimodalAttachments': [toolAttachment.toJson()],
            },
          },
        ),
      ];

      final resolver = ChatAttachmentHostFileResolver(rootService: rootService, normalizer: passThroughNormalizer);
      final allCarriers = await resolver.forRequest([
        for (final seg in decayedSegments) ...seg.carriers,
        ...SessionContextService.transcriptCarriers(currentTurnEvents),
      ]);

      final payload = const GeminiGenerateContentAdapter().buildPlannerPayloadFromCarriers(
        carriers: allCarriers,
        config: ChatConfig(systemPrompt: ''),
        modelName: 'gemini-2.5-pro',
        availableTools: const <PlannerToolOption>[],
        parallelToolCalls: true,
      );
      final contents = (payload['contents'] as List).cast<Map<String, dynamic>>();

      final oldParts = (contents[0]['parts'] as List).cast<Map<String, dynamic>>();
      expect(oldParts.where((part) => part.containsKey('inlineData')), isEmpty);
      expect(oldParts.first['text'], allOf(contains('old_chart.png (800x600)'), contains('/workspaces/.default/old_chart.png'), contains('Use Read if you need to re-inspect it visually.')));

      final recentParts = (contents[2]['parts'] as List).cast<Map<String, dynamic>>();
      expect(recentParts.where((part) => part.containsKey('inlineData')).single['inlineData'], {'mimeType': 'image/png', 'data': recentB64});

      final fnResponse = ((contents.last['parts'] as List).single as Map<String, dynamic>)['functionResponse'] as Map<String, dynamic>;
      expect(fnResponse['id'], 'gemini_call_doc_1');
      expect(fnResponse['name'], 'inspect_document');
      expect(((fnResponse['parts'] as List).single as Map<String, dynamic>)['inlineData'], {'mimeType': 'image/png', 'data': toolB64});
    });
  });
}
