import 'dart:io';

import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/tool/tool_definition.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/services/prompt/prompt_locale.dart';
import 'package:ai_chat/models/workspace/resolved_workspace.dart';
import 'package:ai_chat/services/file_tools/file_tool_budget_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_discovery_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_host_adapters.dart';
import 'package:ai_chat/services/file_tools/file_tool_path_policy.dart';
import 'package:ai_chat/services/file_tools/file_tool_read_formatter.dart';
import 'package:ai_chat/services/file_tools/file_tool_root_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_session_guard.dart';
import 'package:ai_chat/services/file_tools/file_tool_write_service.dart';
import 'package:ai_chat/tools/adapters/tool_host_adapters.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/handlers/delete_tool_handler.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('DeleteToolHandler', () {
    late Directory tempDirectory;
    late FileToolRootService rootService;
    late FileToolSessionGuard sessionGuard;
    late DeleteToolHandler handler;

    setUp(() async {
      tempDirectory = await Directory.systemTemp.createTemp('delete-handler-');
      rootService = FileToolRootService(
        rootDirectory: Directory('${tempDirectory.path}/agent'),
      );
      await rootService.ensureReady();
      sessionGuard = FileToolSessionGuard();
      handler = DeleteToolHandler();
    });

    tearDown(() async {
      if (tempDirectory.existsSync()) {
        await tempDirectory.delete(recursive: true);
      }
    });

    ToolExecutionContext contextForDelete(String filePath,
        {bool confirmed = true}) {
      return ToolExecutionContext(
        groupId: 1,
        toolName: 'Delete',
        arguments: {'file_path': filePath},
        history: const <ChatMessage>[],
        now: DateTime(2026, 6, 19),
        explicitlyConfirmed: confirmed,
        cwd: '/workspaces/ws_current',
        workspace: const ResolvedWorkspace(
          workspaceId: 'ws_current',
          isDefault: false,
          fileRoot: '/workspaces/ws_current',
        ),
        hostAdapters: ToolHostAdapters(
          fileTools: FileToolHostAdapters(
            rootService: rootService,
            pathPolicy: FileToolPathPolicy(rootService: rootService),
            sessionGuard: sessionGuard,
            budgetService: const FileToolBudgetService(),
            readFormatter: const FileToolReadFormatter(),
            discoveryService: FileToolDiscoveryService(
              rootService: rootService,
              pathPolicy: FileToolPathPolicy(rootService: rootService),
            ),
            writeService: FileToolWriteService(
              rootService: rootService,
              sessionGuard: sessionGuard,
            ),
          ),
        ),
      );
    }

    test('exposes definition for high-risk workspace-scoped deletion', () {
      final definition = handler.definition;

      expect(definition.name, 'Delete');
      expect(
          definition.resolvedRuntimeKind, ToolRuntimeKind.requiresConfirmation);
      expect(definition.requiresExplicitApproval, isTrue);
      expect(definition.isConcurrencySafe, isFalse);
      for (final locale in PromptLocale.values) {
        final schema = definition.toPlannerJsonSchema(locale: locale);
        expect(schema['required'], ['file_path']);
        expect(schema['properties']['file_path']['type'], 'string');
      }
    });

    test('does not delete a file without approval for this call', () async {
      const target = '/workspaces/ws_current/keep.txt';
      final file = rootService.resolveFile('workspaces/ws_current/keep.txt');
      await file.create(recursive: true);
      await file.writeAsString('keep');

      final result =
          await handler.execute(contextForDelete(target, confirmed: false));

      expect(result.errorMessage, 'explicit_approval_required');
      expect(await file.readAsString(), 'keep');
    });

    test('a stored relative path cannot be interpreted as an approved target',
        () async {
      final file = rootService.resolveFile('workspaces/ws_current/keep.txt');
      await file.create(recursive: true);
      await file.writeAsString('keep');

      final result = await handler.execute(contextForDelete('keep.txt'));

      expect(result.errorMessage, 'missing_approved_path');
      expect(await file.readAsString(), 'keep');
    });

    test('normalizes file_path by trimming whitespace', () async {
      final resolution = await handler.normalizeArguments(
        rawArguments: {
          'file_path': '  artifacts/old.txt  ',
        },
        userMessage: '删除这个文件',
        history: const [],
        now: DateTime(2026, 6, 4),
      );

      expect(resolution.isValid, isTrue);
      expect(
        resolution.normalizedArguments,
        containsPair('file_path', 'artifacts/old.txt'),
      );
    });

    test('rejects missing file_path', () async {
      final resolution = await handler.normalizeArguments(
        rawArguments: const {},
        userMessage: '删除这个文件',
        history: const [],
        now: DateTime(2026, 6, 4),
      );

      expect(resolution.isValid, isFalse);
      expect(resolution.errorCode, 'invalid_file_path');
      expect(resolution.normalizedArguments, isEmpty);
    });

    test('execute rejects paths outside current workspace', () async {
      for (final path in [
        '/workspaces/ws_other/artifacts/old.txt',
        '/workspaces/ws_current_backup/old.txt',
      ]) {
        final target = File('${rootService.rootPath}$path');
        await target.create(recursive: true);
        await target.writeAsString('untouched');
        final result = await handler.execute(contextForDelete(path));
        expect(result.status, ToolExecutionStatus.failure);
        expect(result.errorMessage, 'path_outside_workspace');
        expect(await target.readAsString(), 'untouched');
      }
    });

    test('execute cannot delete a preinstalled Skill or its files', () async {
      const skill = '/skills/builtin/skill-creator';
      final entry = File('${rootService.rootPath}$skill/SKILL.md');
      await entry.create(recursive: true);
      for (final path in [skill, '$skill/SKILL.md']) {
        final result = await handler.execute(contextForDelete(path));
        expect(result.status, ToolExecutionStatus.failure);
        expect(await entry.exists(), isTrue);
      }
    });

    test('execute rejects deleting the current workspace root', () async {
      final target =
          File('${rootService.rootPath}/workspaces/ws_current/keep.txt');
      await target.create(recursive: true);
      final result =
          await handler.execute(contextForDelete('/workspaces/ws_current'));
      expect(result.status, ToolExecutionStatus.failure);
      expect(result.errorMessage, 'cannot_delete_workspace_root');
      expect(await target.exists(), isTrue);
    });

    test('execute returns structured delete result', () async {
      final root = Directory(
        '${rootService.rootPath}/workspaces/ws_current/artifacts/tree',
      );
      await Directory('${root.path}/docs').create(recursive: true);
      await File('${root.path}/README.md').writeAsString('root file');
      await File('${root.path}/docs/a.txt').writeAsString('a');
      await File('${root.path}/docs/b.txt').writeAsString('b');

      const path = '/workspaces/ws_current/artifacts/tree';
      final result = await handler.execute(contextForDelete(path));
      expect(result.status, ToolExecutionStatus.success);
      expect(result.data['filePath'], path);
      expect(await root.exists(), isFalse);
      expect(result.data['deletedType'], 'directory');
      expect(result.data['deletedFileCount'], 3);
      expect(result.data['deletedDirectoryCount'], 2);
    });

    test('execute allows deleting a memory topic file outside workspace',
        () async {
      final memoryFile = File('${rootService.rootPath}/memories/user/style.md');
      await memoryFile.create(recursive: true);
      await memoryFile.writeAsString('memory');

      final result = await handler.execute(
        contextForDelete('/memories/user/style.md'),
      );

      expect(result.status, ToolExecutionStatus.success);
      expect(result.data['filePath'], '/memories/user/style.md');
      expect(memoryFile.existsSync(), isFalse);
    });

    test('execute rejects deleting the memory root', () async {
      final result = await handler.execute(
        contextForDelete('/memories'),
      );

      expect(result.status, ToolExecutionStatus.failure);
      expect(result.errorMessage, 'cannot_delete_memory_root');
    });

    test('execute rejects deleting the memory root with trailing slash',
        () async {
      final result = await handler.execute(
        contextForDelete('/memories/'),
      );

      expect(result.status, ToolExecutionStatus.failure);
      expect(result.errorMessage, 'cannot_delete_memory_root');
    });

    test('execute rejects deleting the memory index file', () async {
      final indexFile = File('${rootService.rootPath}/memories/MEMORY.md');
      await indexFile.create(recursive: true);

      final result = await handler.execute(
        contextForDelete('/memories/MEMORY.md'),
      );

      expect(result.status, ToolExecutionStatus.failure);
      expect(result.errorMessage, 'cannot_delete_memory_index');
      expect(indexFile.existsSync(), isTrue);
    });

    test('execute rejects memory root and index regardless of path case',
        () async {
      final indexFile = File('${rootService.rootPath}/memories/MEMORY.md');
      await indexFile.create(recursive: true);

      for (final rootCandidate in ['/Memories', '/MEMORIES', '/Memories/']) {
        final result = await handler.execute(contextForDelete(rootCandidate));
        expect(result.status, ToolExecutionStatus.failure,
            reason: rootCandidate);
        expect(result.errorMessage, 'cannot_delete_memory_root',
            reason: rootCandidate);
      }

      for (final indexCandidate in [
        '/memories/memory.md',
        '/MEMORIES/Memory.MD',
        '/Memories/MEMORY.md',
      ]) {
        final result = await handler.execute(contextForDelete(indexCandidate));
        expect(result.status, ToolExecutionStatus.failure,
            reason: indexCandidate);
        expect(result.errorMessage, 'cannot_delete_memory_index',
            reason: indexCandidate);
      }
      expect(indexFile.existsSync(), isTrue);
    });

    test(
        'execute rejects deleting managed React companion module files and directories',
        () async {
      const modulesDir =
          '/workspaces/ws_current/artifacts/game.ABCDEFGHIJKLMNOP.app.modules';
      final moduleFile = File(
        '${rootService.rootPath}$modulesDir/components/Hud.jsx',
      );
      await moduleFile.create(recursive: true);
      await moduleFile.writeAsString('export function Hud() { return null; }');

      for (final target in [
        '$modulesDir/components/Hud.jsx',
        '$modulesDir/components',
        modulesDir,
        '$modulesDir/',
      ]) {
        final result = await handler.execute(contextForDelete(target));
        expect(result.status, ToolExecutionStatus.failure, reason: target);
        expect(result.errorMessage, 'cannot_delete_application_module',
            reason: target);
        expect(moduleFile.existsSync(), isTrue, reason: target);
      }
    });
  });
}
