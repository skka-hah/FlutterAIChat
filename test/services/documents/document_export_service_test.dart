import 'dart:convert';
import 'dart:io';

import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/services/attachments/document_input.dart';
import 'package:ai_chat/services/documents/document_export_result_formatter.dart';
import 'package:ai_chat/services/documents/document_export_service.dart';
import 'package:ai_chat/services/documents/document_inspection_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_path_policy.dart';
import 'package:ai_chat/services/file_tools/file_tool_root_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  group('DocumentExportService XLSX', () {
    test(
        'exports multi-sheet XLSX that round-trips via DocumentInput and DocumentInspectionService',
        () async {
      final root = await Directory.systemTemp.createTemp('doc-export-xlsx-');
      addTearDown(() => root.delete(recursive: true));
      final rootService = FileToolRootService(rootDirectory: root);
      final pathPolicy = FileToolPathPolicy(rootService: rootService);
      final exporter = DocumentExportService(
        rootService: rootService,
        pathPolicy: pathPolicy,
      );

      final result = await exporter.export(
        format: DocumentExportFormat.xlsx,
        fileName: 'Q1 Sales & Report',
        workspaceFileRoot: '/workspaces/.default',
        sheets: const [
          ExportSheetData(
            name: 'Revenue:2026/Q1',
            headers: ['Region', 'Amount', 'Verified', 'Notes'],
            rows: [
              ['North & East', 120.5, true, '  padded <ok> & "quoted" \x00 '],
              ['华东区', 200, false, '中文内容'],
              ['North & East', 79.5, true, null],
            ],
          ),
          ExportSheetData(
            name: 'Summary',
            headers: ['Metric', 'Value'],
            rows: [
              ['Total', 400],
            ],
          ),
        ],
      );

      expect(result.isSuccess, isTrue);
      expect(result.format, 'xlsx');
      expect(result.sheetCount, 2);
      expect(result.rowCount, 4);
      expect(result.filePath, startsWith('/workspaces/.default/exports/'));
      expect(result.filePath, endsWith('.xlsx'));
      expect(result.filePath, isNot(contains(root.path)));

      final exportedFile = File(
        p.join(root.path, result.filePath!.substring(1)),
      );
      expect(await exportedFile.exists(), isTrue);
      final bytes = await exportedFile.readAsBytes();
      expect(bytes.length, result.byteSize);

      // Round-trip 1: DocumentInput.decode
      final attachment = DocumentInput.decode({
        'name': result.fileName!,
        'bytes': bytes,
      });
      expect(attachment.documentText, contains('North & East'));
      expect(attachment.documentText, contains('华东区'));
      expect(attachment.documentText, contains('TRUE'));
      expect(attachment.documentText, contains('FALSE'));
      expect(attachment.documentText, contains('400'));

      // Round-trip 2: DocumentInspectionService outline, read, and query_table
      final inspector = DocumentInspectionService(
        rootService: rootService,
        pathPolicy: pathPolicy,
      );
      final outline = await inspector.inspect(
        filePath: result.filePath!,
        action: DocumentInspectionAction.outline,
      );
      expect(outline.isSuccess, isTrue);
      final sheets = outline.payload['sheets'] as List;
      expect(sheets, hasLength(2));
      expect(sheets[0]['name'], 'Revenue_2026_Q1');
      expect(sheets[0]['headers'], ['Region', 'Amount', 'Verified', 'Notes']);
      expect(sheets[1]['name'], 'Summary');

      final query = await inspector.inspect(
        filePath: result.filePath!,
        action: DocumentInspectionAction.queryTable,
        sheet: 'Revenue_2026_Q1',
        filterColumn: 'Region',
        filterEquals: 'North & East',
        aggregateColumn: 'Amount',
      );
      expect(query.isSuccess, isTrue);
      expect(query.payload['matchedRowCount'], 2);
      final agg = query.payload['aggregation'] as Map<String, dynamic>;
      expect(agg['sum'], 200);
      expect(agg['avg'], 100);
      expect(agg['min'], 79.5);
      expect(agg['max'], 120.5);
    });

    test('handles columns beyond Z and deduplicates long sheet names', () {
      expect(DocumentExportService.columnIndexToLetters(0), 'A');
      expect(DocumentExportService.columnIndexToLetters(25), 'Z');
      expect(DocumentExportService.columnIndexToLetters(26), 'AA');
      expect(DocumentExportService.columnIndexToLetters(27), 'AB');

      final headers = [for (var i = 0; i < 30; i++) 'Col$i'];
      final row = [for (var i = 0; i < 30; i++) i];
      final bytes = DocumentExportService.buildXlsxBytes([
        ExportSheetData(
          name: 'A_Very_Long_Sheet_Name_Exceeding_Thirty_One_Characters',
          headers: headers,
          rows: [row],
        ),
        const ExportSheetData(
          name: 'A_Very_Long_Sheet_Name_Exceeding_Thirty_One_Characters',
          headers: ['K'],
          rows: [
            ['V'],
          ],
        ),
      ]);
      final attachment = DocumentInput.decode({
        'name': 'wide.xlsx',
        'bytes': bytes,
      });
      expect(attachment.documentText, contains('AD1=Col29'));
      expect(attachment.documentText, contains('AD2=29'));
    });
  });

  group('DocumentExportService CSV', () {
    test('encodes RFC 4180 CSV with default UTF-8 BOM and round-trips',
        () async {
      final root = await Directory.systemTemp.createTemp('doc-export-csv-');
      addTearDown(() => root.delete(recursive: true));
      final rootService = FileToolRootService(rootDirectory: root);
      final pathPolicy = FileToolPathPolicy(rootService: rootService);
      final exporter = DocumentExportService(
        rootService: rootService,
        pathPolicy: pathPolicy,
      );

      final result = await exporter.export(
        format: DocumentExportFormat.csv,
        fileName: 'customers.csv',
        workspaceFileRoot: '/workspaces/ws-1',
        headers: const ['Name', 'Comment', 'Score'],
        rows: const [
          ['Alice, Bob', 'Said "hello"\nNext line', 95.5],
          ['张三', '普通文本', 88],
        ],
      );

      expect(result.isSuccess, isTrue);
      expect(result.filePath, '/workspaces/ws-1/exports/customers.csv');
      final file = File(p.join(root.path, result.filePath!.substring(1)));
      final bytes = await file.readAsBytes();
      // UTF-8 BOM present by default.
      expect(bytes.sublist(0, 3), [0xEF, 0xBB, 0xBF]);
      final text = utf8.decode(bytes.sublist(3));
      expect(
        text,
        'Name,Comment,Score\r\n'
        '"Alice, Bob","Said ""hello""\nNext line",95.5\r\n'
        '张三,普通文本,88\r\n',
      );

      // Round-trip through DocumentInspectionService.
      final inspector = DocumentInspectionService(
        rootService: rootService,
        pathPolicy: pathPolicy,
      );
      final query = await inspector.inspect(
        filePath: result.filePath!,
        action: DocumentInspectionAction.queryTable,
        aggregateColumn: 'Score',
      );
      expect(query.isSuccess, isTrue);
      expect(query.payload['matchedRowCount'], 2);
      expect((query.payload['aggregation'] as Map)['sum'], 183.5);
    });

    test('omits UTF-8 BOM when includeBom is false', () {
      final bytes = DocumentExportService.buildCsvBytes(
        headers: const ['A', 'B'],
        rows: const [
          [1, 2],
        ],
        includeBom: false,
      );
      expect(bytes.sublist(0, 3), isNot([0xEF, 0xBB, 0xBF]));
      expect(utf8.decode(bytes), 'A,B\r\n1,2\r\n');
    });
  });

  group('DocumentExportService HTML report', () {
    test('generates print-ready HTML5 and escapes all untrusted text',
        () async {
      final root = await Directory.systemTemp.createTemp('doc-export-html-');
      addTearDown(() => root.delete(recursive: true));
      final rootService = FileToolRootService(rootDirectory: root);
      final pathPolicy = FileToolPathPolicy(rootService: rootService);
      final exporter = DocumentExportService(
        rootService: rootService,
        pathPolicy: pathPolicy,
      );

      final result = await exporter.export(
        format: DocumentExportFormat.html,
        fileName: 'security_report',
        workspaceFileRoot: '/workspaces/.default',
        title: 'Audit <script>alert(1)</script>',
        summary: 'Key finding: <img src=x onerror=alert(2)> & more',
        sections: const [
          ExportReportSection(
            heading: 'Findings <b>raw</b>',
            callout: 'Alert: <script>evil()</script>',
            paragraphs: ['Paragraph with <a href="javascript:x">link</a>'],
            table: ExportReportTable(
              headers: ['Item <tag>', 'Value'],
              rows: [
                ['<script>bad</script>', 42],
              ],
            ),
          ),
        ],
      );

      expect(result.isSuccess, isTrue);
      expect(result.filePath, '/workspaces/.default/exports/security_report.html');
      expect(result.sectionCount, 1);
      expect(result.rowCount, 1);

      final html = await File(
        p.join(root.path, result.filePath!.substring(1)),
      ).readAsString();
      expect(html, startsWith('<!DOCTYPE html>'));
      expect(html, contains('@media print'));
      expect(html, isNot(contains('<script>')));
      expect(html, isNot(contains('<img ')));
      expect(html, contains('&lt;script&gt;alert(1)&lt;&#47;script&gt;'));
      expect(html, contains('&lt;img src=x onerror=alert(2)&gt; &amp; more'));
    });
  });

  group('DocumentExportService sandbox safety & ceilings', () {
    test('auto-suffixes colliding filenames without clobbering existing files',
        () async {
      final root = await Directory.systemTemp.createTemp('doc-export-dup-');
      addTearDown(() => root.delete(recursive: true));
      final rootService = FileToolRootService(rootDirectory: root);
      final pathPolicy = FileToolPathPolicy(rootService: rootService);
      final exporter = DocumentExportService(
        rootService: rootService,
        pathPolicy: pathPolicy,
      );

      final first = await exporter.export(
        format: DocumentExportFormat.csv,
        fileName: 'budget',
        workspaceFileRoot: '/workspaces/.default',
        headers: const ['A'],
        rows: const [
          ['first'],
        ],
      );
      final second = await exporter.export(
        format: DocumentExportFormat.csv,
        fileName: 'budget.csv',
        workspaceFileRoot: '/workspaces/.default',
        headers: const ['A'],
        rows: const [
          ['second'],
        ],
      );
      final third = await exporter.export(
        format: DocumentExportFormat.csv,
        fileName: 'budget',
        workspaceFileRoot: '/workspaces/.default',
        headers: const ['A'],
        rows: const [
          ['third'],
        ],
      );

      expect(first.filePath, '/workspaces/.default/exports/budget.csv');
      expect(second.filePath, '/workspaces/.default/exports/budget_2.csv');
      expect(third.filePath, '/workspaces/.default/exports/budget_3.csv');

      final firstContent = await File(
        p.join(root.path, first.filePath!.substring(1)),
      ).readAsString();
      expect(firstContent, contains('first'));
    });

    test('rejects symlinked exports directory and invalid workspace roots',
        () async {
      final root = await Directory.systemTemp.createTemp('doc-export-sym-');
      final outside = await Directory.systemTemp.createTemp('doc-export-out-');
      addTearDown(() => root.delete(recursive: true));
      addTearDown(() => outside.delete(recursive: true));

      final wsDir = Directory(p.join(root.path, 'workspaces', '.default'));
      await wsDir.create(recursive: true);
      await Link(p.join(wsDir.path, 'exports')).create(outside.path);

      final rootService = FileToolRootService(rootDirectory: root);
      final pathPolicy = FileToolPathPolicy(rootService: rootService);
      final exporter = DocumentExportService(
        rootService: rootService,
        pathPolicy: pathPolicy,
      );

      final symResult = await exporter.export(
        format: DocumentExportFormat.csv,
        fileName: 'leak',
        workspaceFileRoot: '/workspaces/.default',
        headers: const ['A'],
        rows: const [
          [1],
        ],
      );
      expect(symResult.isSuccess, isFalse);
      expect(symResult.errorCode, 'path_outside_sandbox');

      final badRoot = await exporter.export(
        format: DocumentExportFormat.csv,
        fileName: 'leak',
        workspaceFileRoot: '/skills/installed/demo',
        headers: const ['A'],
        rows: const [
          [1],
        ],
      );
      expect(badRoot.isSuccess, isFalse);
      expect(badRoot.errorCode, 'invalid_workspace_root');
    });

    test('enforces sheet, row, column, and byte-size ceilings', () async {
      final root = await Directory.systemTemp.createTemp('doc-export-cap-');
      addTearDown(() => root.delete(recursive: true));
      final rootService = FileToolRootService(rootDirectory: root);
      final pathPolicy = FileToolPathPolicy(rootService: rootService);
      final exporter = DocumentExportService(
        rootService: rootService,
        pathPolicy: pathPolicy,
        maxOutputBytesOverride: 64,
      );

      final tooManySheets = await exporter.export(
        format: DocumentExportFormat.xlsx,
        fileName: 'many',
        workspaceFileRoot: '/workspaces/.default',
        sheets: [
          for (var i = 0; i < DocumentExportService.maxSheets + 1; i++)
            ExportSheetData(name: 'S$i', headers: const ['A']),
        ],
      );
      expect(tooManySheets.errorCode, 'too_many_sheets');

      final tooManyCols = await exporter.export(
        format: DocumentExportFormat.csv,
        fileName: 'wide',
        workspaceFileRoot: '/workspaces/.default',
        headers: [
          for (var i = 0; i < DocumentExportService.maxColumns + 1; i++) 'C$i',
        ],
      );
      expect(tooManyCols.errorCode, 'too_many_columns');

      final tooLarge = await exporter.export(
        format: DocumentExportFormat.csv,
        fileName: 'big',
        workspaceFileRoot: '/workspaces/.default',
        headers: const ['Data'],
        rows: [
          ['x' * 200],
        ],
      );
      expect(tooLarge.errorCode, 'export_too_large');
    });
  });

  group('DocumentExportResultFormatter', () {
    test('projects bounded agent-visible metadata without host paths', () {
      const toolResult = ToolResult(
        toolName: 'export_document',
        status: ToolExecutionStatus.success,
        summary: '已导出文档',
        data: {
          'filePath': '/workspaces/.default/exports/report.xlsx',
          'format': 'xlsx',
          'byteSize': 4096,
          'sheetCount': 2,
          'rowCount': 15,
        },
      );

      final projected = DocumentExportResultFormatter.projectResult(toolResult);
      expect(projected, isNotNull);
      expect(projected, contains('/workspaces/.default/exports/report.xlsx'));
      expect(projected, contains('format: xlsx'));
      expect(projected, contains('4.0 KiB'));
      expect(projected, contains('sheets: 2'));
      expect(projected, contains('rows: 15'));
      expect(projected, contains('conversation files'));
    });
  });
}
