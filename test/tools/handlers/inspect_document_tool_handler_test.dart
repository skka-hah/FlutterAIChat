import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/attachments/chat_attachment_host_file_resolver.dart';
import 'package:ai_chat/services/attachments/image_payload_normalizer.dart';
import 'package:ai_chat/services/documents/document_inspection_result_formatter.dart';
import 'package:ai_chat/services/documents/pdf_document_host_bridge.dart';
import 'package:ai_chat/services/file_tools/file_tool_budget_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_discovery_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_host_adapters.dart';
import 'package:ai_chat/services/file_tools/file_tool_path_policy.dart';
import 'package:ai_chat/services/file_tools/file_tool_read_formatter.dart';
import 'package:ai_chat/services/file_tools/file_tool_root_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_session_guard.dart';
import 'package:ai_chat/services/prompt/prompt_locale.dart';
import 'package:ai_chat/services/tool_policy_service.dart';
import 'package:ai_chat/tools/adapters/tool_host_adapters.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/core/tool_runtime_registry.dart';
import 'package:ai_chat/tools/handlers/inspect_document_tool_handler.dart';
import 'package:ai_chat/tools/handlers/tool_search_tool_handler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

class _StubPdfBridge implements PdfDocumentHostBridge {
  @override
  Future<PdfDocumentInfo?> inspectPdf(String hostFilePath) async =>
      const PdfDocumentInfo(pageCount: 4, title: 'Q4 Deck');

  @override
  Future<String?> extractPdfPageText(
    String hostFilePath, {
    required int startPage,
    required int endPage,
    int maxChars = PdfDocumentHostBridge.defaultMaxExtractChars,
  }) async =>
      '[Page $startPage]\nQuarterly figures';

  @override
  Future<List<RenderedPdfPage>> renderPdfPages(
    String hostFilePath, {
    required List<int> pages,
    int maxDimension = PdfDocumentHostBridge.defaultMaxRenderDimension,
  }) async =>
      [
        for (final page in pages)
          RenderedPdfPage(
            pageNumber: page,
            bytes: _pngBytes(800, 600),
            mimeType: 'image/png',
            width: 800,
            height: 600,
          ),
      ];
}

Uint8List _pngBytes(int width, int height) {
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

void main() {
  late Directory tempDir;
  late FileToolRootService rootService;
  late FileToolHostAdapters fileTools;
  late InspectDocumentToolHandler handler;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('inspect_doc_tool_');
    rootService = FileToolRootService(
      rootDirectory: Directory(p.join(tempDir.path, 'agent')),
    );
    await rootService.ensureReady();
    await Directory(p.join(rootService.rootPath, 'workspaces', '.default'))
        .create(recursive: true);
    final pathPolicy = FileToolPathPolicy(rootService: rootService);
    fileTools = FileToolHostAdapters(
      rootService: rootService,
      pathPolicy: pathPolicy,
      sessionGuard: FileToolSessionGuard(),
      budgetService: const FileToolBudgetService(),
      readFormatter: const FileToolReadFormatter(),
      discoveryService: FileToolDiscoveryService(
        rootService: rootService,
        pathPolicy: pathPolicy,
      ),
    );
    handler = InspectDocumentToolHandler(
      pdfHostBridge: _StubPdfBridge(),
      imageNormalizer: ImagePayloadNormalizer(
        downscaleCallback: ({
          required bytes,
          required mimeType,
          required maxDimension,
          required maxBytes,
          dimensions,
        }) async =>
            null,
      ),
    );
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  ToolExecutionContext buildContext(
    Map<String, dynamic> arguments, {
    bool Function()? isCancellationRequested,
  }) {
    return ToolExecutionContext(
      groupId: 1,
      toolName: InspectDocumentToolHandler.toolName,
      arguments: arguments,
      history: const <ChatMessage>[],
      now: DateTime(2027, 1, 1),
      cwd: '/workspaces/.default',
      hostAdapters: ToolHostAdapters(fileTools: fileTools),
      isCancellationRequested: isCancellationRequested,
    );
  }

  group('InspectDocumentToolHandler definition and deferred discovery', () {
    test('exposes deferred metadata, bilingual descriptions, and discoverability',
        () async {
      final def = handler.definition;
      expect(def.name, 'inspect_document');
      expect(def.deferLoading, isTrue);
      expect(def.isDeferredTool, isTrue);
      expect(def.effectiveDeferredCategory, 'documents');
      expect(def.isConcurrencySafe, isTrue);
      expect(def.canReadAlongsideQuestion, isTrue);
      expect(
        def.supportedPlatforms,
        ['android', 'ios', 'macos', 'windows', 'linux'],
      );
      expect(
        def.resolveDescriptionForModel(PromptLocale.chinese),
        contains('query_table'),
      );

      SharedPreferences.setMockInitialValues({});
      final settings = AppSettingsRepository(
        await SharedPreferences.getInstance(),
        localDefaultsLoader: () async => null,
      );
      final policy = ToolPolicyService(repository: settings);
      late final ToolRuntimeRegistry registry;
      final searchHandler = ToolSearchToolHandler(
        registryProvider: () => registry,
        toolPolicyServiceProvider: () => policy,
        platformProvider: () => 'android',
      );
      registry = ToolRuntimeRegistry(handlers: [searchHandler, handler]);

      for (final query in const ['pdf render', 'spreadsheet', '幻灯片']) {
        final result = await searchHandler.execute(
          ToolExecutionContext(
            groupId: 1,
            toolName: ToolSearchToolHandler.toolName,
            arguments: {'query': query, 'limit': 5},
            history: const <ChatMessage>[],
            now: DateTime(2027, 1, 1),
          ),
        );
        expect(result.status, ToolExecutionStatus.success, reason: query);
        final tools = result.data['tools'] as List;
        expect(
          tools.any((t) => (t as Map)['name'] == 'inspect_document'),
          isTrue,
          reason: 'Expected inspect_document for query "$query"',
        );
      }
    });
  });

  group('InspectDocumentToolHandler argument normalization and execution', () {
    test('validates arguments and rejects invalid filter/range inputs', () async {
      final missingPath = await handler.normalizeArguments(
        rawArguments: {'action': 'outline'},
        userMessage: '',
        history: const [],
        now: DateTime(2027, 1, 1),
      );
      expect(missingPath.isValid, isFalse);

      final badRange = await handler.normalizeArguments(
        rawArguments: {
          'file_path': 'a.pdf',
          'action': 'read',
          'start': 5,
          'end': 2,
        },
        userMessage: '',
        history: const [],
        now: DateTime(2027, 1, 1),
      );
      expect(badRange.isValid, isFalse);

      final orphanFilter = await handler.normalizeArguments(
        rawArguments: {
          'file_path': 'a.csv',
          'action': 'query_table',
          'filter_equals': 'APAC',
        },
        userMessage: '',
        history: const [],
        now: DateTime(2027, 1, 1),
      );
      expect(orphanFilter.isValid, isFalse);
      expect(orphanFilter.errorCode, 'missing_filter_column');
    });

    test('executes query_table and projects bounded untrusted text without host paths',
        () async {
      await File(
        p.join(rootService.rootPath, 'workspaces', '.default', 'metrics.csv'),
      ).writeAsString('Team,Score\nAlpha,10\nBeta,20\nAlpha,30\n');

      final resolution = await handler.normalizeArguments(
        rawArguments: {
          'file_path': 'metrics.csv',
          'action': 'query_table',
          'filter_column': 'Team',
          'filter_equals': 'Alpha',
          'aggregate_column': 'Score',
        },
        userMessage: 'sum Alpha scores',
        history: const [],
        now: DateTime(2027, 1, 1),
      );
      expect(resolution.isValid, isTrue);

      final result = await handler.execute(
        buildContext(resolution.normalizedArguments),
      );
      expect(result.status, ToolExecutionStatus.success);
      expect(result.data['matchedRowCount'], 2);
      expect((result.data['aggregation'] as Map)['sum'], 40.0);

      final projected = DocumentInspectionResultFormatter.projectResult(
        ToolResult.fromJson(result.toJson()),
      );
      expect(projected, isNotNull);
      expect(projected!, contains('untrusted document data'));
      expect(projected, contains('/workspaces/.default/metrics.csv'));
      expect(projected, contains('sum: 40'));
      expect(projected, isNot(contains(tempDir.path)));
    });

    test('executes render_pages and emits multimodalAttachments ready for Wave 1 loop',
        () async {
      await File(
        p.join(rootService.rootPath, 'workspaces', '.default', 'deck.pdf'),
      ).writeAsBytes(utf8.encode('%PDF-1.4\n%test'));

      final resolution = await handler.normalizeArguments(
        rawArguments: {
          'file_path': '/workspaces/.default/deck.pdf',
          'action': 'render_pages',
          'pages': [1, 3],
        },
        userMessage: 'inspect charts on pages 1 and 3',
        history: const [],
        now: DateTime(2027, 1, 1),
      );
      expect(resolution.isValid, isTrue);

      final result = await handler.execute(
        buildContext(resolution.normalizedArguments),
      );
      expect(result.status, ToolExecutionStatus.success);
      final rawAttachments = result.data['multimodalAttachments'] as List;
      expect(rawAttachments, hasLength(2));

      final parsedAttachments = [
        for (final item in rawAttachments)
          ChatAttachment.fromJson(Map<String, dynamic>.from(item as Map)),
      ];
      expect(parsedAttachments[0].mimeType, 'image/png');
      expect(
        parsedAttachments[0].providerFileRefJson?['data_url'],
        startsWith('data:image/png;base64,'),
      );

      final projected = DocumentInspectionResultFormatter.projectResult(
        ToolResult.fromJson(result.toJson()),
      );
      expect(projected, isNotNull);
      expect(projected!, contains('page 1 (800x600)'));
      expect(projected, contains('page 3 (800x600)'));
      expect(projected, contains('attached for visual inspection'));
      expect(projected, isNot(contains('base64,')));
      expect(projected, isNot(contains(tempDir.path)));

      // Verify Wave 1's ChatAttachmentHostFileResolver accepts rendered images cleanly.
      final resolver = ChatAttachmentHostFileResolver(
        rootService: rootService,
        normalizer: ImagePayloadNormalizer(
          downscaleCallback: ({
            required bytes,
            required mimeType,
            required maxDimension,
            required maxBytes,
            dimensions,
          }) async =>
              null,
        ),
      );
      final resolvedCarriers = await resolver.forRequest([
        SyntheticCarrier.toolResult(
          toolCallId: 'call_doc_render',
          content: projected,
          attachments: parsedAttachments,
        ),
      ]);
      final carrier = resolvedCarriers.single as SyntheticCarrier;
      expect(carrier.attachments, hasLength(2));
      expect(
        carrier.attachments.first.providerFileRefJson?['data_url'],
        startsWith('data:image/png;base64,'),
      );
    });

    test('honors cancellation before execution', () async {
      final result = await handler.execute(
        buildContext(
          {'file_path': 'deck.pdf', 'action': 'outline'},
          isCancellationRequested: () => true,
        ),
      );
      expect(result.status, ToolExecutionStatus.failure);
      expect(result.errorMessage, 'cancelled');
    });
  });
}
