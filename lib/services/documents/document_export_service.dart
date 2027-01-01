import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

import '../file_tools/file_tool_path_policy.dart';
import '../file_tools/file_tool_root_service.dart';
import '../file_tools/file_tool_write_service.dart';

/// Supported pure-Dart export document formats.
enum DocumentExportFormat {
  xlsx(
    wireName: 'xlsx',
    extension: 'xlsx',
    mimeType:
        'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  ),
  csv(
    wireName: 'csv',
    extension: 'csv',
    mimeType: 'text/csv',
  ),
  html(
    wireName: 'html',
    extension: 'html',
    mimeType: 'text/html',
  );

  const DocumentExportFormat({
    required this.wireName,
    required this.extension,
    required this.mimeType,
  });

  final String wireName;
  final String extension;
  final String mimeType;

  static DocumentExportFormat? tryParse(String? raw) {
    final normalized = raw?.trim().toLowerCase();
    return switch (normalized) {
      'xlsx' => DocumentExportFormat.xlsx,
      'csv' => DocumentExportFormat.csv,
      'html' => DocumentExportFormat.html,
      _ => null,
    };
  }
}

/// Worksheet input for XLSX export.
class ExportSheetData {
  const ExportSheetData({
    required this.name,
    this.headers = const <String>[],
    this.rows = const <List<Object?>>[],
  });

  final String name;
  final List<String> headers;
  final List<List<Object?>> rows;
}

/// Tabular data embedded inside an HTML report section.
class ExportReportTable {
  const ExportReportTable({
    this.headers = const <String>[],
    this.rows = const <List<Object?>>[],
  });

  final List<String> headers;
  final List<List<Object?>> rows;
}

/// One structured section inside a printable HTML report.
class ExportReportSection {
  const ExportReportSection({
    required this.heading,
    this.paragraphs = const <String>[],
    this.table,
    this.callout,
  });

  final String heading;
  final List<String> paragraphs;
  final ExportReportTable? table;
  final String? callout;
}

/// Outcome of exporting a generated office or report document into the sandbox.
class DocumentExportResult {
  const DocumentExportResult._({
    required this.isSuccess,
    this.filePath,
    this.fileName,
    this.format,
    this.mimeType,
    this.byteSize,
    this.sheetCount,
    this.rowCount,
    this.sectionCount,
    this.errorCode,
    this.errorMessage,
  });

  factory DocumentExportResult.success({
    required String filePath,
    required String fileName,
    required String format,
    required String mimeType,
    required int byteSize,
    int? sheetCount,
    int? rowCount,
    int? sectionCount,
  }) =>
      DocumentExportResult._(
        isSuccess: true,
        filePath: filePath,
        fileName: fileName,
        format: format,
        mimeType: mimeType,
        byteSize: byteSize,
        sheetCount: sheetCount,
        rowCount: rowCount,
        sectionCount: sectionCount,
      );

  factory DocumentExportResult.failure({
    required String errorCode,
    required String errorMessage,
    String? format,
  }) =>
      DocumentExportResult._(
        isSuccess: false,
        format: format,
        errorCode: errorCode,
        errorMessage: errorMessage,
      );

  final bool isSuccess;

  /// Agent-visible path inside the workspace sandbox (never a host path).
  final String? filePath;
  final String? fileName;
  final String? format;
  final String? mimeType;
  final int? byteSize;
  final int? sheetCount;
  final int? rowCount;
  final int? sectionCount;
  final String? errorCode;
  final String? errorMessage;
}

/// Pure-Dart office and printable report exporter backed by workspace sandbox
/// storage. Uses only bundled `archive`, `xml`, and `path` packages.
class DocumentExportService {
  static const int maxSheets = 10;
  static const int maxRowsPerSheet = 10000;
  static const int maxColumns = 100;
  static const int maxSections = 100;
  static const int maxOutputBytes = 8 * 1024 * 1024;
  static const int _maxBaseFileNameLength = 80;
  static const int _maxCollisionAttempts = 1000;

  static const String _ooxmlMainNs =
      'http://schemas.openxmlformats.org/spreadsheetml/2006/main';
  static const String _ooxmlRelNs =
      'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
  static const String _packageRelNs =
      'http://schemas.openxmlformats.org/package/2006/relationships';
  static const String _contentTypesNs =
      'http://schemas.openxmlformats.org/package/2006/content-types';

  static final RegExp _invalidXmlControlChars =
      RegExp(r'[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]');
  static final RegExp _invalidSheetNameChars = RegExp(r'[:\\/?*\[\]]');
  static final RegExp _invalidFileNameChars = RegExp(r'[<>:"/\\|?*\x00-\x1F\x7F]');
  static const HtmlEscape _htmlEscape = HtmlEscape();

  DocumentExportService({
    required FileToolRootService rootService,
    required FileToolPathPolicy pathPolicy,
    int? maxOutputBytesOverride,
  })  : _rootService = rootService,
        _pathPolicy = pathPolicy,
        _maxOutputBytes = maxOutputBytesOverride ?? maxOutputBytes;

  final FileToolRootService _rootService;
  final FileToolPathPolicy _pathPolicy;
  final int _maxOutputBytes;

  /// Generates a spec-compliant OOXML `.xlsx` archive with inline strings,
  /// numeric values, and booleans that round-trips cleanly through
  /// `DocumentInput.decode` and `DocumentInspectionService`.
  static Uint8List buildXlsxBytes(List<ExportSheetData> sheets) {
    if (sheets.isEmpty) {
      throw ArgumentError('sheets must not be empty');
    }
    final sanitizedNames = _sanitizeSheetNames(sheets);
    final archive = Archive();

    archive.addFile(
      ArchiveFile.string(
        '[Content_Types].xml',
        _buildContentTypesXml(sheets.length),
      ),
    );
    archive.addFile(
      ArchiveFile.string(
        '_rels/.rels',
        _buildRootRelsXml(),
      ),
    );
    archive.addFile(
      ArchiveFile.string(
        'xl/workbook.xml',
        _buildWorkbookXml(sanitizedNames),
      ),
    );
    archive.addFile(
      ArchiveFile.string(
        'xl/_rels/workbook.xml.rels',
        _buildWorkbookRelsXml(sheets.length),
      ),
    );

    for (var i = 0; i < sheets.length; i++) {
      archive.addFile(
        ArchiveFile.string(
          'xl/worksheets/sheet${i + 1}.xml',
          _buildWorksheetXml(sheets[i]),
        ),
      );
    }

    return Uint8List.fromList(ZipEncoder().encode(archive));
  }

  /// Generates an RFC 4180 compliant CSV payload with optional UTF-8 BOM
  /// (enabled by default so Excel opens UTF-8 CJK cleanly).
  static Uint8List buildCsvBytes({
    List<String> headers = const <String>[],
    List<List<Object?>> rows = const <List<Object?>>[],
    bool includeBom = true,
  }) {
    final buffer = StringBuffer();
    if (headers.isNotEmpty) {
      buffer.write(_encodeCsvRow(headers));
      buffer.write('\r\n');
    }
    for (final row in rows) {
      buffer.write(_encodeCsvRow(row));
      buffer.write('\r\n');
    }
    final encoded = utf8.encode(buffer.toString());
    if (!includeBom) {
      return Uint8List.fromList(encoded);
    }
    final output = Uint8List(3 + encoded.length);
    output[0] = 0xEF;
    output[1] = 0xBB;
    output[2] = 0xBF;
    output.setRange(3, output.length, encoded);
    return output;
  }

  /// Generates a clean, self-contained, responsive print-ready HTML5 report
  /// with full HTML entity escaping of all user and model text.
  static Uint8List buildHtmlBytes({
    required String title,
    required List<ExportReportSection> sections,
    String? summary,
  }) {
    final safeTitle = _escapeHtml(title.trim().isEmpty ? 'Report' : title.trim());
    final buffer = StringBuffer()
      ..writeln('<!DOCTYPE html>')
      ..writeln('<html lang="en">')
      ..writeln('<head>')
      ..writeln('  <meta charset="utf-8">')
      ..writeln(
          '  <meta name="viewport" content="width=device-width, initial-scale=1">')
      ..writeln('  <title>$safeTitle</title>')
      ..writeln('  <style>')
      ..writeln(_htmlStyles)
      ..writeln('  </style>')
      ..writeln('</head>')
      ..writeln('<body>')
      ..writeln('  <main class="report">')
      ..writeln('    <header class="report-header">')
      ..writeln('      <h1>$safeTitle</h1>')
      ..writeln('    </header>');

    final trimmedSummary = summary?.trim();
    if (trimmedSummary != null && trimmedSummary.isNotEmpty) {
      buffer
        ..writeln('    <aside class="callout summary-callout">')
        ..writeln('      <p>${_escapeHtml(trimmedSummary)}</p>')
        ..writeln('    </aside>');
    }

    for (final section in sections) {
      buffer.writeln('    <section class="report-section">');
      final heading = section.heading.trim();
      if (heading.isNotEmpty) {
        buffer.writeln('      <h2>${_escapeHtml(heading)}</h2>');
      }
      final callout = section.callout?.trim();
      if (callout != null && callout.isNotEmpty) {
        buffer
          ..writeln('      <aside class="callout">')
          ..writeln('        <p>${_escapeHtml(callout)}</p>')
          ..writeln('      </aside>');
      }
      for (final paragraph in section.paragraphs) {
        final trimmed = paragraph.trim();
        if (trimmed.isEmpty) continue;
        buffer.writeln('      <p>${_escapeHtml(trimmed)}</p>');
      }
      final table = section.table;
      if (table != null &&
          (table.headers.isNotEmpty || table.rows.isNotEmpty)) {
        buffer.writeln('      <div class="table-wrap">');
        buffer.writeln('        <table>');
        if (table.headers.isNotEmpty) {
          buffer.writeln('          <thead>');
          buffer.writeln('            <tr>');
          for (final header in table.headers) {
            buffer.writeln('              <th>${_escapeHtml(header)}</th>');
          }
          buffer.writeln('            </tr>');
          buffer.writeln('          </thead>');
        }
        if (table.rows.isNotEmpty) {
          buffer.writeln('          <tbody>');
          for (final row in table.rows) {
            buffer.writeln('            <tr>');
            for (final cell in row) {
              buffer.writeln(
                  '              <td>${_escapeHtml(_stringifyCell(cell))}</td>');
            }
            buffer.writeln('            </tr>');
          }
          buffer.writeln('          </tbody>');
        }
        buffer.writeln('        </table>');
        buffer.writeln('      </div>');
      }
      buffer.writeln('    </section>');
    }

    buffer
      ..writeln('  </main>')
      ..writeln('</body>')
      ..writeln('</html>');

    return Uint8List.fromList(utf8.encode(buffer.toString()));
  }

  /// Validates, encodes, and safely persists an exported document under
  /// `<workspaceFileRoot>/exports/<sanitizedFileName>` without clobbering
  /// existing files.
  Future<DocumentExportResult> export({
    required DocumentExportFormat format,
    required String fileName,
    required String workspaceFileRoot,
    String? title,
    String? summary,
    List<ExportSheetData> sheets = const <ExportSheetData>[],
    List<String> headers = const <String>[],
    List<List<Object?>> rows = const <List<Object?>>[],
    List<ExportReportSection> sections = const <ExportReportSection>[],
    bool includeBom = true,
  }) async {
    final normalizedRoot = _normalizeWorkspaceRoot(workspaceFileRoot);
    if (normalizedRoot == null) {
      return DocumentExportResult.failure(
        errorCode: 'invalid_workspace_root',
        errorMessage: 'Export workspace root must be inside /workspaces.',
        format: format.wireName,
      );
    }

    final exportsDirResolution = _pathPolicy.normalizeWritablePath(
      '$normalizedRoot/exports',
      cwd: '/',
    );
    if (!exportsDirResolution.isValid ||
        exportsDirResolution.agentPath == null ||
        exportsDirResolution.relativePath == null) {
      return DocumentExportResult.failure(
        errorCode: exportsDirResolution.errorCode ?? 'invalid_export_path',
        errorMessage: 'Unable to resolve writable workspace exports directory.',
        format: format.wireName,
      );
    }

    final Uint8List bytes;
    int? sheetCount;
    int? rowCount;
    int? sectionCount;

    switch (format) {
      case DocumentExportFormat.xlsx:
        final effectiveSheets = sheets.isNotEmpty
            ? sheets
            : (headers.isNotEmpty || rows.isNotEmpty)
                ? <ExportSheetData>[
                    ExportSheetData(
                      name: (title?.trim().isNotEmpty ?? false)
                          ? title!.trim()
                          : 'Sheet1',
                      headers: headers,
                      rows: rows,
                    ),
                  ]
                : const <ExportSheetData>[];
        final validationError = _validateSheets(effectiveSheets);
        if (validationError != null) {
          return validationError;
        }
        bytes = buildXlsxBytes(effectiveSheets);
        sheetCount = effectiveSheets.length;
        rowCount = effectiveSheets.fold<int>(
          0,
          (sum, sheet) => sum + sheet.rows.length,
        );

      case DocumentExportFormat.csv:
        final effectiveHeaders = headers.isNotEmpty
            ? headers
            : (sheets.isNotEmpty ? sheets.first.headers : const <String>[]);
        final effectiveRows = rows.isNotEmpty
            ? rows
            : (sheets.isNotEmpty ? sheets.first.rows : const <List<Object?>>[]);
        final validationError = _validateTabularData(
          headers: effectiveHeaders,
          rows: effectiveRows,
          format: format.wireName,
        );
        if (validationError != null) {
          return validationError;
        }
        bytes = buildCsvBytes(
          headers: effectiveHeaders,
          rows: effectiveRows,
          includeBom: includeBom,
        );
        sheetCount = 1;
        rowCount = effectiveRows.length;

      case DocumentExportFormat.html:
        final effectiveSections = sections.isNotEmpty
            ? sections
            : (headers.isNotEmpty || rows.isNotEmpty)
                ? <ExportReportSection>[
                    ExportReportSection(
                      heading: (title?.trim().isNotEmpty ?? false)
                          ? title!.trim()
                          : 'Data',
                      table: ExportReportTable(headers: headers, rows: rows),
                    ),
                  ]
                : const <ExportReportSection>[];
        final validationError = _validateHtmlSections(
          sections: effectiveSections,
          summary: summary,
        );
        if (validationError != null) {
          return validationError;
        }
        final resolvedTitle = (title?.trim().isNotEmpty ?? false)
            ? title!.trim()
            : _baseNameFromRaw(fileName, format);
        bytes = buildHtmlBytes(
          title: resolvedTitle,
          sections: effectiveSections,
          summary: summary,
        );
        sectionCount = effectiveSections.length;
        rowCount = effectiveSections.fold<int>(
          0,
          (sum, section) => sum + (section.table?.rows.length ?? 0),
        );
    }

    if (bytes.length > _maxOutputBytes) {
      return DocumentExportResult.failure(
        errorCode: 'export_too_large',
        errorMessage:
            'Exported document exceeds the ${(_maxOutputBytes / (1024 * 1024)).toStringAsFixed(0)} MiB limit.',
        format: format.wireName,
      );
    }

    final baseName = _baseNameFromRaw(fileName, format);
    final exportsHostDir =
        _rootService.resolveDirectory(exportsDirResolution.relativePath!);

    return FileToolWriteService.withHostFileLock(
      exportsHostDir.path,
      () async {
        final verifiedDir = await _prepareVerifiedExportsDirectory(
          relativeDirPath: exportsDirResolution.relativePath!,
        );
        if (verifiedDir == null) {
          return DocumentExportResult.failure(
            errorCode: 'path_outside_sandbox',
            errorMessage:
                'Workspace exports directory could not be verified inside sandbox.',
            format: format.wireName,
          );
        }

        for (var suffix = 1; suffix <= _maxCollisionAttempts; suffix++) {
          final candidateName = suffix == 1
              ? '$baseName.${format.extension}'
              : '${baseName}_$suffix.${format.extension}';
          final candidateAgentPath =
              '${exportsDirResolution.agentPath}/$candidateName';
          final candidateResolution = _pathPolicy.normalizeWritablePath(
            candidateAgentPath,
            cwd: '/',
          );
          if (!candidateResolution.isValid ||
              candidateResolution.relativePath == null ||
              candidateResolution.agentPath == null) {
            return DocumentExportResult.failure(
              errorCode: 'invalid_file_name',
              errorMessage: 'Export target file name is invalid.',
              format: format.wireName,
            );
          }

          final targetFile =
              _rootService.resolveFile(candidateResolution.relativePath!);
          final existingType =
              await FileSystemEntity.type(targetFile.path, followLinks: false);
          if (existingType != FileSystemEntityType.notFound) {
            continue;
          }

          try {
            await targetFile.create(exclusive: true);
          } on PathExistsException {
            continue;
          } on FileSystemException {
            return DocumentExportResult.failure(
              errorCode: 'export_write_failed',
              errorMessage: 'Failed to create exported document file.',
              format: format.wireName,
            );
          }

          try {
            final canonicalRoot =
                await _rootService.rootDirectory.resolveSymbolicLinks();
            final canonicalTarget = await targetFile.resolveSymbolicLinks();
            if (!p.isWithin(canonicalRoot, canonicalTarget)) {
              await _deleteQuietly(targetFile);
              return DocumentExportResult.failure(
                errorCode: 'path_outside_sandbox',
                errorMessage: 'Export target escaped the workspace sandbox.',
                format: format.wireName,
              );
            }
            await targetFile.writeAsBytes(bytes, flush: true);
            return DocumentExportResult.success(
              filePath: candidateResolution.agentPath!,
              fileName: candidateName,
              format: format.wireName,
              mimeType: format.mimeType,
              byteSize: bytes.length,
              sheetCount: sheetCount,
              rowCount: rowCount,
              sectionCount: sectionCount,
            );
          } on FileSystemException {
            await _deleteQuietly(targetFile);
            return DocumentExportResult.failure(
              errorCode: 'export_write_failed',
              errorMessage: 'Failed to write exported document bytes.',
              format: format.wireName,
            );
          }
        }

        return DocumentExportResult.failure(
          errorCode: 'export_name_collision',
          errorMessage: 'Too many exported files share the same base name.',
          format: format.wireName,
        );
      },
    );
  }

  DocumentExportResult? _validateSheets(List<ExportSheetData> sheets) {
    if (sheets.isEmpty) {
      return DocumentExportResult.failure(
        errorCode: 'empty_export_data',
        errorMessage: 'XLSX export requires at least one sheet with data.',
        format: DocumentExportFormat.xlsx.wireName,
      );
    }
    if (sheets.length > maxSheets) {
      return DocumentExportResult.failure(
        errorCode: 'too_many_sheets',
        errorMessage: 'XLSX export supports at most $maxSheets sheets.',
        format: DocumentExportFormat.xlsx.wireName,
      );
    }
    var hasAnyData = false;
    for (final sheet in sheets) {
      if (sheet.headers.isNotEmpty || sheet.rows.isNotEmpty) {
        hasAnyData = true;
      }
      if (sheet.rows.length > maxRowsPerSheet) {
        return DocumentExportResult.failure(
          errorCode: 'too_many_rows',
          errorMessage:
              'Each sheet supports at most $maxRowsPerSheet rows.',
          format: DocumentExportFormat.xlsx.wireName,
        );
      }
      if (sheet.headers.length > maxColumns ||
          sheet.rows.any((row) => row.length > maxColumns)) {
        return DocumentExportResult.failure(
          errorCode: 'too_many_columns',
          errorMessage: 'Each sheet supports at most $maxColumns columns.',
          format: DocumentExportFormat.xlsx.wireName,
        );
      }
    }
    if (!hasAnyData) {
      return DocumentExportResult.failure(
        errorCode: 'empty_export_data',
        errorMessage: 'XLSX export requires at least one non-empty sheet.',
        format: DocumentExportFormat.xlsx.wireName,
      );
    }
    return null;
  }

  DocumentExportResult? _validateTabularData({
    required List<String> headers,
    required List<List<Object?>> rows,
    required String format,
  }) {
    if (headers.isEmpty && rows.isEmpty) {
      return DocumentExportResult.failure(
        errorCode: 'empty_export_data',
        errorMessage: 'Export requires non-empty headers or rows.',
        format: format,
      );
    }
    if (rows.length > maxRowsPerSheet) {
      return DocumentExportResult.failure(
        errorCode: 'too_many_rows',
        errorMessage: 'Export supports at most $maxRowsPerSheet rows.',
        format: format,
      );
    }
    if (headers.length > maxColumns ||
        rows.any((row) => row.length > maxColumns)) {
      return DocumentExportResult.failure(
        errorCode: 'too_many_columns',
        errorMessage: 'Export supports at most $maxColumns columns.',
        format: format,
      );
    }
    return null;
  }

  DocumentExportResult? _validateHtmlSections({
    required List<ExportReportSection> sections,
    required String? summary,
  }) {
    final hasSummary = summary != null && summary.trim().isNotEmpty;
    if (sections.isEmpty && !hasSummary) {
      return DocumentExportResult.failure(
        errorCode: 'empty_export_data',
        errorMessage:
            'HTML report export requires at least one section or summary.',
        format: DocumentExportFormat.html.wireName,
      );
    }
    if (sections.length > maxSections) {
      return DocumentExportResult.failure(
        errorCode: 'too_many_sections',
        errorMessage: 'HTML report supports at most $maxSections sections.',
        format: DocumentExportFormat.html.wireName,
      );
    }
    for (final section in sections) {
      final table = section.table;
      if (table == null) continue;
      if (table.rows.length > maxRowsPerSheet) {
        return DocumentExportResult.failure(
          errorCode: 'too_many_rows',
          errorMessage: 'Report tables support at most $maxRowsPerSheet rows.',
          format: DocumentExportFormat.html.wireName,
        );
      }
      if (table.headers.length > maxColumns ||
          table.rows.any((row) => row.length > maxColumns)) {
        return DocumentExportResult.failure(
          errorCode: 'too_many_columns',
          errorMessage: 'Report tables support at most $maxColumns columns.',
          format: DocumentExportFormat.html.wireName,
        );
      }
    }
    return null;
  }

  Future<Directory?> _prepareVerifiedExportsDirectory({
    required String relativeDirPath,
  }) async {
    try {
      await _rootService.ensureReady();
      final canonicalRoot =
          await _rootService.rootDirectory.resolveSymbolicLinks();
      var current = _rootService.rootDirectory;
      final segments = relativeDirPath
          .split('/')
          .where((segment) => segment.isNotEmpty)
          .toList(growable: false);
      for (final segment in segments) {
        current = Directory(p.join(current.path, segment));
        final type =
            await FileSystemEntity.type(current.path, followLinks: false);
        if (type == FileSystemEntityType.notFound) {
          await current.create();
        } else if (type != FileSystemEntityType.directory) {
          return null;
        }
        final canonicalCurrent = await current.resolveSymbolicLinks();
        if (!p.isWithin(canonicalRoot, canonicalCurrent)) {
          return null;
        }
      }
      return current;
    } on FileSystemException {
      return null;
    }
  }

  static Future<void> _deleteQuietly(File file) async {
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } on FileSystemException {
      // Best-effort cleanup for partial write.
    }
  }

  static String? _normalizeWorkspaceRoot(String rawRoot) {
    final cleaned = rawRoot.trim().replaceAll('\\', '/');
    if (cleaned.isEmpty || cleaned.contains('\x00')) return null;
    final parts = cleaned.split('/').where((s) => s.isNotEmpty).toList();
    if (parts.length != 2 || parts[0] != 'workspaces') {
      return null;
    }
    final workspaceId = parts[1];
    if (workspaceId == '.' || workspaceId == '..' || workspaceId.contains('/')) {
      return null;
    }
    return '/workspaces/$workspaceId';
  }

  /// Sanitizes a requested filename into a safe base name without extension.
  static String _baseNameFromRaw(String rawFileName, DocumentExportFormat format) {
    var base = rawFileName.trim().replaceAll('\\', '/');
    if (base.contains('/')) {
      base = base.split('/').last;
    }
    base = base.replaceAll('..', '_').replaceAll(_invalidFileNameChars, '_');
    base = base.replaceAll(RegExp(r'\s+'), '_');

    final expectedSuffix = '.${format.extension}';
    if (base.toLowerCase().endsWith(expectedSuffix)) {
      base = base.substring(0, base.length - expectedSuffix.length);
    }
    // Strip leading dots and underscores/spaces that could produce hidden files.
    base = base.replaceFirst(RegExp(r'^[.\s]+'), '');
    base = base.replaceFirst(RegExp(r'[.\s]+$'), '');
    if (base.isEmpty) {
      return 'export';
    }
    if (base.length > _maxBaseFileNameLength) {
      var end = _maxBaseFileNameLength;
      if ((base.codeUnitAt(end - 1) & 0xFC00) == 0xD800) {
        end--;
      }
      base = base.substring(0, end);
    }
    return base.isEmpty ? 'export' : base;
  }

  static List<String> _sanitizeSheetNames(List<ExportSheetData> sheets) {
    final usedLower = <String>{};
    final result = <String>[];
    for (var i = 0; i < sheets.length; i++) {
      var name = _stripInvalidXmlChars(sheets[i].name)
          .replaceAll(_invalidSheetNameChars, '_')
          .trim();
      if (name.isEmpty) {
        name = 'Sheet${i + 1}';
      }
      name = _truncateRunes(name, 31);
      var candidate = name;
      var suffix = 2;
      while (!usedLower.add(candidate.toLowerCase())) {
        final tag = '_$suffix';
        candidate = '${_truncateRunes(name, 31 - tag.length)}$tag';
        suffix++;
      }
      result.add(candidate);
    }
    return result;
  }

  static String _buildContentTypesXml(int sheetCount) {
    final builder = XmlBuilder();
    builder.processing('xml', 'version="1.0" encoding="UTF-8" standalone="yes"');
    builder.element('Types', namespaces: {_contentTypesNs: null}, nest: () {
      builder.element('Default', attributes: {
        'Extension': 'rels',
        'ContentType':
            'application/vnd.openxmlformats-package.relationships+xml',
      });
      builder.element('Default', attributes: {
        'Extension': 'xml',
        'ContentType': 'application/xml',
      });
      builder.element('Override', attributes: {
        'PartName': '/xl/workbook.xml',
        'ContentType':
            'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml',
      });
      for (var i = 1; i <= sheetCount; i++) {
        builder.element('Override', attributes: {
          'PartName': '/xl/worksheets/sheet$i.xml',
          'ContentType':
              'application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml',
        });
      }
    });
    return builder.buildDocument().toXmlString();
  }

  static String _buildRootRelsXml() {
    final builder = XmlBuilder();
    builder.processing('xml', 'version="1.0" encoding="UTF-8" standalone="yes"');
    builder.element('Relationships', namespaces: {_packageRelNs: null},
        nest: () {
      builder.element('Relationship', attributes: {
        'Id': 'rId1',
        'Type': '$_ooxmlRelNs/officeDocument',
        'Target': 'xl/workbook.xml',
      });
    });
    return builder.buildDocument().toXmlString();
  }

  static String _buildWorkbookXml(List<String> sheetNames) {
    final builder = XmlBuilder();
    builder.processing('xml', 'version="1.0" encoding="UTF-8" standalone="yes"');
    builder.element(
      'workbook',
      namespaces: {
        _ooxmlMainNs: null,
        _ooxmlRelNs: 'r',
      },
      nest: () {
        builder.element('sheets', nest: () {
          for (var i = 0; i < sheetNames.length; i++) {
            builder.element('sheet', attributes: {
              'name': sheetNames[i],
              'sheetId': '${i + 1}',
              'r:id': 'rId${i + 1}',
            });
          }
        });
      },
    );
    return builder.buildDocument().toXmlString();
  }

  static String _buildWorkbookRelsXml(int sheetCount) {
    final builder = XmlBuilder();
    builder.processing('xml', 'version="1.0" encoding="UTF-8" standalone="yes"');
    builder.element('Relationships', namespaces: {_packageRelNs: null},
        nest: () {
      for (var i = 1; i <= sheetCount; i++) {
        builder.element('Relationship', attributes: {
          'Id': 'rId$i',
          'Type': '$_ooxmlRelNs/worksheet',
          'Target': 'worksheets/sheet$i.xml',
        });
      }
    });
    return builder.buildDocument().toXmlString();
  }

  static String _buildWorksheetXml(ExportSheetData sheet) {
    final builder = XmlBuilder();
    builder.processing('xml', 'version="1.0" encoding="UTF-8" standalone="yes"');
    builder.element('worksheet', namespaces: {_ooxmlMainNs: null}, nest: () {
      builder.element('sheetData', nest: () {
        var rowNumber = 1;
        if (sheet.headers.isNotEmpty) {
          _writeXmlRow(builder, rowNumber, sheet.headers);
          rowNumber++;
        }
        for (final row in sheet.rows) {
          _writeXmlRow(builder, rowNumber, row);
          rowNumber++;
        }
      });
    });
    return builder.buildDocument().toXmlString();
  }

  static void _writeXmlRow(
    XmlBuilder builder,
    int rowNumber,
    List<Object?> cells,
  ) {
    builder.element('row', attributes: {'r': '$rowNumber'}, nest: () {
      for (var colIndex = 0; colIndex < cells.length; colIndex++) {
        final value = cells[colIndex];
        if (value == null) continue;
        final cellRef = '${columnIndexToLetters(colIndex)}$rowNumber';
        if (value is bool) {
          builder.element('c', attributes: {'r': cellRef, 't': 'b'}, nest: () {
            builder.element('v', nest: value ? '1' : '0');
          });
        } else if (value is num && value.isFinite) {
          builder.element('c', attributes: {'r': cellRef}, nest: () {
            builder.element('v', nest: value.toString());
          });
        } else {
          final text = _stripInvalidXmlChars(value.toString());
          builder.element(
            'c',
            attributes: {'r': cellRef, 't': 'inlineStr'},
            nest: () {
              builder.element('is', nest: () {
                final needsPreserve = text.startsWith(' ') ||
                    text.endsWith(' ') ||
                    text.contains('\n') ||
                    text.contains('\t');
                builder.element(
                  't',
                  attributes:
                      needsPreserve ? const {'xml:space': 'preserve'} : const {},
                  nest: text,
                );
              });
            },
          );
        }
      }
    });
  }

  /// Converts a 0-based column index to Excel column letters (`0 -> A`, `26 -> AA`).
  static String columnIndexToLetters(int index) {
    var current = index + 1;
    final chars = <int>[];
    while (current > 0) {
      final remainder = (current - 1) % 26;
      chars.add(65 + remainder);
      current = (current - 1) ~/ 26;
    }
    return String.fromCharCodes(chars.reversed);
  }

  static String _encodeCsvRow(List<Object?> cells) {
    return cells.map((cell) {
      final text = _stringifyCell(cell);
      final needsQuotes = text.contains(',') ||
          text.contains('"') ||
          text.contains('\n') ||
          text.contains('\r');
      if (!needsQuotes) return text;
      return '"${text.replaceAll('"', '""')}"';
    }).join(',');
  }

  static String _stringifyCell(Object? value) {
    if (value == null) return '';
    if (value is bool) return value ? 'TRUE' : 'FALSE';
    return value.toString();
  }

  static String _stripInvalidXmlChars(String input) {
    final withoutControls = input.replaceAll(_invalidXmlControlChars, '');
    // Remove unpaired UTF-16 surrogates so XML parsers never fail.
    final units = withoutControls.codeUnits;
    var hasUnpaired = false;
    for (var i = 0; i < units.length; i++) {
      final code = units[i];
      if (code >= 0xD800 && code <= 0xDBFF) {
        if (i + 1 < units.length &&
            units[i + 1] >= 0xDC00 &&
            units[i + 1] <= 0xDFFF) {
          i++;
        } else {
          hasUnpaired = true;
          break;
        }
      } else if (code >= 0xDC00 && code <= 0xDFFF) {
        hasUnpaired = true;
        break;
      }
    }
    if (!hasUnpaired) return withoutControls;

    final out = StringBuffer();
    for (var i = 0; i < units.length; i++) {
      final code = units[i];
      if (code >= 0xD800 && code <= 0xDBFF) {
        if (i + 1 < units.length &&
            units[i + 1] >= 0xDC00 &&
            units[i + 1] <= 0xDFFF) {
          out.writeCharCode(code);
          out.writeCharCode(units[i + 1]);
          i++;
        }
      } else if (code < 0xDC00 || code > 0xDFFF) {
        out.writeCharCode(code);
      }
    }
    return out.toString();
  }

  static String _truncateRunes(String text, int maxRunes) {
    if (maxRunes <= 0) return '';
    return String.fromCharCodes(text.runes.take(maxRunes));
  }

  static String _escapeHtml(String input) => _htmlEscape.convert(input);

  static const String _htmlStyles = '''
    :root {
      color-scheme: light;
      --bg: #ffffff;
      --fg: #1f2937;
      --muted: #6b7280;
      --border: #d1d5db;
      --surface: #f9fafb;
      --accent: #2563eb;
      --callout-bg: #eff6ff;
    }
    * { box-sizing: border-box; }
    body {
      margin: 0;
      padding: 24px 16px;
      background: var(--bg);
      color: var(--fg);
      font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, "Noto Sans CJK SC", sans-serif;
      line-height: 1.6;
    }
    .report {
      max-width: 920px;
      margin: 0 auto;
    }
    .report-header {
      border-bottom: 2px solid var(--border);
      padding-bottom: 12px;
      margin-bottom: 20px;
    }
    .report-header h1 {
      margin: 0;
      font-size: 1.75rem;
      line-height: 1.25;
    }
    .report-section {
      margin: 24px 0;
    }
    .report-section h2 {
      margin: 0 0 10px 0;
      font-size: 1.25rem;
      border-left: 3px solid var(--accent);
      padding-left: 10px;
    }
    .report-section p {
      margin: 0 0 10px 0;
    }
    .callout {
      background: var(--callout-bg);
      border-left: 4px solid var(--accent);
      border-radius: 6px;
      padding: 12px 16px;
      margin: 14px 0;
    }
    .callout p { margin: 0; }
    .table-wrap {
      overflow-x: auto;
      margin: 14px 0;
    }
    table {
      width: 100%;
      border-collapse: collapse;
      font-size: 0.92rem;
    }
    th, td {
      border: 1px solid var(--border);
      padding: 8px 10px;
      text-align: left;
      vertical-align: top;
    }
    th {
      background: var(--surface);
      font-weight: 600;
    }
    @media print {
      @page { margin: 16mm; }
      body { padding: 0; background: #ffffff; color: #000000; }
      .report { max-width: none; }
      .report-section, .callout, table { break-inside: avoid; }
      .table-wrap { overflow: visible; }
      th { background: #f3f4f6 !important; -webkit-print-color-adjust: exact; print-color-adjust: exact; }
    }
''';
}
