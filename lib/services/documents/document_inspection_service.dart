import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

import '../../models/chat/chat_attachment.dart';
import '../attachments/image_payload_normalizer.dart';
import '../file_tools/file_tool_path_policy.dart';
import '../file_tools/file_tool_root_service.dart';
import 'pdf_document_host_bridge.dart';

/// Orthogonal actions supported by [DocumentInspectionService].
enum DocumentInspectionAction {
  outline('outline'),
  read('read'),
  queryTable('query_table'),
  renderPages('render_pages');

  const DocumentInspectionAction(this.wireName);

  final String wireName;

  static DocumentInspectionAction? tryParse(String? raw) {
    final normalized = raw?.trim().toLowerCase();
    for (final value in DocumentInspectionAction.values) {
      if (value.wireName == normalized) {
        return value;
      }
    }
    return null;
  }
}

/// Structured outcome produced by [DocumentInspectionService].
///
/// Always carries agent sandbox paths (never host filesystem paths).
class DocumentInspectionResult {
  const DocumentInspectionResult._({
    required this.isSuccess,
    required this.action,
    this.filePath,
    this.format,
    this.byteSize,
    this.errorCode,
    this.errorMessage,
    this.payload = const <String, dynamic>{},
    this.attachments = const <ChatAttachment>[],
  });

  factory DocumentInspectionResult.success({
    required DocumentInspectionAction action,
    required String filePath,
    required String format,
    required int byteSize,
    required Map<String, dynamic> payload,
    List<ChatAttachment> attachments = const <ChatAttachment>[],
  }) {
    return DocumentInspectionResult._(
      isSuccess: true,
      action: action.wireName,
      filePath: filePath,
      format: format,
      byteSize: byteSize,
      payload: Map<String, dynamic>.unmodifiable(payload),
      attachments: List<ChatAttachment>.unmodifiable(attachments),
    );
  }

  factory DocumentInspectionResult.failure({
    required DocumentInspectionAction action,
    required String errorCode,
    required String errorMessage,
    String? filePath,
    String? format,
    int? byteSize,
    Map<String, dynamic> payload = const <String, dynamic>{},
  }) {
    return DocumentInspectionResult._(
      isSuccess: false,
      action: action.wireName,
      filePath: filePath,
      format: format,
      byteSize: byteSize,
      errorCode: errorCode,
      errorMessage: errorMessage,
      payload: Map<String, dynamic>.unmodifiable(payload),
    );
  }

  final bool isSuccess;
  final String action;
  final String? filePath;
  final String? format;
  final int? byteSize;
  final String? errorCode;
  final String? errorMessage;
  final Map<String, dynamic> payload;
  final List<ChatAttachment> attachments;
}

/// Shared host document inspection service supporting PDF, DOCX, XLSX, PPTX,
/// CSV, Markdown, and plain text files strictly inside the agent sandbox.
class DocumentInspectionService {
  /// Maximum file size permitted for inspection (12 MiB).
  static const int maxFileBytes = 12 * 1024 * 1024;
  static const int maxZipEntries = 2000;
  static const int maxZipUncompressedBytes = 16 * 1024 * 1024;
  static const int maxReadChars = 12000;
  static const int maxOutlinePreviewChars = 800;
  static const int maxPdfReadPagesPerCall = 10;
  static const int maxPptxReadSlidesPerCall = 20;
  static const int maxTableReadRowsPerCall = 200;
  static const int maxTextReadLinesPerCall = 400;
  static const int maxRenderPagesPerCall =
      PdfDocumentHostBridge.maxPagesPerRender;
  static const int maxRenderDimension =
      PdfDocumentHostBridge.defaultMaxRenderDimension;

  static const Set<String> supportedFormats = {
    'pdf',
    'docx',
    'xlsx',
    'pptx',
    'csv',
    'md',
    'txt',
  };

  DocumentInspectionService({
    required FileToolRootService rootService,
    FileToolPathPolicy? pathPolicy,
    PdfDocumentHostBridge? pdfBridge,
    ImagePayloadNormalizer? imageNormalizer,
  })  : _rootService = rootService,
        _pathPolicy = pathPolicy ?? FileToolPathPolicy(rootService: rootService),
        _pdfBridge = pdfBridge ?? MethodChannelPdfDocumentHostBridge(),
        _imageNormalizer = imageNormalizer ??
            ImagePayloadNormalizer(maxDimension: maxRenderDimension);

  final FileToolRootService _rootService;
  final FileToolPathPolicy _pathPolicy;
  final PdfDocumentHostBridge _pdfBridge;
  final ImagePayloadNormalizer _imageNormalizer;

  /// Inspects a sandbox document using one of the 4 orthogonal actions.
  Future<DocumentInspectionResult> inspect({
    required String filePath,
    required DocumentInspectionAction action,
    String cwd = '/',
    String? sheet,
    int? start,
    int? end,
    int? offset,
    int? limit,
    List<int>? pages,
    String? filterColumn,
    String? filterEquals,
    String? filterContains,
    String? aggregateColumn,
    int maxSampleRows = 20,
    Future<bool> Function(String agentPath)? canReadPath,
  }) async {
    final resolved = await _resolveValidatedFile(
      rawPath: filePath,
      cwd: cwd,
      action: action,
      canReadPath: canReadPath,
    );
    if (resolved.failure != null) {
      return resolved.failure!;
    }
    final target = resolved.target!;

    return switch (action) {
      DocumentInspectionAction.outline => _inspectOutline(target),
      DocumentInspectionAction.read => _inspectRead(
          target,
          sheet: sheet,
          start: start,
          end: end,
          offset: offset,
          limit: limit,
        ),
      DocumentInspectionAction.queryTable => _inspectQueryTable(
          target,
          sheet: sheet,
          filterColumn: filterColumn,
          filterEquals: filterEquals,
          filterContains: filterContains,
          aggregateColumn: aggregateColumn,
          maxSampleRows: maxSampleRows,
        ),
      DocumentInspectionAction.renderPages => _inspectRenderPages(
          target,
          pages: pages,
          start: start,
          end: end,
        ),
    };
  }

  Future<({_ValidatedDocumentFile? target, DocumentInspectionResult? failure})>
      _resolveValidatedFile({
    required String rawPath,
    required String cwd,
    required DocumentInspectionAction action,
    Future<bool> Function(String agentPath)? canReadPath,
  }) async {
    final resolution = _pathPolicy.normalizeSandboxPath(rawPath, cwd: cwd);
    if (!resolution.isValid ||
        resolution.agentPath == null ||
        resolution.relativePath == null) {
      return (
        target: null,
        failure: DocumentInspectionResult.failure(
          action: action,
          errorCode: resolution.errorCode ?? 'invalid_file_path',
          errorMessage: 'Invalid document path outside the workspace sandbox.',
        ),
      );
    }

    final agentPath = resolution.agentPath!;
    if (canReadPath != null && !await canReadPath(agentPath)) {
      return (
        target: null,
        failure: DocumentInspectionResult.failure(
          action: action,
          filePath: agentPath,
          errorCode: 'skill_file_access_denied',
          errorMessage: 'Access to this protected Skill file is not authorized.',
        ),
      );
    }

    final file = _rootService.resolveFile(resolution.relativePath!);
    if (!await file.exists()) {
      return (
        target: null,
        failure: DocumentInspectionResult.failure(
          action: action,
          filePath: agentPath,
          errorCode: 'file_not_found',
          errorMessage: 'Document file not found at $agentPath.',
        ),
      );
    }

    final String canonicalRoot;
    final String canonicalFile;
    try {
      canonicalRoot = await _rootService.rootDirectory.resolveSymbolicLinks();
      canonicalFile = await file.resolveSymbolicLinks();
    } on FileSystemException {
      return (
        target: null,
        failure: DocumentInspectionResult.failure(
          action: action,
          filePath: agentPath,
          errorCode: 'path_outside_sandbox',
          errorMessage: 'Document path could not be verified inside sandbox.',
        ),
      );
    }
    if (!(p.equals(canonicalFile, canonicalRoot) ||
        p.isWithin(canonicalRoot, canonicalFile))) {
      return (
        target: null,
        failure: DocumentInspectionResult.failure(
          action: action,
          filePath: agentPath,
          errorCode: 'path_outside_sandbox',
          errorMessage: 'Symbolic link target escapes the workspace sandbox.',
        ),
      );
    }

    if (!await FileSystemEntity.isFile(canonicalFile)) {
      return (
        target: null,
        failure: DocumentInspectionResult.failure(
          action: action,
          filePath: agentPath,
          errorCode: 'not_a_file',
          errorMessage: 'Target path is not a regular file.',
        ),
      );
    }

    final stat = await File(canonicalFile).stat();
    if (stat.size > maxFileBytes) {
      return (
        target: null,
        failure: DocumentInspectionResult.failure(
          action: action,
          filePath: agentPath,
          byteSize: stat.size,
          errorCode: 'file_too_large',
          errorMessage:
              'Document exceeds the 12 MiB inspection limit (${stat.size} bytes).',
        ),
      );
    }

    final format = _detectFormat(agentPath);
    if (format == null) {
      return (
        target: null,
        failure: DocumentInspectionResult.failure(
          action: action,
          filePath: agentPath,
          byteSize: stat.size,
          errorCode: 'unsupported_format',
          errorMessage:
              'Unsupported document format. Supported: PDF, DOCX, XLSX, PPTX, CSV, MD, TXT.',
        ),
      );
    }

    return (
      target: _ValidatedDocumentFile(
        agentPath: agentPath,
        canonicalHostPath: canonicalFile,
        format: format,
        byteSize: stat.size,
      ),
      failure: null,
    );
  }

  Future<DocumentInspectionResult> _inspectOutline(
    _ValidatedDocumentFile target,
  ) async {
    try {
      switch (target.format) {
        case 'pdf':
          return await _outlinePdf(target);
        case 'xlsx':
          final bytes = await File(target.canonicalHostPath).readAsBytes();
          final sheets = _parseXlsxSheets(bytes);
          return DocumentInspectionResult.success(
            action: DocumentInspectionAction.outline,
            filePath: target.agentPath,
            format: target.format,
            byteSize: target.byteSize,
            payload: {
              'sheetCount': sheets.length,
              'sheets': [
                for (final sheet in sheets)
                  {
                    'name': sheet.name,
                    'rowCount': sheet.rows.length,
                    'dataRowCount': sheet.dataRowCount,
                    'columnCount': sheet.columnCount,
                    'headers': sheet.headers.take(40).toList(growable: false),
                  },
              ],
            },
          );
        case 'csv':
          final bytes = await File(target.canonicalHostPath).readAsBytes();
          final table = _parseCsvTable(bytes);
          return DocumentInspectionResult.success(
            action: DocumentInspectionAction.outline,
            filePath: target.agentPath,
            format: target.format,
            byteSize: target.byteSize,
            payload: {
              'sheetCount': 1,
              'rowCount': table.rows.length,
              'dataRowCount': table.dataRowCount,
              'columnCount': table.columnCount,
              'headers': table.headers.take(40).toList(growable: false),
              'sheets': [
                {
                  'name': table.name,
                  'rowCount': table.rows.length,
                  'dataRowCount': table.dataRowCount,
                  'columnCount': table.columnCount,
                  'headers': table.headers.take(40).toList(growable: false),
                },
              ],
            },
          );
        case 'pptx':
          final bytes = await File(target.canonicalHostPath).readAsBytes();
          final slides = _parsePptxSlides(bytes);
          return DocumentInspectionResult.success(
            action: DocumentInspectionAction.outline,
            filePath: target.agentPath,
            format: target.format,
            byteSize: target.byteSize,
            payload: {
              'slideCount': slides.length,
              'slides': [
                for (final slide in slides)
                  {
                    'slideNumber': slide.slideNumber,
                    if (slide.title.isNotEmpty)
                      'title': _boundedText(slide.title, 160),
                    'hasNotes': slide.notes.isNotEmpty,
                    if (slide.bodyPreview.isNotEmpty)
                      'preview': _boundedText(slide.bodyPreview, 180),
                  },
              ],
            },
          );
        case 'docx':
          final bytes = await File(target.canonicalHostPath).readAsBytes();
          final parsed = _parseDocx(bytes);
          return DocumentInspectionResult.success(
            action: DocumentInspectionAction.outline,
            filePath: target.agentPath,
            format: target.format,
            byteSize: target.byteSize,
            payload: {
              'paragraphCount': parsed.paragraphs.length,
              'characterCount': parsed.characterCount,
              'headings': parsed.headings.take(40).toList(growable: false),
              'preview': _boundedText(
                parsed.paragraphs.join('\n'),
                maxOutlinePreviewChars,
              ),
            },
          );
        case 'md':
        case 'txt':
          final bytes = await File(target.canonicalHostPath).readAsBytes();
          final text = _decodeUtf8Text(bytes);
          final lines = const LineSplitter().convert(text);
          final headings = target.format == 'md'
              ? _extractMarkdownHeadings(lines)
              : const <String>[];
          return DocumentInspectionResult.success(
            action: DocumentInspectionAction.outline,
            filePath: target.agentPath,
            format: target.format,
            byteSize: target.byteSize,
            payload: {
              'lineCount': lines.length,
              'characterCount': text.length,
              if (headings.isNotEmpty)
                'headings': headings.take(40).toList(growable: false),
              'preview': _boundedText(text.trim(), maxOutlinePreviewChars),
            },
          );
        default:
          return DocumentInspectionResult.failure(
            action: DocumentInspectionAction.outline,
            filePath: target.agentPath,
            format: target.format,
            byteSize: target.byteSize,
            errorCode: 'unsupported_format',
            errorMessage: 'Unsupported document format.',
          );
      }
    } on _DocumentParseFailure catch (error) {
      return DocumentInspectionResult.failure(
        action: DocumentInspectionAction.outline,
        filePath: target.agentPath,
        format: target.format,
        byteSize: target.byteSize,
        errorCode: error.code,
        errorMessage: error.message,
      );
    } on PdfDocumentHostException catch (error) {
      return DocumentInspectionResult.failure(
        action: DocumentInspectionAction.outline,
        filePath: target.agentPath,
        format: target.format,
        byteSize: target.byteSize,
        errorCode: error.code,
        errorMessage: error.message ?? 'Unable to inspect PDF document.',
      );
    } catch (_) {
      return DocumentInspectionResult.failure(
        action: DocumentInspectionAction.outline,
        filePath: target.agentPath,
        format: target.format,
        byteSize: target.byteSize,
        errorCode: 'document_unreadable',
        errorMessage: 'Unable to parse document structure.',
      );
    }
  }

  Future<DocumentInspectionResult> _outlinePdf(
    _ValidatedDocumentFile target,
  ) async {
    final info = await _pdfBridge.inspectPdf(target.canonicalHostPath);
    if (info == null) {
      return DocumentInspectionResult.failure(
        action: DocumentInspectionAction.outline,
        filePath: target.agentPath,
        format: target.format,
        byteSize: target.byteSize,
        errorCode: 'pdf_host_unavailable',
        errorMessage:
            'Native PDF inspection is unavailable on the current platform.',
      );
    }
    if (info.isEncrypted) {
      return DocumentInspectionResult.failure(
        action: DocumentInspectionAction.outline,
        filePath: target.agentPath,
        format: target.format,
        byteSize: target.byteSize,
        errorCode: 'pdf_encrypted',
        errorMessage: 'PDF document is password-protected.',
      );
    }
    if (!info.canExtractText) {
      return DocumentInspectionResult.failure(
        action: DocumentInspectionAction.outline,
        filePath: target.agentPath,
        format: target.format,
        byteSize: target.byteSize,
        errorCode: 'pdf_copy_restricted',
        errorMessage: 'PDF document restricts text extraction.',
      );
    }

    var preview = '';
    if (info.pageCount > 0) {
      final rawPreview = await _pdfBridge.extractPdfPageText(
        target.canonicalHostPath,
        startPage: 1,
        endPage: math.min(2, info.pageCount),
        maxChars: 2400,
      );
      preview = (rawPreview ?? '').trim();
    }
    return DocumentInspectionResult.success(
      action: DocumentInspectionAction.outline,
      filePath: target.agentPath,
      format: target.format,
      byteSize: target.byteSize,
      payload: {
        'pageCount': info.pageCount,
        if (info.title != null) 'title': info.title,
        'isEncrypted': false,
        'hasSelectableText': preview.isNotEmpty,
        'preview': _boundedText(preview, maxOutlinePreviewChars),
      },
    );
  }

  Future<DocumentInspectionResult> _inspectRead(
    _ValidatedDocumentFile target, {
    String? sheet,
    int? start,
    int? end,
    int? offset,
    int? limit,
  }) async {
    try {
      switch (target.format) {
        case 'pdf':
          return await _readPdf(target, start: start, end: end);
        case 'pptx':
          return await _readPptx(target, start: start, end: end);
        case 'xlsx':
          final bytes = await File(target.canonicalHostPath).readAsBytes();
          final sheets = _parseXlsxSheets(bytes);
          return _readTable(
            target: target,
            sheets: sheets,
            sheetName: sheet,
            start: start,
            end: end,
          );
        case 'csv':
          final bytes = await File(target.canonicalHostPath).readAsBytes();
          final table = _parseCsvTable(bytes);
          return _readTable(
            target: target,
            sheets: [table],
            sheetName: sheet,
            start: start,
            end: end,
          );
        case 'docx':
          final bytes = await File(target.canonicalHostPath).readAsBytes();
          final parsed = _parseDocx(bytes);
          return _readTextItems(
            target: target,
            unit: 'paragraphs',
            items: parsed.paragraphs,
            start: start,
            end: end,
            offset: offset,
            limit: limit,
          );
        case 'md':
        case 'txt':
          final bytes = await File(target.canonicalHostPath).readAsBytes();
          final text = _decodeUtf8Text(bytes);
          final lines = const LineSplitter().convert(text);
          return _readTextItems(
            target: target,
            unit: 'lines',
            items: lines,
            start: start,
            end: end,
            offset: offset,
            limit: limit,
          );
        default:
          return DocumentInspectionResult.failure(
            action: DocumentInspectionAction.read,
            filePath: target.agentPath,
            format: target.format,
            byteSize: target.byteSize,
            errorCode: 'unsupported_format',
            errorMessage: 'Unsupported document format.',
          );
      }
    } on _DocumentParseFailure catch (error) {
      return DocumentInspectionResult.failure(
        action: DocumentInspectionAction.read,
        filePath: target.agentPath,
        format: target.format,
        byteSize: target.byteSize,
        errorCode: error.code,
        errorMessage: error.message,
      );
    } on PdfDocumentHostException catch (error) {
      return DocumentInspectionResult.failure(
        action: DocumentInspectionAction.read,
        filePath: target.agentPath,
        format: target.format,
        byteSize: target.byteSize,
        errorCode: error.code,
        errorMessage: error.message ?? 'Unable to read PDF pages.',
      );
    } catch (_) {
      return DocumentInspectionResult.failure(
        action: DocumentInspectionAction.read,
        filePath: target.agentPath,
        format: target.format,
        byteSize: target.byteSize,
        errorCode: 'document_unreadable',
        errorMessage: 'Unable to read document content.',
      );
    }
  }

  Future<DocumentInspectionResult> _readPdf(
    _ValidatedDocumentFile target, {
    int? start,
    int? end,
  }) async {
    final info = await _pdfBridge.inspectPdf(target.canonicalHostPath);
    if (info == null) {
      return DocumentInspectionResult.failure(
        action: DocumentInspectionAction.read,
        filePath: target.agentPath,
        format: target.format,
        byteSize: target.byteSize,
        errorCode: 'pdf_host_unavailable',
        errorMessage:
            'Native PDF text extraction is unavailable on the current platform.',
      );
    }
    if (info.isEncrypted) {
      return DocumentInspectionResult.failure(
        action: DocumentInspectionAction.read,
        filePath: target.agentPath,
        format: target.format,
        byteSize: target.byteSize,
        errorCode: 'pdf_encrypted',
        errorMessage: 'PDF document is password-protected.',
      );
    }
    if (!info.canExtractText) {
      return DocumentInspectionResult.failure(
        action: DocumentInspectionAction.read,
        filePath: target.agentPath,
        format: target.format,
        byteSize: target.byteSize,
        errorCode: 'pdf_copy_restricted',
        errorMessage: 'PDF document restricts text extraction.',
      );
    }
    if (info.pageCount <= 0) {
      return DocumentInspectionResult.success(
        action: DocumentInspectionAction.read,
        filePath: target.agentPath,
        format: target.format,
        byteSize: target.byteSize,
        payload: const {
          'startPage': 0,
          'endPage': 0,
          'totalPages': 0,
          'content': '',
          'truncated': false,
          'hasMore': false,
        },
      );
    }

    final safeStart = (start ?? 1).clamp(1, info.pageCount).toInt();
    final requestedEnd = end ?? (safeStart + 4);
    final safeEnd = requestedEnd
        .clamp(
          safeStart,
          math.min(info.pageCount, safeStart + maxPdfReadPagesPerCall - 1),
        )
        .toInt();
    final extracted = await _pdfBridge.extractPdfPageText(
      target.canonicalHostPath,
      startPage: safeStart,
      endPage: safeEnd,
      maxChars: maxReadChars + 1,
    );
    if (extracted == null) {
      return DocumentInspectionResult.failure(
        action: DocumentInspectionAction.read,
        filePath: target.agentPath,
        format: target.format,
        byteSize: target.byteSize,
        errorCode: 'pdf_host_unavailable',
        errorMessage:
            'Native PDF text extraction is unavailable on the current platform.',
      );
    }
    final bounded = _clipCharacters(extracted.trim(), maxReadChars);
    return DocumentInspectionResult.success(
      action: DocumentInspectionAction.read,
      filePath: target.agentPath,
      format: target.format,
      byteSize: target.byteSize,
      payload: {
        'startPage': safeStart,
        'endPage': safeEnd,
        'totalPages': info.pageCount,
        'content': bounded.text,
        'truncated': bounded.truncated,
        'hasMore': safeEnd < info.pageCount || bounded.truncated,
      },
    );
  }

  Future<DocumentInspectionResult> _readPptx(
    _ValidatedDocumentFile target, {
    int? start,
    int? end,
  }) async {
    final bytes = await File(target.canonicalHostPath).readAsBytes();
    final slides = _parsePptxSlides(bytes);
    if (slides.isEmpty) {
      return DocumentInspectionResult.success(
        action: DocumentInspectionAction.read,
        filePath: target.agentPath,
        format: target.format,
        byteSize: target.byteSize,
        payload: const {
          'startSlide': 0,
          'endSlide': 0,
          'totalSlides': 0,
          'content': '',
          'truncated': false,
          'hasMore': false,
        },
      );
    }

    final totalSlides = slides.length;
    final safeStart = (start ?? 1).clamp(1, totalSlides);
    final requestedEnd = end ?? (safeStart + 4);
    final safeEnd = requestedEnd.clamp(
      safeStart,
      math.min(totalSlides, safeStart + maxPptxReadSlidesPerCall - 1),
    );
    final out = StringBuffer();
    for (var i = safeStart - 1; i < safeEnd; i++) {
      final slide = slides[i];
      if (out.isNotEmpty) out.writeln();
      out.writeln('[Slide ${slide.slideNumber}]');
      if (slide.text.isNotEmpty) {
        out.writeln(slide.text);
      }
      if (slide.notes.isNotEmpty) {
        out.writeln('[Notes]');
        out.writeln(slide.notes);
      }
      if (out.length > maxReadChars) break;
    }
    final bounded = _clipCharacters(out.toString().trim(), maxReadChars);
    return DocumentInspectionResult.success(
      action: DocumentInspectionAction.read,
      filePath: target.agentPath,
      format: target.format,
      byteSize: target.byteSize,
      payload: {
        'startSlide': safeStart,
        'endSlide': safeEnd,
        'totalSlides': totalSlides,
        'content': bounded.text,
        'truncated': bounded.truncated,
        'hasMore': safeEnd < totalSlides || bounded.truncated,
      },
    );
  }

  DocumentInspectionResult _readTable({
    required _ValidatedDocumentFile target,
    required List<_ParsedTable> sheets,
    String? sheetName,
    int? start,
    int? end,
  }) {
    final availableSheets = [for (final s in sheets) s.name];
    final selected = _selectTable(sheets, sheetName);
    if (selected == null) {
      return DocumentInspectionResult.failure(
        action: DocumentInspectionAction.read,
        filePath: target.agentPath,
        format: target.format,
        byteSize: target.byteSize,
        errorCode: 'sheet_not_found',
        errorMessage: 'Worksheet "$sheetName" was not found.',
        payload: {'availableSheets': availableSheets},
      );
    }

    final totalRows = selected.rows.length;
    if (totalRows == 0) {
      return DocumentInspectionResult.success(
        action: DocumentInspectionAction.read,
        filePath: target.agentPath,
        format: target.format,
        byteSize: target.byteSize,
        payload: {
          'sheet': selected.name,
          'availableSheets': availableSheets,
          'headers': selected.headers,
          'startRow': 0,
          'endRow': 0,
          'totalRows': 0,
          'content': '',
          'truncated': false,
          'hasMore': false,
        },
      );
    }

    final safeStart = (start ?? 1).clamp(1, totalRows);
    final requestedEnd = end ?? (safeStart + 49);
    final safeEnd = requestedEnd.clamp(
      safeStart,
      math.min(totalRows, safeStart + maxTableReadRowsPerCall - 1),
    );
    final out = StringBuffer();
    for (var i = safeStart - 1; i < safeEnd; i++) {
      final row = selected.rows[i];
      out.writeln('Row ${row.rowNumber}: ${row.cells.join('\t')}');
      if (out.length > maxReadChars) break;
    }
    final bounded = _clipCharacters(out.toString().trimRight(), maxReadChars);
    return DocumentInspectionResult.success(
      action: DocumentInspectionAction.read,
      filePath: target.agentPath,
      format: target.format,
      byteSize: target.byteSize,
      payload: {
        'sheet': selected.name,
        'availableSheets': availableSheets,
        'headers': selected.headers,
        'startRow': safeStart,
        'endRow': safeEnd,
        'totalRows': totalRows,
        'content': bounded.text,
        'truncated': bounded.truncated,
        'hasMore': safeEnd < totalRows || bounded.truncated,
      },
    );
  }

  DocumentInspectionResult _readTextItems({
    required _ValidatedDocumentFile target,
    required String unit,
    required List<String> items,
    int? start,
    int? end,
    int? offset,
    int? limit,
  }) {
    final total = items.length;
    if (total == 0) {
      return DocumentInspectionResult.success(
        action: DocumentInspectionAction.read,
        filePath: target.agentPath,
        format: target.format,
        byteSize: target.byteSize,
        payload: {
          'unit': unit,
          'start': 0,
          'end': 0,
          'total': 0,
          'content': '',
          'truncated': false,
          'hasMore': false,
        },
      );
    }

    final int startIndex;
    final int endIndexExclusive;
    if (offset != null) {
      startIndex = offset.clamp(0, total);
      final requestedLimit = (limit ?? 100).clamp(1, maxTextReadLinesPerCall);
      endIndexExclusive = math.min(total, startIndex + requestedLimit);
    } else {
      final safeStart = (start ?? 1).clamp(1, total).toInt();
      final requestedEnd = end ?? (safeStart + 99);
      final safeEnd = requestedEnd
          .clamp(
            safeStart,
            math.min(total, safeStart + maxTextReadLinesPerCall - 1),
          )
          .toInt();
      startIndex = safeStart - 1;
      endIndexExclusive = safeEnd;
    }

    final out = StringBuffer();
    for (var i = startIndex; i < endIndexExclusive; i++) {
      out.writeln('${i + 1}\t${items[i]}');
      if (out.length > maxReadChars) break;
    }
    final bounded = _clipCharacters(out.toString().trimRight(), maxReadChars);
    final returnedStart = startIndex < endIndexExclusive ? startIndex + 1 : 0;
    final returnedEnd = startIndex < endIndexExclusive ? endIndexExclusive : 0;
    return DocumentInspectionResult.success(
      action: DocumentInspectionAction.read,
      filePath: target.agentPath,
      format: target.format,
      byteSize: target.byteSize,
      payload: {
        'unit': unit,
        'start': returnedStart,
        'end': returnedEnd,
        'total': total,
        'content': bounded.text,
        'truncated': bounded.truncated,
        'hasMore': endIndexExclusive < total || bounded.truncated,
      },
    );
  }

  Future<DocumentInspectionResult> _inspectQueryTable(
    _ValidatedDocumentFile target, {
    String? sheet,
    String? filterColumn,
    String? filterEquals,
    String? filterContains,
    String? aggregateColumn,
    int maxSampleRows = 20,
  }) async {
    if (target.format != 'xlsx' && target.format != 'csv') {
      return DocumentInspectionResult.failure(
        action: DocumentInspectionAction.queryTable,
        filePath: target.agentPath,
        format: target.format,
        byteSize: target.byteSize,
        errorCode: 'unsupported_action_for_format',
        errorMessage: 'query_table is only supported for XLSX and CSV files.',
      );
    }

    try {
      final bytes = await File(target.canonicalHostPath).readAsBytes();
      final sheets = target.format == 'xlsx'
          ? _parseXlsxSheets(bytes)
          : [_parseCsvTable(bytes)];
      final availableSheets = [for (final s in sheets) s.name];
      final selected = _selectTable(sheets, sheet);
      if (selected == null) {
        return DocumentInspectionResult.failure(
          action: DocumentInspectionAction.queryTable,
          filePath: target.agentPath,
          format: target.format,
          byteSize: target.byteSize,
          errorCode: 'sheet_not_found',
          errorMessage: 'Worksheet "$sheet" was not found.',
          payload: {'availableSheets': availableSheets},
        );
      }

      final headers = selected.headers;
      final dataRows = selected.dataRows;

      int? filterIndex;
      String? resolvedFilterHeader;
      final trimmedFilterCol = filterColumn?.trim();
      if (trimmedFilterCol != null && trimmedFilterCol.isNotEmpty) {
        filterIndex = _resolveColumnIndex(headers, trimmedFilterCol);
        if (filterIndex == null) {
          return DocumentInspectionResult.failure(
            action: DocumentInspectionAction.queryTable,
            filePath: target.agentPath,
            format: target.format,
            byteSize: target.byteSize,
            errorCode: 'column_not_found',
            errorMessage: 'Filter column "$trimmedFilterCol" was not found.',
            payload: {
              'sheet': selected.name,
              'availableColumns': headers,
            },
          );
        }
        resolvedFilterHeader = headers[filterIndex];
      }

      int? aggregateIndex;
      String? resolvedAggregateHeader;
      final trimmedAggCol = aggregateColumn?.trim();
      if (trimmedAggCol != null && trimmedAggCol.isNotEmpty) {
        aggregateIndex = _resolveColumnIndex(headers, trimmedAggCol);
        if (aggregateIndex == null) {
          return DocumentInspectionResult.failure(
            action: DocumentInspectionAction.queryTable,
            filePath: target.agentPath,
            format: target.format,
            byteSize: target.byteSize,
            errorCode: 'column_not_found',
            errorMessage:
                'Aggregate column "$trimmedAggCol" was not found.',
            payload: {
              'sheet': selected.name,
              'availableColumns': headers,
            },
          );
        }
        resolvedAggregateHeader = headers[aggregateIndex];
      }

      final normalizedEquals = filterEquals?.trim().toLowerCase();
      final normalizedContains = filterContains?.trim().toLowerCase();
      final matched = <_TableRow>[];
      for (final row in dataRows) {
        if (filterIndex != null) {
          final cellValue =
              filterIndex < row.cells.length ? row.cells[filterIndex] : '';
          final normalizedCell = cellValue.trim().toLowerCase();
          if (normalizedEquals != null &&
              normalizedEquals.isNotEmpty &&
              normalizedCell != normalizedEquals) {
            continue;
          }
          if (normalizedContains != null &&
              normalizedContains.isNotEmpty &&
              !normalizedCell.contains(normalizedContains)) {
            continue;
          }
        }
        matched.add(row);
      }

      Map<String, dynamic>? aggregation;
      if (aggregateIndex != null && resolvedAggregateHeader != null) {
        var nonEmptyCount = 0;
        var numericCount = 0;
        var sum = 0.0;
        double? minVal;
        double? maxVal;
        for (final row in matched) {
          final rawCell = aggregateIndex < row.cells.length
              ? row.cells[aggregateIndex].trim()
              : '';
          if (rawCell.isEmpty) continue;
          nonEmptyCount++;
          final numeric = _tryParseTableNumber(rawCell);
          if (numeric != null) {
            numericCount++;
            sum += numeric;
            minVal = minVal == null ? numeric : math.min(minVal, numeric);
            maxVal = maxVal == null ? numeric : math.max(maxVal, numeric);
          }
        }
        aggregation = {
          'column': resolvedAggregateHeader,
          'count': matched.length,
          'nonEmptyCount': nonEmptyCount,
          'numericCount': numericCount,
          'sum': numericCount > 0 ? sum : null,
          'avg': numericCount > 0 ? sum / numericCount : null,
          'min': minVal,
          'max': maxVal,
        };
      }

      final sampleLimit = maxSampleRows.clamp(1, 50);
      final sampleRows = <Map<String, dynamic>>[];
      for (final row in matched.take(sampleLimit)) {
        final values = <String, String>{};
        for (var c = 0; c < headers.length; c++) {
          values[headers[c]] = c < row.cells.length ? row.cells[c] : '';
        }
        sampleRows.add({
          'rowNumber': row.rowNumber,
          'values': values,
        });
      }

      return DocumentInspectionResult.success(
        action: DocumentInspectionAction.queryTable,
        filePath: target.agentPath,
        format: target.format,
        byteSize: target.byteSize,
        payload: {
          'sheet': selected.name,
          'availableSheets': availableSheets,
          'headers': headers,
          'totalRows': dataRows.length,
          'matchedRowCount': matched.length,
          if (resolvedFilterHeader != null)
            'filter': {
              'column': resolvedFilterHeader,
              if (filterEquals != null && filterEquals.trim().isNotEmpty)
                'equals': filterEquals.trim(),
              if (filterContains != null && filterContains.trim().isNotEmpty)
                'contains': filterContains.trim(),
            },
          if (aggregation != null) 'aggregation': aggregation,
          'sampleRows': sampleRows,
          'truncated': matched.length > sampleRows.length,
        },
      );
    } on _DocumentParseFailure catch (error) {
      return DocumentInspectionResult.failure(
        action: DocumentInspectionAction.queryTable,
        filePath: target.agentPath,
        format: target.format,
        byteSize: target.byteSize,
        errorCode: error.code,
        errorMessage: error.message,
      );
    } catch (_) {
      return DocumentInspectionResult.failure(
        action: DocumentInspectionAction.queryTable,
        filePath: target.agentPath,
        format: target.format,
        byteSize: target.byteSize,
        errorCode: 'document_unreadable',
        errorMessage: 'Unable to query tabular document.',
      );
    }
  }

  Future<DocumentInspectionResult> _inspectRenderPages(
    _ValidatedDocumentFile target, {
    List<int>? pages,
    int? start,
    int? end,
  }) async {
    if (target.format != 'pdf') {
      return DocumentInspectionResult.failure(
        action: DocumentInspectionAction.renderPages,
        filePath: target.agentPath,
        format: target.format,
        byteSize: target.byteSize,
        errorCode: 'unsupported_action_for_format',
        errorMessage: 'render_pages is only supported for PDF documents.',
      );
    }

    try {
      final info = await _pdfBridge.inspectPdf(target.canonicalHostPath);
      if (info == null) {
        return DocumentInspectionResult.failure(
          action: DocumentInspectionAction.renderPages,
          filePath: target.agentPath,
          format: target.format,
          byteSize: target.byteSize,
          errorCode: 'pdf_host_unavailable',
          errorMessage:
              'Native PDF page rendering is unavailable on the current platform.',
        );
      }
      if (info.isEncrypted) {
        return DocumentInspectionResult.failure(
          action: DocumentInspectionAction.renderPages,
          filePath: target.agentPath,
          format: target.format,
          byteSize: target.byteSize,
          errorCode: 'pdf_encrypted',
          errorMessage: 'PDF document is password-protected.',
        );
      }
      if (!info.canExtractText) {
        return DocumentInspectionResult.failure(
          action: DocumentInspectionAction.renderPages,
          filePath: target.agentPath,
          format: target.format,
          byteSize: target.byteSize,
          errorCode: 'pdf_copy_restricted',
          errorMessage: 'PDF document restricts page rendering.',
        );
      }

      final requested = _resolveRequestedRenderPages(
        pages: pages,
        start: start,
        end: end,
      );
      final validPages = <int>[];
      var capped = false;
      for (final page in requested) {
        if (page < 1 || page > info.pageCount) continue;
        if (validPages.contains(page)) continue;
        if (validPages.length >= maxRenderPagesPerCall) {
          capped = true;
          break;
        }
        validPages.add(page);
      }
      if (validPages.isEmpty) {
        return DocumentInspectionResult.failure(
          action: DocumentInspectionAction.renderPages,
          filePath: target.agentPath,
          format: target.format,
          byteSize: target.byteSize,
          errorCode: 'invalid_page_range',
          errorMessage:
              'Requested pages are out of range (document has ${info.pageCount} pages).',
          payload: {'pageCount': info.pageCount},
        );
      }

      final rendered = await _pdfBridge.renderPdfPages(
        target.canonicalHostPath,
        pages: validPages,
        maxDimension: maxRenderDimension,
      );
      if (rendered.isEmpty) {
        return DocumentInspectionResult.failure(
          action: DocumentInspectionAction.renderPages,
          filePath: target.agentPath,
          format: target.format,
          byteSize: target.byteSize,
          errorCode: 'pdf_render_empty',
          errorMessage: 'Unable to render the requested PDF pages.',
        );
      }

      final baseName = p.posix.basenameWithoutExtension(target.agentPath);
      final pathHash =
          target.agentPath.hashCode.toUnsigned(32).toRadixString(16);
      final attachments = <ChatAttachment>[];
      final renderedMetadata = <Map<String, dynamic>>[];

      for (final page in rendered.take(maxRenderPagesPerCall)) {
        final detectedMime =
            ImagePayloadNormalizer.detectImageMimeType(page.bytes) ??
                page.mimeType.trim().toLowerCase();
        if (!ImagePayloadNormalizer.supportedMimeTypes.contains(detectedMime)) {
          continue;
        }
        final ext = switch (detectedMime) {
          'image/png' => 'png',
          'image/webp' => 'webp',
          _ => 'jpg',
        };
        final draft = ChatAttachment.image(
          localId: 'pdf_${pathHash}_p${page.pageNumber}',
          fileName: '${baseName}_page_${page.pageNumber}.$ext',
          mimeType: detectedMime,
          status: ChatAttachmentStatus.ready,
          byteSize: page.bytes.length,
          providerFileRefJson: {
            if (page.width > 0) 'width': page.width,
            if (page.height > 0) 'height': page.height,
            'pageNumber': page.pageNumber,
          },
        );
        final normalized = await _imageNormalizer.normalizeAttachment(
          draft,
          bytes: page.bytes,
        );
        final ref = normalized.providerFileRefJson;
        final dataUrl = ref?['data_url'];
        if (dataUrl is! String || dataUrl.trim().isEmpty) {
          continue;
        }
        attachments.add(normalized);
        renderedMetadata.add({
          'pageNumber': page.pageNumber,
          'mimeType': normalized.mimeType,
          'byteSize': normalized.byteSize ?? page.bytes.length,
          if (ref?['width'] is num) 'width': (ref!['width'] as num).toInt(),
          if (ref?['height'] is num) 'height': (ref!['height'] as num).toInt(),
        });
      }

      if (attachments.isEmpty) {
        return DocumentInspectionResult.failure(
          action: DocumentInspectionAction.renderPages,
          filePath: target.agentPath,
          format: target.format,
          byteSize: target.byteSize,
          errorCode: 'pdf_render_oversized',
          errorMessage:
              'Rendered PDF page images exceeded the inline size budget or had unsupported image bytes.',
        );
      }

      return DocumentInspectionResult.success(
        action: DocumentInspectionAction.renderPages,
        filePath: target.agentPath,
        format: target.format,
        byteSize: target.byteSize,
        attachments: attachments,
        payload: {
          'pageCount': info.pageCount,
          'renderedPages': renderedMetadata,
          'requestedPagesCapped': capped,
        },
      );
    } on PdfDocumentHostException catch (error) {
      return DocumentInspectionResult.failure(
        action: DocumentInspectionAction.renderPages,
        filePath: target.agentPath,
        format: target.format,
        byteSize: target.byteSize,
        errorCode: error.code,
        errorMessage: error.message ?? 'Unable to render PDF pages.',
      );
    } catch (_) {
      return DocumentInspectionResult.failure(
        action: DocumentInspectionAction.renderPages,
        filePath: target.agentPath,
        format: target.format,
        byteSize: target.byteSize,
        errorCode: 'pdf_render_failed',
        errorMessage: 'Unable to render PDF pages.',
      );
    }
  }

  static List<int> _resolveRequestedRenderPages({
    List<int>? pages,
    int? start,
    int? end,
  }) {
    if (pages != null && pages.isNotEmpty) {
      return pages;
    }
    if (start != null && start > 0) {
      final safeEnd = (end != null && end >= start) ? end : start;
      final result = <int>[];
      for (var page = start;
          page <= safeEnd && result.length <= maxRenderPagesPerCall;
          page++) {
        result.add(page);
      }
      return result;
    }
    return const [1];
  }

  static String? _detectFormat(String agentPath) {
    final ext = p.posix.extension(agentPath).toLowerCase();
    return switch (ext) {
      '.pdf' => 'pdf',
      '.docx' => 'docx',
      '.xlsx' => 'xlsx',
      '.pptx' => 'pptx',
      '.csv' => 'csv',
      '.md' || '.markdown' => 'md',
      '.txt' => 'txt',
      _ => null,
    };
  }

  static _SafeOoxmlArchive _openOoxml(Uint8List bytes) {
    final Archive zip;
    try {
      zip = ZipDecoder().decodeBytes(bytes);
    } catch (_) {
      throw const _DocumentParseFailure(
        'corrupt_archive',
        'Document archive is corrupt or password-protected.',
      );
    }
    if (zip.length > maxZipEntries) {
      throw const _DocumentParseFailure(
        'archive_too_complex',
        'Document archive exceeds entry safety limit.',
      );
    }
    return _SafeOoxmlArchive(zip);
  }

  static _ParsedDocx _parseDocx(Uint8List bytes) {
    final ooxml = _openOoxml(bytes);
    final doc = ooxml.readXml('word/document.xml');
    if (doc == null) {
      throw const _DocumentParseFailure(
        'corrupt_docx',
        'DOCX file is missing word/document.xml.',
      );
    }
    final paragraphs = <String>[];
    final headings = <String>[];
    var chars = 0;
    for (final para in _elements(doc, 'p')) {
      final text = _elements(para, 't').map((v) => v.innerText).join().trim();
      if (text.isEmpty) continue;
      paragraphs.add(text);
      chars += text.length;
      final style = _elements(para, 'pStyle').firstOrNull?.getAttribute('val') ??
          _elements(para, 'pStyle')
              .firstOrNull
              ?.attributes
              .where((a) => a.name.local == 'val')
              .firstOrNull
              ?.value;
      if (style != null && _isDocxHeadingStyle(style)) {
        headings.add(text);
      }
    }
    return _ParsedDocx(
      paragraphs: paragraphs,
      headings: headings,
      characterCount: chars,
    );
  }

  static bool _isDocxHeadingStyle(String style) {
    final lower = style.trim().toLowerCase();
    return lower.startsWith('heading') ||
        lower == 'title' ||
        lower == 'subtitle' ||
        style.contains('标题');
  }

  static List<_ParsedSlide> _parsePptxSlides(Uint8List bytes) {
    final ooxml = _openOoxml(bytes);
    final slidePattern = RegExp(r'^ppt/slides/slide([0-9]+)\.xml$');
    final entries = <({int number, String path})>[];
    for (final file in ooxml.files) {
      final match = slidePattern.firstMatch(file.name);
      if (match == null) continue;
      final number = int.tryParse(match.group(1)!);
      if (number == null || number <= 0) continue;
      entries.add((number: number, path: file.name));
    }
    if (entries.isEmpty) {
      throw const _DocumentParseFailure(
        'corrupt_pptx',
        'PPTX file contains no readable slides.',
      );
    }
    entries.sort((a, b) => a.number.compareTo(b.number));

    final slides = <_ParsedSlide>[];
    for (final entry in entries) {
      final slideDoc = ooxml.readXml(entry.path);
      if (slideDoc == null) continue;
      final lines = _extractPresentationLines(slideDoc);
      final title = _extractSlideTitle(slideDoc) ??
          (lines.isNotEmpty ? lines.first : '');
      final notesPath = _resolveNotesPath(ooxml, entry.number);
      final notesDoc = notesPath == null ? null : ooxml.readXml(notesPath);
      final notesLines = notesDoc == null
          ? const <String>[]
          : _extractPresentationLines(notesDoc);
      final bodyLines =
          lines.length > 1 && lines.first == title ? lines.sublist(1) : lines;
      slides.add(
        _ParsedSlide(
          slideNumber: entry.number,
          title: title,
          text: lines.join('\n'),
          notes: notesLines.join('\n'),
          bodyPreview: bodyLines.join(' '),
        ),
      );
    }
    return slides;
  }

  static String? _extractSlideTitle(XmlDocument doc) {
    for (final shape in _elements(doc, 'sp')) {
      final ph = _elements(shape, 'ph').firstOrNull;
      final type = ph?.getAttribute('type')?.toLowerCase();
      if (type == 'title' || type == 'ctrtitle') {
        final text = _extractPresentationLines(shape).join(' ').trim();
        if (text.isNotEmpty) return text;
      }
    }
    return null;
  }

  static List<String> _extractPresentationLines(XmlNode root) {
    final lines = <String>[];
    for (final para in _elements(root, 'p')) {
      final line = _elements(para, 't').map((v) => v.innerText).join().trim();
      if (line.isNotEmpty) {
        lines.add(line);
      }
    }
    if (lines.isNotEmpty) return lines;
    final joined = _elements(root, 't').map((v) => v.innerText).join().trim();
    return joined.isEmpty ? const <String>[] : <String>[joined];
  }

  static String? _resolveNotesPath(_SafeOoxmlArchive ooxml, int slideNumber) {
    final relsDoc = ooxml.readXml('ppt/slides/_rels/slide$slideNumber.xml.rels');
    if (relsDoc != null) {
      for (final rel in _elements(relsDoc, 'Relationship')) {
        final type = rel.getAttribute('Type') ?? '';
        final target = rel.getAttribute('Target') ?? '';
        if (!type.endsWith('/notesSlide') || target.isEmpty) continue;
        final normalized = _normalizeZipRelativeTarget(
          baseDir: const ['ppt', 'slides'],
          target: target,
        );
        if (normalized != null &&
            RegExp(r'^ppt/notesSlides/notesSlide[0-9]+\.xml$')
                .hasMatch(normalized)) {
          return normalized;
        }
      }
    }
    return 'ppt/notesSlides/notesSlide$slideNumber.xml';
  }

  static List<_ParsedTable> _parseXlsxSheets(Uint8List bytes) {
    final ooxml = _openOoxml(bytes);
    final shared = ooxml.readXml('xl/sharedStrings.xml');
    final sharedStrings = shared == null
        ? const <String>[]
        : _elements(shared, 'si')
            .map((v) => _elements(v, 't').map((t) => t.innerText).join())
            .toList(growable: false);

    final sheetSpecs = _resolveXlsxSheetSpecs(ooxml);
    if (sheetSpecs.isEmpty) {
      throw const _DocumentParseFailure(
        'corrupt_xlsx',
        'XLSX file contains no readable worksheets.',
      );
    }

    final tables = <_ParsedTable>[];
    for (final spec in sheetSpecs) {
      final sheetDoc = ooxml.readXml(spec.path);
      if (sheetDoc == null) continue;
      final rows = <_TableRow>[];
      var fallbackRowNumber = 0;
      for (final rowEl in _elements(sheetDoc, 'row')) {
        fallbackRowNumber++;
        final rowNumber =
            int.tryParse(rowEl.getAttribute('r') ?? '') ?? fallbackRowNumber;
        final cells = <String>[];
        for (final cell in _elements(rowEl, 'c')) {
          final value = _extractXlsxCellValue(cell, sharedStrings);
          final ref = cell.getAttribute('r');
          final colIndex = ref == null ? null : _columnIndexFromCellRef(ref);
          if (colIndex != null) {
            while (cells.length <= colIndex) {
              cells.add('');
            }
            cells[colIndex] = value;
          } else {
            cells.add(value);
          }
        }
        while (cells.isNotEmpty && cells.last.isEmpty) {
          cells.removeLast();
        }
        if (cells.any((cell) => cell.trim().isNotEmpty)) {
          rows.add(_TableRow(rowNumber: rowNumber, cells: cells));
        }
      }
      tables.add(_ParsedTable.fromRows(name: spec.name, rows: rows));
    }
    if (tables.isEmpty) {
      throw const _DocumentParseFailure(
        'corrupt_xlsx',
        'XLSX file contains no readable worksheets.',
      );
    }
    return tables;
  }

  static List<({String name, String path})> _resolveXlsxSheetSpecs(
    _SafeOoxmlArchive ooxml,
  ) {
    final workbook = ooxml.readXml('xl/workbook.xml');
    final rels = ooxml.readXml('xl/_rels/workbook.xml.rels');
    final relTargets = <String, String>{};
    if (rels != null) {
      for (final rel in _elements(rels, 'Relationship')) {
        final id = rel.getAttribute('Id');
        final target = rel.getAttribute('Target');
        if (id == null || target == null) continue;
        final normalized = _normalizeZipRelativeTarget(
          baseDir: const ['xl'],
          target: target,
        );
        if (normalized != null &&
            RegExp(r'^xl/worksheets/[^/]+\.xml$').hasMatch(normalized)) {
          relTargets[id] = normalized;
        }
      }
    }

    final resolved = <({String name, String path})>[];
    if (workbook != null) {
      var index = 0;
      for (final sheet in _elements(workbook, 'sheet')) {
        index++;
        final name = sheet.getAttribute('name')?.trim();
        final relId = sheet.attributes
            .where((a) => a.name.local == 'id')
            .firstOrNull
            ?.value;
        final targetPath =
            (relId != null ? relTargets[relId] : null) ??
                'xl/worksheets/sheet$index.xml';
        if (ooxml.hasFile(targetPath)) {
          resolved.add((
            name: (name == null || name.isEmpty) ? 'sheet$index' : name,
            path: targetPath,
          ));
        }
      }
    }
    if (resolved.isNotEmpty) {
      return resolved;
    }

    final pattern = RegExp(r'^xl/worksheets/sheet([0-9]+)\.xml$');
    final fallback = <({int number, String name, String path})>[];
    for (final file in ooxml.files) {
      final match = pattern.firstMatch(file.name);
      if (match == null) continue;
      final number = int.tryParse(match.group(1)!);
      if (number == null || number <= 0) continue;
      fallback.add((number: number, name: 'sheet$number', path: file.name));
    }
    fallback.sort((a, b) => a.number.compareTo(b.number));
    return [for (final item in fallback) (name: item.name, path: item.path)];
  }

  static String _extractXlsxCellValue(
    XmlElement cell,
    List<String> sharedStrings,
  ) {
    final type = cell.getAttribute('t');
    if (type == 'inlineStr') {
      return _elements(cell, 't').map((v) => v.innerText).join();
    }
    final raw = _elements(cell, 'v').firstOrNull?.innerText ?? '';
    return switch (type) {
      's' => () {
          final index = int.tryParse(raw);
          if (index == null || index < 0 || index >= sharedStrings.length) {
            return '';
          }
          return sharedStrings[index];
        }(),
      'b' => raw == '1' ? 'TRUE' : 'FALSE',
      'str' || 'e' || _ => raw,
    };
  }

  static int? _columnIndexFromCellRef(String ref) {
    final match = RegExp(r'^([A-Za-z]+)[0-9]+$').firstMatch(ref.trim());
    if (match == null) return null;
    return _columnLettersToIndex(match.group(1)!);
  }

  static int? _columnLettersToIndex(String letters) {
    if (letters.isEmpty || !RegExp(r'^[A-Za-z]+$').hasMatch(letters)) {
      return null;
    }
    var result = 0;
    for (final unit in letters.toUpperCase().codeUnits) {
      result = result * 26 + (unit - 64);
    }
    return result - 1;
  }

  static _ParsedTable _parseCsvTable(Uint8List bytes) {
    var text = _decodeUtf8Text(bytes);
    if (text.startsWith('\uFEFF')) {
      text = text.substring(1);
    }
    final parsedRows = _parseRfc4180Csv(text);
    final rows = <_TableRow>[];
    for (var i = 0; i < parsedRows.length; i++) {
      final cells = parsedRows[i];
      if (cells.any((cell) => cell.trim().isNotEmpty)) {
        rows.add(_TableRow(rowNumber: i + 1, cells: cells));
      }
    }
    return _ParsedTable.fromRows(name: 'default', rows: rows);
  }

  static List<List<String>> _parseRfc4180Csv(String input) {
    if (input.isEmpty) return const <List<String>>[];
    final rows = <List<String>>[];
    var currentRow = <String>[];
    final field = StringBuffer();
    var inQuotes = false;

    for (var i = 0; i < input.length; i++) {
      final ch = input[i];
      if (inQuotes) {
        if (ch == '"') {
          if (i + 1 < input.length && input[i + 1] == '"') {
            field.write('"');
            i++;
          } else {
            inQuotes = false;
          }
        } else {
          field.write(ch);
        }
      } else {
        if (ch == '"' && field.isEmpty) {
          inQuotes = true;
        } else if (ch == ',') {
          currentRow.add(field.toString());
          field.clear();
        } else if (ch == '\r') {
          if (i + 1 < input.length && input[i + 1] == '\n') {
            i++;
          }
          currentRow.add(field.toString());
          field.clear();
          rows.add(currentRow);
          currentRow = <String>[];
        } else if (ch == '\n') {
          currentRow.add(field.toString());
          field.clear();
          rows.add(currentRow);
          currentRow = <String>[];
        } else {
          field.write(ch);
        }
      }
    }
    if (field.isNotEmpty || currentRow.isNotEmpty) {
      currentRow.add(field.toString());
      rows.add(currentRow);
    }
    return rows;
  }

  static _ParsedTable? _selectTable(
    List<_ParsedTable> sheets,
    String? sheetName,
  ) {
    if (sheets.isEmpty) return null;
    final trimmed = sheetName?.trim();
    if (trimmed == null || trimmed.isEmpty) {
      return sheets.first;
    }
    for (final sheet in sheets) {
      if (sheet.name == trimmed) return sheet;
    }
    final lower = trimmed.toLowerCase();
    for (final sheet in sheets) {
      if (sheet.name.toLowerCase() == lower) return sheet;
    }
    final oneBasedIndex = int.tryParse(trimmed);
    if (oneBasedIndex != null &&
        oneBasedIndex >= 1 &&
        oneBasedIndex <= sheets.length) {
      return sheets[oneBasedIndex - 1];
    }
    return null;
  }

  static int? _resolveColumnIndex(List<String> headers, String column) {
    final trimmed = column.trim();
    if (trimmed.isEmpty) return null;
    for (var i = 0; i < headers.length; i++) {
      if (headers[i] == trimmed) return i;
    }
    final lower = trimmed.toLowerCase();
    for (var i = 0; i < headers.length; i++) {
      if (headers[i].trim().toLowerCase() == lower) return i;
    }
    final letterIndex = _columnLettersToIndex(trimmed);
    if (letterIndex != null &&
        letterIndex >= 0 &&
        letterIndex < headers.length) {
      return letterIndex;
    }
    return null;
  }

  static double? _tryParseTableNumber(String raw) {
    var cleaned = raw.trim();
    if (cleaned.isEmpty) return null;
    // Strip a single optional leading currency symbol.
    if (cleaned.length > 1 &&
        const {'\$', '¥', '€', '£'}.contains(cleaned[0])) {
      cleaned = cleaned.substring(1).trim();
    } else if (cleaned.length > 2 &&
        cleaned[0] == '-' &&
        const {'\$', '¥', '€', '£'}.contains(cleaned[1])) {
      cleaned = '-${cleaned.substring(2).trim()}';
    }
    if (cleaned.contains(',')) {
      if (!RegExp(r'^[+-]?[0-9]{1,3}(,[0-9]{3})+(\.[0-9]+)?$')
          .hasMatch(cleaned)) {
        return null;
      }
      cleaned = cleaned.replaceAll(',', '');
    }
    final parsed = double.tryParse(cleaned);
    if (parsed == null || !parsed.isFinite) return null;
    return parsed;
  }

  static String _decodeUtf8Text(Uint8List bytes) {
    try {
      return utf8.decode(bytes);
    } on FormatException {
      throw const _DocumentParseFailure(
        'invalid_utf8',
        'Text document is not valid UTF-8.',
      );
    }
  }

  static List<String> _extractMarkdownHeadings(List<String> lines) {
    final headings = <String>[];
    var inFence = false;
    for (final line in lines) {
      final trimmed = line.trim();
      if (trimmed.startsWith('```') || trimmed.startsWith('~~~')) {
        inFence = !inFence;
        continue;
      }
      if (inFence) continue;
      final match = RegExp(r'^(#{1,6})\s+(.+)$').firstMatch(trimmed);
      if (match != null) {
        headings.add('${match.group(1)} ${match.group(2)!.trim()}');
      }
    }
    return headings;
  }

  static String? _normalizeZipRelativeTarget({
    required List<String> baseDir,
    required String target,
  }) {
    final cleaned = target.trim().replaceAll('\\', '/');
    if (cleaned.isEmpty || cleaned.contains('\x00')) return null;
    final segments = cleaned.startsWith('/') ? <String>[] : List.of(baseDir);
    for (final part in cleaned.split('/')) {
      if (part.isEmpty || part == '.') continue;
      if (part == '..') {
        if (segments.isEmpty) return null;
        segments.removeLast();
        continue;
      }
      segments.add(part);
    }
    return segments.join('/');
  }

  static Iterable<XmlElement> _elements(XmlNode root, String local) =>
      root.descendants
          .whereType<XmlElement>()
          .where((e) => e.name.local == local);

  static String _boundedText(String value, int maxChars) {
    return _clipCharacters(value, maxChars).text;
  }

  static ({String text, bool truncated}) _clipCharacters(
    String value,
    int maxChars,
  ) {
    if (value.length <= maxChars) {
      return (text: value, truncated: false);
    }
    var end = maxChars;
    if (end > 0 && (value.codeUnitAt(end - 1) & 0xfc00) == 0xd800) {
      end--;
    }
    return (text: value.substring(0, end), truncated: true);
  }
}

class _ValidatedDocumentFile {
  const _ValidatedDocumentFile({
    required this.agentPath,
    required this.canonicalHostPath,
    required this.format,
    required this.byteSize,
  });

  final String agentPath;
  final String canonicalHostPath;
  final String format;
  final int byteSize;
}

class _DocumentParseFailure implements Exception {
  const _DocumentParseFailure(this.code, this.message);

  final String code;
  final String message;
}

class _SafeOoxmlArchive {
  _SafeOoxmlArchive(this._zip);

  final Archive _zip;
  int _remainingBytes = DocumentInspectionService.maxZipUncompressedBytes;

  List<ArchiveFile> get files => _zip.files;

  bool hasFile(String name) => _zip.findFile(name) != null;

  XmlDocument? readXml(String name) {
    final part = _zip.findFile(name);
    if (part == null) return null;
    if (part.size < 0 || part.size > _remainingBytes || part.isSymbolicLink) {
      throw const _DocumentParseFailure(
        'archive_too_large',
        'Decompressed document XML exceeds safety ceiling.',
      );
    }
    _remainingBytes -= part.size;
    final String xmlText;
    try {
      xmlText = utf8.decode(part.content);
    } on FormatException {
      throw const _DocumentParseFailure(
        'corrupt_xml',
        'Document XML entry is not valid UTF-8.',
      );
    }
    if (xmlText.contains('<!DOCTYPE')) {
      throw const _DocumentParseFailure(
        'unsafe_xml',
        'Document XML contains a forbidden DOCTYPE declaration.',
      );
    }
    try {
      return XmlDocument.parse(xmlText);
    } on XmlException {
      throw const _DocumentParseFailure(
        'corrupt_xml',
        'Document XML entry could not be parsed.',
      );
    }
  }
}

class _ParsedDocx {
  const _ParsedDocx({
    required this.paragraphs,
    required this.headings,
    required this.characterCount,
  });

  final List<String> paragraphs;
  final List<String> headings;
  final int characterCount;
}

class _ParsedSlide {
  const _ParsedSlide({
    required this.slideNumber,
    required this.title,
    required this.text,
    required this.notes,
    required this.bodyPreview,
  });

  final int slideNumber;
  final String title;
  final String text;
  final String notes;
  final String bodyPreview;
}

class _TableRow {
  const _TableRow({
    required this.rowNumber,
    required this.cells,
  });

  final int rowNumber;
  final List<String> cells;
}

class _ParsedTable {
  const _ParsedTable({
    required this.name,
    required this.rows,
    required this.headers,
    required this.dataRows,
    required this.columnCount,
  });

  factory _ParsedTable.fromRows({
    required String name,
    required List<_TableRow> rows,
  }) {
    if (rows.isEmpty) {
      return _ParsedTable(
        name: name,
        rows: const <_TableRow>[],
        headers: const <String>[],
        dataRows: const <_TableRow>[],
        columnCount: 0,
      );
    }
    var maxCols = 0;
    for (final row in rows) {
      if (row.cells.length > maxCols) {
        maxCols = row.cells.length;
      }
    }
    final firstRow = rows.first.cells;
    final headers = <String>[];
    final seenCounts = <String, int>{};
    for (var i = 0; i < maxCols; i++) {
      final raw = i < firstRow.length ? firstRow[i].trim() : '';
      final base = raw.isEmpty ? 'col_${i + 1}' : raw;
      final count = (seenCounts[base] ?? 0) + 1;
      seenCounts[base] = count;
      headers.add(count == 1 ? base : '${base}_$count');
    }
    return _ParsedTable(
      name: name,
      rows: rows,
      headers: headers,
      dataRows: rows.length > 1 ? rows.sublist(1) : const <_TableRow>[],
      columnCount: maxCols,
    );
  }

  final String name;
  final List<_TableRow> rows;
  final List<String> headers;
  final List<_TableRow> dataRows;
  final int columnCount;

  int get dataRowCount => dataRows.length;
}
