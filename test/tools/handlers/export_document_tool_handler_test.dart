import 'dart:io';

import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/models/workspace/resolved_workspace.dart';
import 'package:ai_chat/services/file_tools/file_tool_budget_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_discovery_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_host_adapters.dart';
import 'package:ai_chat/services/file_tools/file_tool_path_policy.dart';
import 'package:ai_chat/services/file_tools/file_tool_read_formatter.dart';
import 'package:ai_chat/services/file_tools/file_tool_root_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_session_guard.dart';
import 'package:ai_chat/services/prompt/prompt_locale.dart';
import 'package:ai_chat/tools/adapters/tool_host_adapters.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/handlers/export_document_tool_handler.dart';
import 'package:ai_chat/tools/handlers/inspect_document_tool_handler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  group('ExportDocumentToolHandler definition & normalization', () {
    test('declares deferred document tool metadata and localized schema', () {
      final handler = ExportDocumentToolHandler();
      final def = handler.definition;

      expect(def.name, 'export_document');
      expect(def.deferLoading, isTrue);
      expect(def.deferredCategory, 'documents');
      expect(def.isConcurrencySafe, isFalse);
      expect(
        def.supportedPlatforms,
        containsAll(['android', 'ios', 'macos', 'windows', 'linux']),
      );
      expect(
        def.searchKeywords,
        containsAll(['export', 'xlsx', 'excel', 'csv', 'report', 'html', '导出']),
      );

      for (final locale in PromptLocale.values) {
        final schema = def.toPlannerJsonSchema(locale: locale);
        expect(schema['required'], ['format', 'file_name']);
        final props = schema['properties'] as Map<String, dynamic>;
        expect(props['format']['enum'], ['xlsx', 'csv', 'html']);
        expect(props.keys, containsAll(['file_name', 'sheets', 'headers', 'rows', 'sections']));
      }
    });

    test('validates arguments across xlsx, csv, and html formats', () async {
      final handler = ExportDocumentToolHandler();

      final badFormat = await handler.normalizeArguments(
        rawArguments: const {'format': 'docx', 'file_name': 'a'},
        userMessage: 'export',
        history: const <ChatMessage>[],
        now: DateTime(2026),
      );
      expect(badFormat.isValid, isFalse);
      expect(badFormat.errorCode, 'invalid_format');

      final missingName = await handler.normalizeArguments(
        rawArguments: const {'format': 'csv', 'file_name': '  '},
        userMessage: 'export',
        history: const <ChatMessage>[],
        now: DateTime(2026),
      );
      expect(missingName.isValid, isFalse);
      expect(missingName.errorCode, 'invalid_file_name');

      final emptyCsv = await handler.normalizeArguments(
        rawArguments: const {'format': 'csv', 'file_name': 'empty'},
        userMessage: 'export',
        history: const <ChatMessage>[],
        now: DateTime(2026),
      );
      expect(emptyCsv.isValid, isFalse);
      expect(emptyCsv.errorCode, 'empty_export_data');

      final validXlsx = await handler.normalizeArguments(
        rawArguments: const {
          'format': 'XLSX',
          'file_name': 'sales',
          'sheets': [
            {
              'name': 'Q1',
              'headers': ['Item', 'Revenue'],
              'rows': [
                ['Widget', 100],
              ],
            },
          ],
        },
        userMessage: 'export',
        history: const <ChatMessage>[],
        now: DateTime(2026),
      );
      expect(validXlsx.isValid, isTrue);
      expect(validXlsx.normalizedArguments['format'], 'xlsx');

      final validHtml = await handler.normalizeArguments(
        rawArguments: const {
          'format': 'html',
          'file_name': 'summary',
          'title': 'Weekly Report',
          'sections': [
            {
              'heading': 'Highlights',
              'paragraphs': ['Everything is on track.'],
              'table': {
                'headers': ['Metric', 'Status'],
                'rows': [
                  ['Latency', 'OK'],
                ],
              },
            },
          ],
        },
        userMessage: 'export',
        history: const <ChatMessage>[],
        now: DateTime(2026),
      );
      expect(validHtml.isValid, isTrue);
    });
  });

  group('ExportDocumentToolHandler execute', () {
    test('exports xlsx and round-trips through InspectDocumentToolHandler',
        () async {
      final root = await Directory.systemTemp.createTemp('export-handler-');
      addTearDown(() => root.delete(recursive: true));
      final adapters = _buildFileTools(root);
      final handler = ExportDocumentToolHandler();

      final norm = await handler.normalizeArguments(
        rawArguments: const {
          'format': 'xlsx',
          'file_name': 'team_metrics',
          'sheets': [
            {
              'name': 'Metrics',
              'headers': ['Team', 'Score', 'Active'],
              'rows': [
                ['Alpha', 90, true],
                ['Beta', 80, false],
              ],
            },
          ],
        },
        userMessage: 'export metrics',
        history: const <ChatMessage>[],
        now: DateTime(2026),
      );
      expect(norm.isValid, isTrue);

      final result = await handler.execute(
        ToolExecutionContext(
          groupId: 1,
          toolName: ExportDocumentToolHandler.toolName,
          arguments: norm.normalizedArguments,
          history: const <ChatMessage>[],
          now: DateTime(2026),
          cwd: '/workspaces/project-a',
          workspace: const ResolvedWorkspace(
            workspaceId: 'project-a',
            isDefault: false,
            fileRoot: '/workspaces/project-a',
          ),
          hostAdapters: ToolHostAdapters(fileTools: adapters),
        ),
      );

      expect(result.status, ToolExecutionStatus.success);
      expect(
        result.data['filePath'],
        '/workspaces/project-a/exports/team_metrics.xlsx',
      );
      expect(result.data['format'], 'xlsx');
      expect(result.data['sheetCount'], 1);
      expect(result.data['rowCount'], 2);
      expect(result.data['content'], contains('/workspaces/project-a/exports/team_metrics.xlsx'));
      expect(result.data['content'], isNot(contains(root.path)));

      // Inspect the exported file with InspectDocumentToolHandler.
      final inspectHandler = InspectDocumentToolHandler();
      final inspectResult = await inspectHandler.execute(
        ToolExecutionContext(
          groupId: 1,
          toolName: InspectDocumentToolHandler.toolName,
          arguments: {
            'file_path': result.data['filePath'],
            'action': 'query_table',
            'sheet': 'Metrics',
            'aggregate_column': 'Score',
          },
          history: const <ChatMessage>[],
          now: DateTime(2026),
          cwd: '/workspaces/project-a',
          hostAdapters: ToolHostAdapters(fileTools: adapters),
        ),
      );
      expect(inspectResult.status, ToolExecutionStatus.success);
      expect((inspectResult.data['aggregation'] as Map)['sum'], 170);
    });

    test('exports html and csv and infers workspace from cwd when omitted',
        () async {
      final root = await Directory.systemTemp.createTemp('export-handler-2-');
      addTearDown(() => root.delete(recursive: true));
      final adapters = _buildFileTools(root);
      final handler = ExportDocumentToolHandler();

      final csvResult = await handler.execute(
        ToolExecutionContext(
          groupId: 1,
          toolName: ExportDocumentToolHandler.toolName,
          arguments: const {
            'format': 'csv',
            'file_name': 'list',
            'headers': ['Name', 'Count'],
            'rows': [
              ['Apples', 3],
            ],
          },
          history: const <ChatMessage>[],
          now: DateTime(2026),
          cwd: '/workspaces/ws-cwd/sub',
          hostAdapters: ToolHostAdapters(fileTools: adapters),
        ),
      );
      expect(csvResult.status, ToolExecutionStatus.success);
      expect(csvResult.data['filePath'], '/workspaces/ws-cwd/exports/list.csv');

      final htmlResult = await handler.execute(
        ToolExecutionContext(
          groupId: 1,
          toolName: ExportDocumentToolHandler.toolName,
          arguments: const {
            'format': 'html',
            'file_name': 'brief',
            'title': 'Daily Brief',
            'summary': 'All systems operational.',
            'sections': [
              {
                'heading': 'Overview',
                'paragraphs': ['No incidents reported.'],
              },
            ],
          },
          history: const <ChatMessage>[],
          now: DateTime(2026),
          cwd: '/',
          hostAdapters: ToolHostAdapters(fileTools: adapters),
        ),
      );
      expect(htmlResult.status, ToolExecutionStatus.success);
      expect(
        htmlResult.data['filePath'],
        '/workspaces/.default/exports/brief.html',
      );
      final htmlFile = File(
        p.join(root.path, (htmlResult.data['filePath'] as String).substring(1)),
      );
      expect(await htmlFile.readAsString(), contains('Daily Brief'));
    });

    test('fails cleanly when fileTools missing or cancelled', () async {
      final handler = ExportDocumentToolHandler();

      final noAdapter = await handler.execute(
        ToolExecutionContext(
          groupId: 1,
          toolName: ExportDocumentToolHandler.toolName,
          arguments: const {
            'format': 'csv',
            'file_name': 'x',
            'headers': ['A'],
          },
          history: const <ChatMessage>[],
          now: DateTime(2026),
          cwd: '/',
        ),
      );
      expect(noAdapter.status, ToolExecutionStatus.failure);
      expect(noAdapter.errorMessage, 'unsupported_tool');

      final root = await Directory.systemTemp.createTemp('export-cancel-');
      addTearDown(() => root.delete(recursive: true));
      final cancelled = await handler.execute(
        ToolExecutionContext(
          groupId: 1,
          toolName: ExportDocumentToolHandler.toolName,
          arguments: const {
            'format': 'csv',
            'file_name': 'x',
            'headers': ['A'],
          },
          history: const <ChatMessage>[],
          now: DateTime(2026),
          cwd: '/',
          hostAdapters: ToolHostAdapters(fileTools: _buildFileTools(root)),
          isCancellationRequested: () => true,
        ),
      );
      expect(cancelled.status, ToolExecutionStatus.failure);
      expect(cancelled.errorMessage, 'cancelled');
    });
  });
}

FileToolHostAdapters _buildFileTools(Directory root) {
  final rootService = FileToolRootService(rootDirectory: root);
  final pathPolicy = FileToolPathPolicy(rootService: rootService);
  return FileToolHostAdapters(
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
}
