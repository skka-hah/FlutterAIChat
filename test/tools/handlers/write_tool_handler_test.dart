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
import 'package:ai_chat/services/file_tools/file_tool_write_service.dart';
import 'package:ai_chat/services/workspace/workspace_binding_service.dart';
import 'package:ai_chat/services/workspace/workspace_tool_host_adapters.dart';
import 'package:ai_chat/tools/adapters/tool_host_adapters.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/handlers/edit_tool_handler.dart';
import 'package:ai_chat/tools/handlers/write_tool_handler.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('WriteToolHandler', () {
    test('Write and Edit cannot change an installed skill', () async {
      final root = await Directory.systemTemp.createTemp('skill-file-tools-');
      addTearDown(() => root.delete(recursive: true));
      final rootService = FileToolRootService(rootDirectory: root);
      final entry = File('${root.path}/skills/installed/sample/SKILL.md');
      await entry.parent.create(recursive: true);
      await entry.writeAsString('original instructions');
      final hostAdapters = ToolHostAdapters(
        fileTools: _buildFileToolAdapters(
          rootService: rootService,
          sessionGuard: FileToolSessionGuard(),
        ),
      );
      for (final handler in [WriteToolHandler(), EditToolHandler()]) {
        final result = await handler.execute(ToolExecutionContext(
          groupId: 1,
          cwd: '/workspaces/default',
          toolName: handler.definition.name,
          arguments: const {
            'file_path': '../../skills/installed/sample/SKILL.md',
            'content': 'changed instructions',
            'old_string': 'original instructions',
            'new_string': 'changed instructions',
          },
          history: const [],
          now: DateTime(2026, 6, 19),
          hostAdapters: hostAdapters,
        ));
        expect(result.errorMessage, 'skill_path_read_only');
      }
      expect(await entry.readAsString(), 'original instructions');
    });

    test('writes a new sandbox file', () async {
      final tempDirectory = await Directory.systemTemp.createTemp(
        'write-handler-',
      );
      final rootService = FileToolRootService(
        rootDirectory: Directory('${tempDirectory.path}/agent'),
      );
      await rootService.ensureReady();
      final sessionGuard = FileToolSessionGuard();

      final handler = WriteToolHandler();
      final resolution = await handler.normalizeArguments(
        rawArguments: {
          'file_path': '/artifacts/report.md',
          'content': 'hello world',
        },
        userMessage: 'write file',
        history: const [],
        now: DateTime(2026, 4, 13),
      );
      final result = await handler.execute(
        ToolExecutionContext(
          groupId: 1,
          toolName: 'Write',
          arguments: resolution.normalizedArguments,
          history: const <ChatMessage>[],
          now: DateTime(2026, 4, 13),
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
        ),
      );

      expect(result.status, ToolExecutionStatus.success);
      expect(result.data['filePath'], '/artifacts/report.md');
      expect(result.summary, contains('/artifacts/report.md'));
      expect(
        await File('${rootService.rootPath}/artifacts/report.md')
            .readAsString(),
        'hello world',
      );

      await tempDirectory.delete(recursive: true);
    });

    test('writes memory files without promoting default workspace', () async {
      final tempDirectory = await Directory.systemTemp.createTemp(
        'write-handler-memory-',
      );
      final rootService = FileToolRootService(
        rootDirectory: Directory('${tempDirectory.path}/agent'),
      );
      await rootService.ensureReady();
      final sessionGuard = FileToolSessionGuard();
      var workspacePromotionCalled = false;

      final handler = WriteToolHandler();
      final result = await handler.execute(
        ToolExecutionContext(
          groupId: 1,
          toolName: 'Write',
          arguments: const {
            'file_path': '/memories/user/collaboration-style.md',
            'content': 'memory',
          },
          history: const <ChatMessage>[],
          now: DateTime(2026, 6, 19),
          cwd: '/',
          workspace: const ResolvedWorkspace(
            workspaceId: '.default',
            isDefault: true,
            fileRoot: '/workspaces/.default',
          ),
          hostAdapters: ToolHostAdapters(
            fileTools: _buildFileToolAdapters(
              rootService: rootService,
              sessionGuard: sessionGuard,
            ),
            workspace: WorkspaceToolHostAdapters(
              resolveWorkspaceForGroup: (_) async => const ResolvedWorkspace(
                workspaceId: '.default',
                isDefault: true,
                fileRoot: '/workspaces/.default',
              ),
              ensureWorkspaceForLongLivedOutput: (_) async {
                workspacePromotionCalled = true;
                return const WorkspaceTransitionResult(
                  workspace: ResolvedWorkspace(
                    workspaceId: 'ws_promoted',
                    isDefault: false,
                    fileRoot: '/workspaces/ws_promoted',
                  ),
                  workspaceChanged: true,
                  reminderMessage: 'promoted',
                );
              },
            ),
          ),
        ),
      );

      expect(result.status, ToolExecutionStatus.success);
      expect(workspacePromotionCalled, isFalse);
      expect(result.data['filePath'], '/memories/user/collaboration-style.md');
      expect(result.data.containsKey('workspaceChangeReminder'), isFalse);
      expect(
        File(
          '${rootService.rootPath}/memories/user/collaboration-style.md',
        ).existsSync(),
        isTrue,
      );

      await tempDirectory.delete(recursive: true);
    });

    test('recognizes mixed-case memory paths without promoting workspace',
        () async {
      final tempDirectory = await Directory.systemTemp.createTemp(
        'write-handler-memory-case-',
      );
      addTearDown(() async {
        if (tempDirectory.existsSync()) {
          await tempDirectory.delete(recursive: true);
        }
      });
      final rootService = FileToolRootService(
        rootDirectory: Directory('${tempDirectory.path}/agent'),
      );
      await rootService.ensureReady();
      final sessionGuard = FileToolSessionGuard();
      var workspacePromotionCalled = false;

      final handler = WriteToolHandler();
      final result = await handler.execute(
        ToolExecutionContext(
          groupId: 1,
          toolName: 'Write',
          arguments: const {
            'file_path': '/Memories/MEMORY.md',
            'content': '# Memory index',
          },
          history: const <ChatMessage>[],
          now: DateTime(2026, 6, 19),
          cwd: '/',
          workspace: const ResolvedWorkspace(
            workspaceId: '.default',
            isDefault: true,
            fileRoot: '/workspaces/.default',
          ),
          hostAdapters: ToolHostAdapters(
            fileTools: _buildFileToolAdapters(
              rootService: rootService,
              sessionGuard: sessionGuard,
            ),
            workspace: WorkspaceToolHostAdapters(
              resolveWorkspaceForGroup: (_) async => const ResolvedWorkspace(
                workspaceId: '.default',
                isDefault: true,
                fileRoot: '/workspaces/.default',
              ),
              ensureWorkspaceForLongLivedOutput: (_) async {
                workspacePromotionCalled = true;
                return const WorkspaceTransitionResult(
                  workspace: ResolvedWorkspace(
                    workspaceId: 'ws_promoted',
                    isDefault: false,
                    fileRoot: '/workspaces/ws_promoted',
                  ),
                  workspaceChanged: true,
                  reminderMessage: 'promoted',
                );
              },
            ),
          ),
        ),
      );

      expect(result.status, ToolExecutionStatus.success);
      expect(workspacePromotionCalled, isFalse);
      expect(
        File('${rootService.rootPath}/Memories/MEMORY.md').existsSync(),
        isTrue,
      );
    });
  });
}

FileToolHostAdapters _buildFileToolAdapters({
  required FileToolRootService rootService,
  required FileToolSessionGuard sessionGuard,
}) {
  return FileToolHostAdapters(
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
  );
}
