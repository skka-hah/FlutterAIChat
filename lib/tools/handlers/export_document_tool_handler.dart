import '../../models/chat_message.dart';
import '../../models/tool/localized_tool_text.dart';
import '../../models/tool/tool_argument_property.dart';
import '../../models/tool/tool_argument_schema.dart';
import '../../models/tool/tool_definition.dart';
import '../../models/tool/tool_result.dart';
import '../../services/documents/document_export_result_formatter.dart';
import '../../services/documents/document_export_service.dart';
import '../core/tool_argument_resolution.dart';
import '../core/tool_execution_context.dart';
import '../core/tool_handler.dart';

/// Deferred write tool for pure-Dart export of structured spreadsheets (XLSX,
/// CSV) and printable HTML reports into the workspace sandbox.
class ExportDocumentToolHandler extends ToolHandler {
  static const String toolName = 'export_document';

  ExportDocumentToolHandler({
    int? maxOutputBytesOverride,
  }) : _maxOutputBytesOverride = maxOutputBytesOverride;

  final int? _maxOutputBytesOverride;

  static const String _englishDescription =
      'Export structured data into a downloadable file in the workspace sandbox '
      'under /workspaces/<id>/exports/. Supports multi-sheet Excel workbooks '
      '(format="xlsx"), RFC 4180 spreadsheets (format="csv"), and clean '
      'print-ready reports with sections, callouts, and tables (format="html"). '
      'Never overwrites existing files; auto-suffixes on filename collision.';

  static const String _chineseDescription =
      '将结构化数据导出为工作区沙箱 /workspaces/<id>/exports/ 下可打开和分享的文件。'
      '支持多工作表 Excel（format="xlsx"）、RFC 4180 CSV 表格（format="csv"）以及'
      '包含章节、摘要提示框与表格的可打印 HTML 报告（format="html"）。'
      '导出时不会覆盖已有文件，同名文件会自动追加序号后缀。';

  @override
  ToolDefinition get definition => const ToolDefinition(
        name: toolName,
        title: 'Export Document',
        localizedTitle: LocalizedToolText(
          english: 'Export Document',
          chinese: '导出文档',
        ),
        descriptionForModel: _englishDescription,
        localizedDescriptionForModel: LocalizedToolText(
          english: _englishDescription,
          chinese: _chineseDescription,
        ),
        deferLoading: true,
        deferredCategory: 'documents',
        searchKeywords: [
          'export',
          'xlsx',
          'excel',
          'csv',
          'report',
          'html',
          'spreadsheet',
          'document',
          '导出',
          '表格',
          '报告',
        ],
        isConcurrencySafe: false,
        supportedPlatforms: ['android', 'ios', 'macos', 'windows', 'linux'],
        argumentSchema: ToolArgumentSchema(
          properties: {
            'format': ToolArgumentProperty.string(
              description:
                  'Target export format: "xlsx" for Excel workbook, "csv" for comma-separated table, or "html" for a self-contained printable report.',
              localizedDescription: LocalizedToolText(
                english:
                    'Target export format: "xlsx" for Excel workbook, "csv" for comma-separated table, or "html" for a self-contained printable report.',
                chinese:
                    '目标导出格式："xlsx" 表示 Excel 工作簿，"csv" 表示逗号分隔表格，"html" 表示可打印独立报告。',
              ),
              enumValues: ['xlsx', 'csv', 'html'],
            ),
            'file_name': ToolArgumentProperty.string(
              description:
                  'Base file name for the exported document (extension is added automatically if omitted).',
              localizedDescription: LocalizedToolText(
                english:
                    'Base file name for the exported document (extension is added automatically if omitted).',
                chinese: '导出文档的基础文件名（若省略后缀会自动补全）。',
              ),
            ),
            'title': ToolArgumentProperty.string(
              description:
                  'Optional document title (used as report heading for html or default sheet name for single-sheet xlsx).',
              localizedDescription: LocalizedToolText(
                english:
                    'Optional document title (used as report heading for html or default sheet name for single-sheet xlsx).',
                chinese: '可选文档标题（用于 html 报告主标题或单表 xlsx 的默认工作表名）。',
              ),
            ),
            'summary': ToolArgumentProperty.string(
              description:
                  'Optional executive summary callout shown at the top of an html report.',
              localizedDescription: LocalizedToolText(
                english:
                    'Optional executive summary callout shown at the top of an html report.',
                chinese: '可选报告顶部摘要提示框文本（用于 html 报告）。',
              ),
            ),
            'include_bom': ToolArgumentProperty(
              type: 'boolean',
              description:
                  'Optional flag for csv format to prepend a UTF-8 BOM so Excel detects CJK/UTF-8 text cleanly (defaults to true).',
              localizedDescription: LocalizedToolText(
                english:
                    'Optional flag for csv format to prepend a UTF-8 BOM so Excel detects CJK/UTF-8 text cleanly (defaults to true).',
                chinese: 'csv 格式是否写入 UTF-8 BOM 以便 Excel 正确识别中文，默认为 true。',
              ),
            ),
            'sheets': ToolArgumentProperty(
              type: 'array',
              description:
                  'List of worksheets for xlsx format. Each item has name, headers (string[]), and rows (array of cell arrays).',
              localizedDescription: LocalizedToolText(
                english:
                    'List of worksheets for xlsx format. Each item has name, headers (string[]), and rows (array of cell arrays).',
                chinese:
                    'xlsx 格式的工作表列表。每项包含 name、headers（字符串数组）和 rows（二维单元格数组）。',
              ),
              minItems: 1,
              maxItems: DocumentExportService.maxSheets,
              items: ToolArgumentProperty(
                type: 'object',
                description: 'One worksheet definition.',
                properties: {
                  'name': ToolArgumentProperty.string(
                    description: 'Worksheet tab name (up to 31 characters).',
                  ),
                  'headers': ToolArgumentProperty(
                    type: 'array',
                    description: 'Column header labels.',
                    items: ToolArgumentProperty.string(
                      description: 'Column header label.',
                    ),
                  ),
                  'rows': ToolArgumentProperty(
                    type: 'array',
                    description:
                        'Data rows; each row is an array of string, number, boolean, or null cells.',
                    items: ToolArgumentProperty(
                      type: 'array',
                      description: 'Row cell values.',
                    ),
                  ),
                },
                required: ['name'],
              ),
            ),
            'headers': ToolArgumentProperty(
              type: 'array',
              description:
                  'Column headers for csv export or a single-sheet xlsx export.',
              localizedDescription: LocalizedToolText(
                english:
                    'Column headers for csv export or a single-sheet xlsx export.',
                chinese: '用于 csv 或单工作表 xlsx 的列标题数组。',
              ),
              items: ToolArgumentProperty.string(
                description: 'Column header label.',
              ),
            ),
            'rows': ToolArgumentProperty(
              type: 'array',
              description:
                  'Data rows for csv export or a single-sheet xlsx export; each row is an array of cell values.',
              localizedDescription: LocalizedToolText(
                english:
                    'Data rows for csv export or a single-sheet xlsx export; each row is an array of cell values.',
                chinese: '用于 csv 或单工作表 xlsx 的数据行（二维数组）。',
              ),
              items: ToolArgumentProperty(
                type: 'array',
                description: 'Row cell values.',
              ),
            ),
            'sections': ToolArgumentProperty(
              type: 'array',
              description:
                  'Ordered report sections for html format. Each item has heading, paragraphs (string[]), optional callout, and optional table ({headers, rows}).',
              localizedDescription: LocalizedToolText(
                english:
                    'Ordered report sections for html format. Each item has heading, paragraphs (string[]), optional callout, and optional table ({headers, rows}).',
                chinese:
                    '用于 html 报告的章节列表。每项包含 heading、paragraphs（段落数组）、可选 callout 与可选 table（{headers, rows}）。',
              ),
              items: ToolArgumentProperty(
                type: 'object',
                description: 'One report section.',
                properties: {
                  'heading': ToolArgumentProperty.string(
                    description: 'Section heading.',
                  ),
                  'paragraphs': ToolArgumentProperty(
                    type: 'array',
                    description: 'Paragraph strings for this section.',
                    items: ToolArgumentProperty.string(
                      description: 'Paragraph text.',
                    ),
                  ),
                  'callout': ToolArgumentProperty.string(
                    description: 'Optional highlighted callout note.',
                  ),
                  'table': ToolArgumentProperty(
                    type: 'object',
                    description: 'Optional table inside the section.',
                    properties: {
                      'headers': ToolArgumentProperty(
                        type: 'array',
                        description: 'Table column headers.',
                        items: ToolArgumentProperty.string(
                          description: 'Column header.',
                        ),
                      ),
                      'rows': ToolArgumentProperty(
                        type: 'array',
                        description: 'Table data rows.',
                        items: ToolArgumentProperty(
                          type: 'array',
                          description: 'Row cell values.',
                        ),
                      ),
                    },
                  ),
                },
                required: ['heading'],
              ),
            ),
          },
          required: ['format', 'file_name'],
        ),
      );

  @override
  Future<ToolArgumentResolution> normalizeArguments({
    required Map<String, dynamic> rawArguments,
    required String userMessage,
    required List<ChatMessage> history,
    required DateTime now,
  }) async {
    final rawFormat = rawArguments['format'];
    final format = rawFormat is String
        ? DocumentExportFormat.tryParse(rawFormat)
        : null;
    if (format == null) {
      return ToolArgumentResolution.invalid(
        errorCode: 'invalid_format',
        errorSummary: 'export_document failed: format must be xlsx, csv, or html',
      );
    }

    final rawFileName = rawArguments['file_name'];
    if (rawFileName is! String || rawFileName.trim().isEmpty) {
      return ToolArgumentResolution.invalid(
        errorCode: 'invalid_file_name',
        errorSummary: 'export_document failed: missing file_name',
      );
    }

    final normalized = <String, dynamic>{
      'format': format.wireName,
      'file_name': rawFileName.trim(),
    };

    for (final key in const ['title', 'summary']) {
      final value = rawArguments[key];
      if (value == null) continue;
      if (value is! String) {
        return ToolArgumentResolution.invalid(
          errorCode: 'invalid_$key',
          errorSummary: 'export_document failed: $key must be a string',
        );
      }
      final trimmed = value.trim();
      if (trimmed.isNotEmpty) {
        normalized[key] = trimmed;
      }
    }

    final rawBom = rawArguments['include_bom'];
    if (rawBom != null) {
      if (rawBom is! bool) {
        return ToolArgumentResolution.invalid(
          errorCode: 'invalid_include_bom',
          errorSummary: 'export_document failed: include_bom must be a boolean',
        );
      }
      normalized['include_bom'] = rawBom;
    }

    final parsedHeaders = _parseHeaders(rawArguments['headers']);
    if (parsedHeaders.error != null) {
      return parsedHeaders.error!;
    }
    final parsedRows = _parseRows(rawArguments['rows']);
    if (parsedRows.error != null) {
      return parsedRows.error!;
    }
    final parsedSheets = _parseSheets(rawArguments['sheets']);
    if (parsedSheets.error != null) {
      return parsedSheets.error!;
    }
    final parsedSections = _parseSections(rawArguments['sections']);
    if (parsedSections.error != null) {
      return parsedSections.error!;
    }

    if (parsedHeaders.value != null) {
      normalized['headers'] = parsedHeaders.value;
    }
    if (parsedRows.value != null) {
      normalized['rows'] = parsedRows.value;
    }
    if (parsedSheets.value != null) {
      normalized['sheets'] = parsedSheets.value;
    }
    if (parsedSections.value != null) {
      normalized['sections'] = parsedSections.value;
    }

    switch (format) {
      case DocumentExportFormat.xlsx:
        final hasSheets =
            parsedSheets.value != null && parsedSheets.value!.isNotEmpty;
        final hasFlat = (parsedHeaders.value?.isNotEmpty ?? false) ||
            (parsedRows.value?.isNotEmpty ?? false);
        if (!hasSheets && !hasFlat) {
          return ToolArgumentResolution.invalid(
            errorCode: 'empty_export_data',
            errorSummary:
                'export_document failed: xlsx requires sheets or headers/rows',
          );
        }
      case DocumentExportFormat.csv:
        final hasFlat = (parsedHeaders.value?.isNotEmpty ?? false) ||
            (parsedRows.value?.isNotEmpty ?? false);
        final hasSheetFallback =
            parsedSheets.value != null && parsedSheets.value!.isNotEmpty;
        if (!hasFlat && !hasSheetFallback) {
          return ToolArgumentResolution.invalid(
            errorCode: 'empty_export_data',
            errorSummary: 'export_document failed: csv requires headers or rows',
          );
        }
      case DocumentExportFormat.html:
        final hasSections =
            parsedSections.value != null && parsedSections.value!.isNotEmpty;
        final hasSummary = normalized.containsKey('summary');
        final hasFlat = (parsedHeaders.value?.isNotEmpty ?? false) ||
            (parsedRows.value?.isNotEmpty ?? false);
        if (!hasSections && !hasSummary && !hasFlat) {
          return ToolArgumentResolution.invalid(
            errorCode: 'empty_export_data',
            errorSummary:
                'export_document failed: html requires sections, summary, or table data',
          );
        }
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
        summary: '导出文档失败：文件沙箱适配器不可用',
        data: {'reason': 'unsupported_tool'},
        errorMessage: 'unsupported_tool',
      );
    }

    if (context.isCancellationRequested?.call() == true) {
      return const ToolResult(
        toolName: toolName,
        status: ToolExecutionStatus.failure,
        summary: '导出文档已取消',
        data: {'reason': 'cancelled'},
        errorMessage: 'cancelled',
      );
    }

    final format =
        DocumentExportFormat.tryParse(context.arguments['format'] as String?);
    if (format == null) {
      return const ToolResult(
        toolName: toolName,
        status: ToolExecutionStatus.failure,
        summary: '导出文档失败：格式无效',
        data: {'reason': 'invalid_format'},
        errorMessage: 'invalid_format',
      );
    }

    final fileName = context.arguments['file_name'] as String? ?? '';
    final title = context.arguments['title'] as String?;
    final summary = context.arguments['summary'] as String?;
    final includeBom = context.arguments['include_bom'] as bool? ?? true;
    final headers = _decodeStringList(context.arguments['headers']);
    final rows = _decodeRows(context.arguments['rows']);
    final sheets = _decodeSheets(context.arguments['sheets']);
    final sections = _decodeSections(context.arguments['sections']);

    final workspaceFileRoot =
        context.workspace?.fileRoot ?? _inferWorkspaceRoot(context.cwd);

    final service = DocumentExportService(
      rootService: fileTools.rootService,
      pathPolicy: fileTools.pathPolicy,
      maxOutputBytesOverride: _maxOutputBytesOverride,
    );

    final outcome = await service.export(
      format: format,
      fileName: fileName,
      workspaceFileRoot: workspaceFileRoot,
      title: title,
      summary: summary,
      sheets: sheets,
      headers: headers,
      rows: rows,
      sections: sections,
      includeBom: includeBom,
    );

    if (context.isCancellationRequested?.call() == true) {
      return const ToolResult(
        toolName: toolName,
        status: ToolExecutionStatus.failure,
        summary: '导出文档已取消',
        data: {'reason': 'cancelled'},
        errorMessage: 'cancelled',
      );
    }

    if (!outcome.isSuccess) {
      return ToolResult(
        toolName: toolName,
        status: ToolExecutionStatus.failure,
        summary: '导出文档失败：${outcome.errorCode ?? 'export_failed'}',
        errorMessage: outcome.errorCode ?? 'export_failed',
        data: {
          'reason': outcome.errorCode ?? 'export_failed',
          if (outcome.format != null) 'format': outcome.format,
          if (outcome.errorMessage != null) 'message': outcome.errorMessage,
        },
      );
    }

    final formatted = DocumentExportResultFormatter.formatResult(outcome);
    return ToolResult(
      toolName: toolName,
      status: ToolExecutionStatus.success,
      summary: '已导出文档：${outcome.filePath}',
      data: {
        'filePath': outcome.filePath,
        'fileName': outcome.fileName,
        'format': outcome.format,
        'mimeType': outcome.mimeType,
        'byteSize': outcome.byteSize,
        if (outcome.sheetCount != null) 'sheetCount': outcome.sheetCount,
        if (outcome.rowCount != null) 'rowCount': outcome.rowCount,
        if (outcome.sectionCount != null) 'sectionCount': outcome.sectionCount,
        'content': formatted,
      },
    );
  }

  static String _inferWorkspaceRoot(String cwd) {
    final cleaned = cwd.trim().replaceAll('\\', '/');
    final parts = cleaned.split('/').where((s) => s.isNotEmpty).toList();
    if (parts.length >= 2 &&
        parts[0] == 'workspaces' &&
        parts[1] != '.' &&
        parts[1] != '..') {
      return '/workspaces/${parts[1]}';
    }
    return '/workspaces/.default';
  }

  static ({List<String>? value, ToolArgumentResolution? error}) _parseHeaders(
    Object? raw,
  ) {
    if (raw == null) return (value: null, error: null);
    if (raw is! List) {
      return (
        value: null,
        error: ToolArgumentResolution.invalid(
          errorCode: 'invalid_headers',
          errorSummary: 'export_document failed: headers must be a list',
        ),
      );
    }
    if (raw.length > DocumentExportService.maxColumns) {
      return (
        value: null,
        error: ToolArgumentResolution.invalid(
          errorCode: 'too_many_columns',
          errorSummary:
              'export_document failed: headers exceed ${DocumentExportService.maxColumns} columns',
        ),
      );
    }
    final headers = <String>[];
    for (final item in raw) {
      if (item is String) {
        headers.add(item);
      } else if (item is num || item is bool) {
        headers.add(item.toString());
      } else {
        return (
          value: null,
          error: ToolArgumentResolution.invalid(
            errorCode: 'invalid_headers',
            errorSummary:
                'export_document failed: headers must contain scalar values',
          ),
        );
      }
    }
    return (value: headers, error: null);
  }

  static ({List<List<Object?>>? value, ToolArgumentResolution? error})
      _parseRows(Object? raw) {
    if (raw == null) return (value: null, error: null);
    if (raw is! List) {
      return (
        value: null,
        error: ToolArgumentResolution.invalid(
          errorCode: 'invalid_rows',
          errorSummary: 'export_document failed: rows must be a list of arrays',
        ),
      );
    }
    if (raw.length > DocumentExportService.maxRowsPerSheet) {
      return (
        value: null,
        error: ToolArgumentResolution.invalid(
          errorCode: 'too_many_rows',
          errorSummary:
              'export_document failed: rows exceed ${DocumentExportService.maxRowsPerSheet} limit',
        ),
      );
    }
    final rows = <List<Object?>>[];
    for (final item in raw) {
      if (item is! List) {
        return (
          value: null,
          error: ToolArgumentResolution.invalid(
            errorCode: 'invalid_rows',
            errorSummary:
                'export_document failed: each row must be an array of cell values',
          ),
        );
      }
      if (item.length > DocumentExportService.maxColumns) {
        return (
          value: null,
          error: ToolArgumentResolution.invalid(
            errorCode: 'too_many_columns',
            errorSummary:
                'export_document failed: row exceeds ${DocumentExportService.maxColumns} columns',
          ),
        );
      }
      final normalizedRow = <Object?>[];
      for (final cell in item) {
        if (cell == null || cell is String || cell is num || cell is bool) {
          normalizedRow.add(cell);
        } else {
          return (
            value: null,
            error: ToolArgumentResolution.invalid(
              errorCode: 'invalid_rows',
              errorSummary:
                  'export_document failed: cell values must be string, number, boolean, or null',
            ),
          );
        }
      }
      rows.add(normalizedRow);
    }
    return (value: rows, error: null);
  }

  static ({List<Map<String, dynamic>>? value, ToolArgumentResolution? error})
      _parseSheets(Object? raw) {
    if (raw == null) return (value: null, error: null);
    if (raw is! List) {
      return (
        value: null,
        error: ToolArgumentResolution.invalid(
          errorCode: 'invalid_sheets',
          errorSummary: 'export_document failed: sheets must be a list',
        ),
      );
    }
    if (raw.length > DocumentExportService.maxSheets) {
      return (
        value: null,
        error: ToolArgumentResolution.invalid(
          errorCode: 'too_many_sheets',
          errorSummary:
              'export_document failed: at most ${DocumentExportService.maxSheets} sheets supported',
        ),
      );
    }
    final normalized = <Map<String, dynamic>>[];
    for (var i = 0; i < raw.length; i++) {
      final item = raw[i];
      if (item is! Map) {
        return (
          value: null,
          error: ToolArgumentResolution.invalid(
            errorCode: 'invalid_sheets',
            errorSummary: 'export_document failed: each sheet must be an object',
          ),
        );
      }
      final rawName = item['name'];
      final name = rawName is String && rawName.trim().isNotEmpty
          ? rawName.trim()
          : 'Sheet${i + 1}';
      final headers = _parseHeaders(item['headers']);
      if (headers.error != null) return (value: null, error: headers.error);
      final rows = _parseRows(item['rows']);
      if (rows.error != null) return (value: null, error: rows.error);
      normalized.add({
        'name': name,
        'headers': headers.value ?? const <String>[],
        'rows': rows.value ?? const <List<Object?>>[],
      });
    }
    return (value: normalized, error: null);
  }

  static ({List<Map<String, dynamic>>? value, ToolArgumentResolution? error})
      _parseSections(Object? raw) {
    if (raw == null) return (value: null, error: null);
    if (raw is! List) {
      return (
        value: null,
        error: ToolArgumentResolution.invalid(
          errorCode: 'invalid_sections',
          errorSummary: 'export_document failed: sections must be a list',
        ),
      );
    }
    if (raw.length > DocumentExportService.maxSections) {
      return (
        value: null,
        error: ToolArgumentResolution.invalid(
          errorCode: 'too_many_sections',
          errorSummary:
              'export_document failed: at most ${DocumentExportService.maxSections} sections supported',
        ),
      );
    }
    final normalized = <Map<String, dynamic>>[];
    for (final item in raw) {
      if (item is! Map) {
        return (
          value: null,
          error: ToolArgumentResolution.invalid(
            errorCode: 'invalid_sections',
            errorSummary:
                'export_document failed: each section must be an object',
          ),
        );
      }
      final rawHeading = item['heading'];
      if (rawHeading != null && rawHeading is! String) {
        return (
          value: null,
          error: ToolArgumentResolution.invalid(
            errorCode: 'invalid_sections',
            errorSummary: 'export_document failed: section heading must be a string',
          ),
        );
      }
      final rawParagraphs = item['paragraphs'];
      final paragraphs = <String>[];
      if (rawParagraphs != null) {
        if (rawParagraphs is! List) {
          return (
            value: null,
            error: ToolArgumentResolution.invalid(
              errorCode: 'invalid_sections',
              errorSummary:
                  'export_document failed: section paragraphs must be a list of strings',
            ),
          );
        }
        for (final paragraph in rawParagraphs) {
          if (paragraph is! String) {
            return (
              value: null,
              error: ToolArgumentResolution.invalid(
                errorCode: 'invalid_sections',
                errorSummary:
                    'export_document failed: each paragraph must be a string',
              ),
            );
          }
          paragraphs.add(paragraph);
        }
      }
      final rawCallout = item['callout'];
      if (rawCallout != null && rawCallout is! String) {
        return (
          value: null,
          error: ToolArgumentResolution.invalid(
            errorCode: 'invalid_sections',
            errorSummary:
                'export_document failed: section callout must be a string',
          ),
        );
      }
      Map<String, dynamic>? tableMap;
      final rawTable = item['table'];
      if (rawTable != null) {
        if (rawTable is! Map) {
          return (
            value: null,
            error: ToolArgumentResolution.invalid(
              errorCode: 'invalid_sections',
              errorSummary:
                  'export_document failed: section table must be an object',
            ),
          );
        }
        final headers = _parseHeaders(rawTable['headers']);
        if (headers.error != null) return (value: null, error: headers.error);
        final rows = _parseRows(rawTable['rows']);
        if (rows.error != null) return (value: null, error: rows.error);
        tableMap = {
          'headers': headers.value ?? const <String>[],
          'rows': rows.value ?? const <List<Object?>>[],
        };
      }
      normalized.add({
        'heading': (rawHeading as String?)?.trim() ?? '',
        'paragraphs': paragraphs,
        if (rawCallout is String && rawCallout.trim().isNotEmpty)
          'callout': rawCallout.trim(),
        if (tableMap != null) 'table': tableMap,
      });
    }
    return (value: normalized, error: null);
  }

  static List<String> _decodeStringList(Object? raw) {
    if (raw is! List) return const <String>[];
    return raw.map((e) => e.toString()).toList(growable: false);
  }

  static List<List<Object?>> _decodeRows(Object? raw) {
    if (raw is! List) return const <List<Object?>>[];
    return [
      for (final row in raw)
        if (row is List) List<Object?>.from(row),
    ];
  }

  static List<ExportSheetData> _decodeSheets(Object? raw) {
    if (raw is! List) return const <ExportSheetData>[];
    return [
      for (final item in raw.whereType<Map>())
        ExportSheetData(
          name: item['name']?.toString() ?? 'Sheet',
          headers: _decodeStringList(item['headers']),
          rows: _decodeRows(item['rows']),
        ),
    ];
  }

  static List<ExportReportSection> _decodeSections(Object? raw) {
    if (raw is! List) return const <ExportReportSection>[];
    final result = <ExportReportSection>[];
    for (final item in raw.whereType<Map>()) {
      final rawTable = item['table'];
      ExportReportTable? table;
      if (rawTable is Map) {
        table = ExportReportTable(
          headers: _decodeStringList(rawTable['headers']),
          rows: _decodeRows(rawTable['rows']),
        );
      }
      result.add(
        ExportReportSection(
          heading: item['heading']?.toString() ?? '',
          paragraphs: _decodeStringList(item['paragraphs']),
          callout: item['callout'] is String ? item['callout'] as String : null,
          table: table,
        ),
      );
    }
    return result;
  }
}
