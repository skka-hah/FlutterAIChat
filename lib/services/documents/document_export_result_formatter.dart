import '../../models/tool/tool_result.dart';
import 'document_export_service.dart';

/// Formats `export_document` results into bounded, planner-ready context text.
///
/// Used both by `ExportDocumentToolHandler` (for `data['content']`) and as the
/// projection hook for `ToolResultContextProjector`.
class DocumentExportResultFormatter {
  static const int maxProjectedRunes = 2000;

  const DocumentExportResultFormatter._();

  /// Formats a live [DocumentExportResult] into bounded context text.
  static String formatResult(DocumentExportResult result) {
    final data = <String, dynamic>{
      if (result.filePath != null) 'filePath': result.filePath,
      if (result.fileName != null) 'fileName': result.fileName,
      if (result.format != null) 'format': result.format,
      if (result.mimeType != null) 'mimeType': result.mimeType,
      if (result.byteSize != null) 'byteSize': result.byteSize,
      if (result.sheetCount != null) 'sheetCount': result.sheetCount,
      if (result.rowCount != null) 'rowCount': result.rowCount,
      if (result.sectionCount != null) 'sectionCount': result.sectionCount,
    };
    return _formatDataMap(data) ?? 'Document export completed.';
  }

  /// Projects a persisted `export_document` [ToolResult] for planner replay.
  static String? projectResult(ToolResult result) {
    final formatted = _formatDataMap(result.data);
    if (formatted != null && formatted.trim().isNotEmpty) {
      return formatted;
    }
    return _cleanSingleLine(result.data['content'], maxProjectedRunes);
  }

  static String? _formatDataMap(Map<String, dynamic> data) {
    final filePath = _cleanSingleLine(data['filePath'], 260);
    final format = _cleanSingleLine(data['format'], 24);
    if (filePath == null && format == null) {
      return null;
    }

    final byteSize =
        data['byteSize'] is num ? (data['byteSize'] as num).toInt() : null;
    final sheetCount =
        data['sheetCount'] is num ? (data['sheetCount'] as num).toInt() : null;
    final rowCount =
        data['rowCount'] is num ? (data['rowCount'] as num).toInt() : null;
    final sectionCount = data['sectionCount'] is num
        ? (data['sectionCount'] as num).toInt()
        : null;

    final metrics = <String>[
      if (format != null) 'format: $format',
      if (byteSize != null) 'size: ${_formatByteSize(byteSize)} ($byteSize bytes)',
      if (sheetCount != null) 'sheets: $sheetCount',
      if (rowCount != null) 'rows: $rowCount',
      if (sectionCount != null) 'sections: $sectionCount',
    ];

    final lines = <String>[
      'Document exported successfully:',
      if (filePath != null) 'filePath: $filePath',
      if (metrics.isNotEmpty) metrics.join(' | '),
      'The exported file is saved in the workspace; the user can open or share it from conversation files.',
    ];

    return _boundedRunes(lines.join('\n'), maxProjectedRunes);
  }

  static String _formatByteSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KiB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MiB';
  }

  static String? _cleanSingleLine(Object? value, int runeLimit) {
    if (value is! String) return null;
    final stripped = value
        .replaceAll(
          RegExp(r'[\u0000-\u001F\u007F-\u009F\u202A-\u202E\u2066-\u2069]'),
          ' ',
        )
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (stripped.isEmpty) return null;
    return _boundedRunes(stripped, runeLimit);
  }

  static String _boundedRunes(String text, int runeLimit) {
    final excerpt = String.fromCharCodes(text.runes.take(runeLimit));
    return excerpt.length == text.length ? text : '$excerpt… [truncated]';
  }
}
