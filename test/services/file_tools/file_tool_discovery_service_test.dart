import 'dart:io';

import 'package:ai_chat/services/file_tools/file_tool_budget_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_discovery_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_path_policy.dart';
import 'package:ai_chat/services/file_tools/file_tool_root_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_host_adapters.dart';
import 'package:ai_chat/services/file_tools/file_tool_session_guard.dart';
import 'package:ai_chat/services/file_tools/file_tool_read_formatter.dart';
import 'package:ai_chat/tools/adapters/tool_host_adapters.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/handlers/glob_tool_handler.dart';
import 'package:ai_chat/tools/handlers/ls_tool_handler.dart';
import 'package:ai_chat/tools/handlers/grep_tool_handler.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/services/tool_result_context_projector.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('FileToolDiscoveryService', () {
    late Directory tempDirectory;
    late FileToolRootService rootService;
    late FileToolDiscoveryService service;

    setUp(() async {
      tempDirectory = await Directory.systemTemp.createTemp(
        'file-tool-discovery-',
      );
      rootService = FileToolRootService(
        rootDirectory: Directory('${tempDirectory.path}/agent'),
      );
      await rootService.ensureReady();
      await Directory('${rootService.rootPath}/memories/nested').create(
        recursive: true,
      );
      await File('${rootService.rootPath}/memories/user.md')
          .writeAsString('hello world\nsecond line');
      await File('${rootService.rootPath}/memories/nested/today.md')
          .writeAsString('nested hello');
      await File('${rootService.rootPath}/artifacts/report.txt')
          .create(recursive: true);
      service = FileToolDiscoveryService(
        rootService: rootService,
        pathPolicy: FileToolPathPolicy(rootService: rootService),
        budgetService: const FileToolBudgetService(maxOutputCharacters: 1000),
      );
    });

    tearDown(() async {
      if (tempDirectory.existsSync()) {
        await tempDirectory.delete(recursive: true);
      }
    });

    test('list returns direct directory entries', () async {
      final entries = await service.list(pathValue: 'memories', cwd: '/');

      expect(entries.map((item) => item.relativePath).toList(), [
        '/memories/nested',
        '/memories/user.md',
      ]);
    });

    test('directory discovery defaults to the current workspace', () async {
      const cwd = '/workspaces/active';
      for (final workspace in ['active', 'other']) {
        final note = rootService.resolveFile('workspaces/$workspace/note.md');
        await note.create(recursive: true);
        await note.writeAsString('hello');
      }

      final entries = await service.list(pathValue: '.', cwd: cwd);
      expect(entries.map((entry) => entry.relativePath), ['$cwd/note.md']);
      expect(
          await service.glob(pattern: '**/*.md', cwd: cwd), ['$cwd/note.md']);
      final matches = await service.grep(pattern: 'hello', cwd: cwd);
      expect(matches['path'], cwd);
      expect(matches['files'], ['$cwd/note.md']);

      final topics = await service.grep(
        pattern: 'hello',
        pathValue: '/memories',
        cwd: cwd,
      );
      expect(
          topics['files'], ['/memories/nested/today.md', '/memories/user.md']);
    });

    test('empty directory and failed lookups remain different in the planner',
        () async {
      await Directory('${rootService.rootPath}/memories/blank').create();
      final adapters = ToolHostAdapters(
          fileTools: FileToolHostAdapters(
        rootService: rootService,
        pathPolicy: FileToolPathPolicy(rootService: rootService),
        sessionGuard: FileToolSessionGuard(),
        budgetService: const FileToolBudgetService(),
        readFormatter: const FileToolReadFormatter(),
        discoveryService: service,
      ));
      for (final handler in [
        LsToolHandler(),
        GlobToolHandler(),
        GrepToolHandler()
      ]) {
        Future<ToolResult> lookup(String path) => handler.execute(
              ToolExecutionContext(
                groupId: 1,
                toolName: handler.definition.name,
                history: const [],
                arguments: {'path': path, 'pattern': 'x'},
                now: DateTime(2026),
                hostAdapters: adapters,
              ),
            );
        const projector = ToolResultContextProjector();
        final empty = await lookup('/memories/blank');
        expect(empty.status, ToolExecutionStatus.success);
        expect(projector.projectToContextText(empty), contains('empty'));
        final missing = await lookup('/memories/missing');
        expect(missing.status, ToolExecutionStatus.failure);
        expect(projector.projectToContextText(missing),
            contains('directory_not_found\npath: /memories/missing'));
        expect(
            (await lookup('../../escape')).status, ToolExecutionStatus.failure);
      }
    });

    test('glob returns sandbox-relative matches only', () async {
      final result = await service.glob(
        pattern: '**/*.md',
        pathValue: 'memories',
        cwd: '/',
      );

      expect(result, [
        '/memories/nested/today.md',
        '/memories/user.md',
      ]);
    });

    test('grep content mode returns structured matches', () async {
      final result = await service.grep(
        pattern: 'hello',
        pathValue: 'memories',
        cwd: '/',
        outputMode: 'content',
        lineNumbers: true,
      );

      final matches = result['matches'] as List<dynamic>;
      expect(matches, hasLength(2));
      expect(matches.first['filePath'], '/memories/nested/today.md');
      expect(matches.last['lineNumber'], 1);
      expect(result, isNot(contains('headLimitReached')));
      expect(result, isNot(contains('truncated')));
    });

    test('Grep distinguishes a stopped scan from clipped match text', () async {
      Future<String> search(int limit) async {
        final data = await service.grep(
          pattern: 'hello',
          pathValue: 'memories',
          cwd: '/',
          outputMode: 'content',
          headLimit: limit,
        );
        return const ToolResultContextProjector().projectToContextText(
          ToolResult(
              toolName: 'Grep',
              status: ToolExecutionStatus.success,
              data: data),
        )!;
      }

      final stopped = await search(1);
      expect(stopped, contains('head_limit reached'));
      expect(stopped, isNot(contains('truncated: true')));
      await File('${rootService.rootPath}/memories/user.md')
          .writeAsString('hello ${'x' * 1200}');
      final clipped = await search(5);
      expect(clipped, contains('truncated: true'));
      expect(clipped, isNot(contains('head_limit reached')));
      expect(clipped, isNot(contains('matches: empty')));
    });

    test('grep skips non-UTF8 files without aborting the search', () async {
      await File('${rootService.rootPath}/memories/invalid_utf8.txt')
          .writeAsBytes(const [0xFF, 0xFE, 0xC3, 0x28, 0x80]);

      final result = await service.grep(
        pattern: 'hello',
        pathValue: 'memories',
        cwd: '/',
        outputMode: 'files_with_matches',
      );

      expect(
        result['files'],
        ['/memories/nested/today.md', '/memories/user.md'],
      );
    });
  });
}
