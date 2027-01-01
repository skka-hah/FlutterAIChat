import '../../models/chat_message.dart';
import '../../models/tool/localized_tool_text.dart';
import '../../models/tool/tool_argument_property.dart';
import '../../models/tool/tool_argument_schema.dart';
import '../../models/tool/tool_definition.dart';
import '../../models/tool/tool_result.dart';
import '../../services/attachments/image_payload_normalizer.dart';
import '../../services/documents/document_inspection_result_formatter.dart';
import '../../services/documents/document_inspection_service.dart';
import '../../services/documents/pdf_document_host_bridge.dart';
import '../core/tool_argument_resolution.dart';
import '../core/tool_execution_context.dart';
import '../core/tool_handler.dart';

/// Deferred read-only tool for structured inspection of workspace Office,
/// spreadsheet, presentation, PDF, and text documents, including deterministic
/// table queries and visual PDF page rendering.
class InspectDocumentToolHandler extends ToolHandler {
  static const String toolName = 'inspect_document';

  InspectDocumentToolHandler({
    PdfDocumentHostBridge? pdfHostBridge,
    ImagePayloadNormalizer? imageNormalizer,
  })  : _pdfHostBridge = pdfHostBridge,
        _imageNormalizer = imageNormalizer;

  final PdfDocumentHostBridge? _pdfHostBridge;
  final ImagePayloadNormalizer? _imageNormalizer;

  static const String _englishDescription =
      'Inspect a document inside the workspace sandbox (PDF, DOCX, XLSX, PPTX, '
      'CSV, MD, TXT). Use action="outline" first to inspect sheets, slides, '
      'headings, or PDF page count; action="read" to read paginated pages, '
      'slides, rows, or paragraphs; action="query_table" to filter and '
      'deterministically compute count/sum/avg/min/max on XLSX or CSV tables; '
      'and action="render_pages" to visually render up to 3 PDF pages for '
      'charts, diagrams, or scanned pages.';

  static const String _chineseDescription =
      '深度查阅工作区沙箱中的文档（支持 PDF、DOCX、XLSX、PPTX、CSV、MD、TXT）。'
      '建议先用 action="outline" 获取文档大纲（工作表与表头、幻灯片目录、标题结构或 PDF 页数）；'
      '用 action="read" 分页读取指定页码、幻灯片、表格行或段落；'
      '用 action="query_table" 对 XLSX/CSV 执行确定性筛选与统计（计数、求和、均值、最值）；'
      '用 action="render_pages" 将最多 3 页 PDF 渲染为图片进行视觉核对（适合图表、版式或扫描件）。';

  @override
  ToolDefinition get definition => const ToolDefinition(
        name: toolName,
        title: 'Inspect Document',
        localizedTitle: LocalizedToolText(
          english: 'Inspect Document',
          chinese: '深度查阅文档',
        ),
        descriptionForModel: _englishDescription,
        localizedDescriptionForModel: LocalizedToolText(
          english: _englishDescription,
          chinese: _chineseDescription,
        ),
        deferLoading: true,
        deferredCategory: 'documents',
        searchKeywords: [
          'pdf',
          'docx',
          'xlsx',
          'pptx',
          'csv',
          'spreadsheet',
          'table',
          'slide',
          'render',
          'page',
          'document',
          '文档',
          '表格',
          '幻灯片',
        ],
        isConcurrencySafe: true,
        canReadAlongsideQuestion: true,
        requiresConfirmation: false,
        supportedPlatforms: ['android', 'ios', 'macos', 'windows', 'linux'],
        argumentSchema: ToolArgumentSchema(
          properties: {
            'file_path': ToolArgumentProperty.string(
              description:
                  'Agent sandbox path to the target document (absolute such as /workspaces/.../file.pdf or relative to workspace cwd).',
              localizedDescription: LocalizedToolText(
                english:
                    'Agent sandbox path to the target document (absolute such as /workspaces/.../file.pdf or relative to workspace cwd).',
                chinese: '目标文档的 agent 沙箱路径（如 /workspaces/.../file.pdf 或相对路径）。',
              ),
            ),
            'action': ToolArgumentProperty.string(
              description:
                  'Inspection mode: "outline" for structure overview, "read" for paginated text/rows/slides, "query_table" for deterministic XLSX/CSV filtering and aggregation, or "render_pages" to visually render up to 3 PDF pages.',
              localizedDescription: LocalizedToolText(
                english:
                    'Inspection mode: "outline" for structure overview, "read" for paginated text/rows/slides, "query_table" for deterministic XLSX/CSV filtering and aggregation, or "render_pages" to visually render up to 3 PDF pages.',
                chinese:
                    '查阅模式："outline" 查看大纲，"read" 分页读取内容，"query_table" 对 XLSX/CSV 做确定性筛选聚合，"render_pages" 渲染最多 3 页 PDF 供视觉查看。',
              ),
              enumValues: ['outline', 'read', 'query_table', 'render_pages'],
            ),
            'sheet': ToolArgumentProperty.string(
              description:
                  'Optional worksheet name (or 1-based sheet index) for XLSX read or query_table.',
              localizedDescription: LocalizedToolText(
                english:
                    'Optional worksheet name (or 1-based sheet index) for XLSX read or query_table.',
                chinese: '可选工作表名称（或从 1 开始的序号），用于 XLSX 的 read 或 query_table。',
              ),
            ),
            'start': ToolArgumentProperty.integer(
              description:
                  'Optional 1-based start page, slide, row, or paragraph/line index for read (or starting PDF page for render_pages when pages is omitted).',
              localizedDescription: LocalizedToolText(
                english:
                    'Optional 1-based start page, slide, row, or paragraph/line index for read (or starting PDF page for render_pages when pages is omitted).',
                chinese: '可选起始页/幻灯片/行/段落号（从 1 开始），用于 read 或省略 pages 时的 render_pages。',
              ),
            ),
            'end': ToolArgumentProperty.integer(
              description:
                  'Optional 1-based inclusive end page, slide, row, or paragraph/line index for read.',
              localizedDescription: LocalizedToolText(
                english:
                    'Optional 1-based inclusive end page, slide, row, or paragraph/line index for read.',
                chinese: '可选结束页/幻灯片/行/段落号（从 1 开始，含边界），用于 read。',
              ),
            ),
            'pages': ToolArgumentProperty(
              type: 'array',
              description:
                  'Optional list of up to 3 1-based PDF page numbers to visually render with action="render_pages".',
              localizedDescription: LocalizedToolText(
                english:
                    'Optional list of up to 3 1-based PDF page numbers to visually render with action="render_pages".',
                chinese: '可选要渲染的 PDF 页码列表（从 1 开始，每次最多 3 页），用于 action="render_pages"。',
              ),
              items: ToolArgumentProperty.integer(
                description: '1-based PDF page number.',
                localizedDescription: LocalizedToolText(
                  english: '1-based PDF page number.',
                  chinese: '从 1 开始的 PDF 页码。',
                ),
              ),
              minItems: 1,
              maxItems: DocumentInspectionService.maxRenderPagesPerCall,
            ),
            'filter_column': ToolArgumentProperty.string(
              description:
                  'Optional column header name (or Excel column letter) to filter on in query_table.',
              localizedDescription: LocalizedToolText(
                english:
                    'Optional column header name (or Excel column letter) to filter on in query_table.',
                chinese: '可选筛选列名（或列字母），用于 query_table。',
              ),
            ),
            'filter_equals': ToolArgumentProperty.string(
              description:
                  'Optional exact case-insensitive match value applied to filter_column in query_table.',
              localizedDescription: LocalizedToolText(
                english:
                    'Optional exact case-insensitive match value applied to filter_column in query_table.',
                chinese: '可选精确匹配值（不区分大小写），需配合 filter_column 使用。',
              ),
            ),
            'filter_contains': ToolArgumentProperty.string(
              description:
                  'Optional case-insensitive substring filter applied to filter_column in query_table.',
              localizedDescription: LocalizedToolText(
                english:
                    'Optional case-insensitive substring filter applied to filter_column in query_table.',
                chinese: '可选包含子串匹配值（不区分大小写），需配合 filter_column 使用。',
              ),
            ),
            'aggregate_column': ToolArgumentProperty.string(
              description:
                  'Optional column header name (or Excel column letter) to compute exact count, numericCount, sum, avg, min, and max in query_table.',
              localizedDescription: LocalizedToolText(
                english:
                    'Optional column header name (or Excel column letter) to compute exact count, numericCount, sum, avg, min, and max in query_table.',
                chinese: '可选聚合列名（或列字母），用于计算精确的计数、求和、均值、最小值和最大值。',
              ),
            ),
          },
          required: ['file_path', 'action'],
        ),
      );

  @override
  Future<ToolArgumentResolution> normalizeArguments({
    required Map<String, dynamic> rawArguments,
    required String userMessage,
    required List<ChatMessage> history,
    required DateTime now,
  }) async {
    final rawPath = rawArguments['file_path'];
    if (rawPath is! String || rawPath.trim().isEmpty) {
      return ToolArgumentResolution.invalid(
        errorCode: 'invalid_file_path',
        errorSummary: 'inspect_document failed: missing file_path',
      );
    }

    final rawAction = rawArguments['action'];
    if (rawAction is! String ||
        DocumentInspectionAction.tryParse(rawAction) == null) {
      return ToolArgumentResolution.invalid(
        errorCode: 'invalid_action',
        errorSummary:
            'inspect_document failed: action must be outline, read, query_table, or render_pages',
      );
    }
    final action = DocumentInspectionAction.tryParse(rawAction)!;

    final normalized = <String, dynamic>{
      'file_path': rawPath.trim(),
      'action': action.wireName,
    };

    final rawSheet = rawArguments['sheet'];
    if (rawSheet != null) {
      if (rawSheet is! String) {
        return ToolArgumentResolution.invalid(
          errorCode: 'invalid_sheet',
          errorSummary: 'inspect_document failed: sheet must be a string',
        );
      }
      final trimmed = rawSheet.trim();
      if (trimmed.isNotEmpty) {
        normalized['sheet'] = trimmed;
      }
    }

    final start = _parsePositiveInt(rawArguments['start']);
    if (rawArguments['start'] != null && start == null) {
      return ToolArgumentResolution.invalid(
        errorCode: 'invalid_start',
        errorSummary: 'inspect_document failed: start must be a positive integer',
      );
    }
    if (start != null) {
      normalized['start'] = start;
    }

    final end = _parsePositiveInt(rawArguments['end']);
    if (rawArguments['end'] != null && end == null) {
      return ToolArgumentResolution.invalid(
        errorCode: 'invalid_end',
        errorSummary: 'inspect_document failed: end must be a positive integer',
      );
    }
    if (end != null) {
      if (start != null && end < start) {
        return ToolArgumentResolution.invalid(
          errorCode: 'invalid_range',
          errorSummary: 'inspect_document failed: end must be >= start',
        );
      }
      normalized['end'] = end;
    }

    final rawPages = rawArguments['pages'];
    if (rawPages != null) {
      if (rawPages is! List) {
        return ToolArgumentResolution.invalid(
          errorCode: 'invalid_pages',
          errorSummary: 'inspect_document failed: pages must be a list of integers',
        );
      }
      final parsedPages = <int>[];
      for (final item in rawPages) {
        final page = _parsePositiveInt(item);
        if (page == null) {
          return ToolArgumentResolution.invalid(
            errorCode: 'invalid_pages',
            errorSummary:
                'inspect_document failed: pages must contain positive integers',
          );
        }
        if (!parsedPages.contains(page)) {
          parsedPages.add(page);
        }
      }
      if (parsedPages.isEmpty) {
        return ToolArgumentResolution.invalid(
          errorCode: 'invalid_pages',
          errorSummary: 'inspect_document failed: pages must not be empty',
        );
      }
      normalized['pages'] = parsedPages;
    }

    for (final key in const [
      'filter_column',
      'filter_equals',
      'filter_contains',
      'aggregate_column',
    ]) {
      final value = rawArguments[key];
      if (value == null) continue;
      if (value is! String) {
        return ToolArgumentResolution.invalid(
          errorCode: 'invalid_$key',
          errorSummary: 'inspect_document failed: $key must be a string',
        );
      }
      final trimmed = value.trim();
      if (trimmed.isNotEmpty) {
        normalized[key] = trimmed;
      }
    }

    final hasFilterValue = normalized.containsKey('filter_equals') ||
        normalized.containsKey('filter_contains');
    if (hasFilterValue && !normalized.containsKey('filter_column')) {
      return ToolArgumentResolution.invalid(
        errorCode: 'missing_filter_column',
        errorSummary:
            'inspect_document failed: filter_column is required when filter_equals or filter_contains is set',
      );
    }

    return ToolArgumentResolution.valid(normalized);
  }

  @override
  Future<ToolResult> execute(ToolExecutionContext context) async {
    final fileTools = context.hostAdapters.fileTools;
    if (fileTools == null) {
      return const ToolResult(
        toolName: toolName,
        status: ToolExecutionStatus.failure,
        summary: '查阅文档失败：文件沙箱适配器不可用',
        errorMessage: 'unsupported_tool',
      );
    }

    if (context.isCancellationRequested?.call() == true) {
      return const ToolResult(
        toolName: toolName,
        status: ToolExecutionStatus.failure,
        summary: '查阅文档已取消',
        errorMessage: 'cancelled',
      );
    }

    final action = DocumentInspectionAction.tryParse(
          context.arguments['action'] as String?,
        ) ??
        DocumentInspectionAction.outline;
    final rawPages = context.arguments['pages'];
    final pages = rawPages is List
        ? rawPages.whereType<num>().map((n) => n.toInt()).toList(growable: false)
        : null;

    final service = DocumentInspectionService(
      rootService: fileTools.rootService,
      pathPolicy: fileTools.pathPolicy,
      pdfBridge: _pdfHostBridge,
      imageNormalizer: _imageNormalizer,
    );

    final outcome = await service.inspect(
      filePath: context.arguments['file_path'] as String,
      action: action,
      cwd: context.cwd,
      sheet: context.arguments['sheet'] as String?,
      start: context.arguments['start'] as int?,
      end: context.arguments['end'] as int?,
      pages: pages,
      filterColumn: context.arguments['filter_column'] as String?,
      filterEquals: context.arguments['filter_equals'] as String?,
      filterContains: context.arguments['filter_contains'] as String?,
      aggregateColumn: context.arguments['aggregate_column'] as String?,
      canReadPath: fileTools.readAccess(context.currentTurnEvents),
    );

    if (context.isCancellationRequested?.call() == true) {
      return const ToolResult(
        toolName: toolName,
        status: ToolExecutionStatus.failure,
        summary: '查阅文档已取消',
        errorMessage: 'cancelled',
      );
    }

    if (!outcome.isSuccess) {
      return ToolResult(
        toolName: toolName,
        status: ToolExecutionStatus.failure,
        summary: '查阅文档失败：${outcome.errorCode ?? 'document_unreadable'}',
        errorMessage: outcome.errorCode ?? 'document_unreadable',
        data: {
          'action': outcome.action,
          if (outcome.filePath != null) 'filePath': outcome.filePath,
          if (outcome.format != null) 'format': outcome.format,
          if (outcome.byteSize != null) 'byteSize': outcome.byteSize,
          if (outcome.errorMessage != null) 'message': outcome.errorMessage,
          ...outcome.payload,
        },
      );
    }

    final formattedContent =
        DocumentInspectionResultFormatter.formatResult(outcome);
    final summary = _buildSuccessSummary(outcome);
    return ToolResult(
      toolName: toolName,
      status: ToolExecutionStatus.success,
      summary: summary,
      data: {
        'action': outcome.action,
        'filePath': outcome.filePath,
        'format': outcome.format,
        'byteSize': outcome.byteSize,
        ...outcome.payload,
        'content': formattedContent,
        if (outcome.attachments.isNotEmpty)
          'multimodalAttachments': [
            for (final attachment in outcome.attachments) attachment.toJson(),
          ],
      },
    );
  }

  static String _buildSuccessSummary(DocumentInspectionResult outcome) {
    final pathLabel = outcome.filePath ?? '文档';
    return switch (outcome.action) {
      'outline' => '已获取文档大纲：$pathLabel',
      'read' => '已分页读取文档：$pathLabel',
      'query_table' => '已完成表格查询统计：$pathLabel',
      'render_pages' =>
        '已渲染 ${outcome.attachments.length} 页 PDF 图像：$pathLabel',
      _ => '已查阅文档：$pathLabel',
    };
  }

  static int? _parsePositiveInt(Object? raw) {
    if (raw is! num || !raw.isFinite || raw != raw.truncate()) {
      return null;
    }
    final value = raw.toInt();
    return value > 0 ? value : null;
  }
}
