import '../../models/chat_message.dart';
import '../../models/tool/tool_argument_property.dart';
import '../../models/tool/tool_argument_schema.dart';
import '../../models/tool/tool_definition.dart';
import '../../models/tool/localized_tool_text.dart';
import '../../models/tool/tool_result.dart';
import '../../models/workspace/resolved_workspace.dart';
import '../../services/application/application_source_path.dart';
import '../../services/file_tools/file_tool_write_service.dart';
import '../core/tool_argument_resolution.dart';
import '../core/tool_execution_context.dart';
import '../core/tool_handler.dart';

class DeleteToolHandler extends ToolHandler {
  static const _description =
      'Use only when the user clearly requests deletion. Delete can remove a '
      'file or recursively remove a directory in the current workspace, or '
      'remove a specific memory topic or subdirectory under /memories. '
      'This permanently deletes the target and requires approval for each call. '
      'Inspect the target and verify directory '
      'contents before recursive deletion. Never delete the workspace root, '
      '/memories, /memories/MEMORY.md, or anything outside those two areas.';

  @override
  ToolDefinition get definition => const ToolDefinition(
        name: 'Delete',
        title: 'Delete',
        localizedTitle: LocalizedToolText(english: 'Delete', chinese: '删除文件'),
        descriptionForModel: _description,
        localizedDescriptionForModel: LocalizedToolText(
          english: _description,
          chinese:
              '仅在用户明确要求删除内容时使用。可以删除当前工作区内的文件或递归删除子目录，也可以删除 /memories 下的具体记忆主题或子目录。'
              '删除会永久移除目标，每次调用都须获得用户批准。请先检查目标，递归删除前务必核对目录内容。禁止删除工作区根目录、/memories、/memories/MEMORY.md 及这两个区域之外的任何内容。',
        ),
        requiresExplicitApproval: true,
        isConcurrencySafe: false,
        supportedPlatforms: ['android', 'ios', 'macos', 'windows', 'linux'],
        argumentSchema: ToolArgumentSchema(
          properties: {
            'file_path': ToolArgumentProperty.string(
              description:
                  'Agent absolute or relative file or directory path to delete.',
              localizedDescription: LocalizedToolText(
                english:
                    'Agent absolute or relative file or directory path to delete.',
                chinese: '要删除的 agent 绝对路径或相对文件/目录路径。',
              ),
            ),
          },
          required: ['file_path'],
        ),
      );

  @override
  Future<ToolArgumentResolution> normalizeArguments({
    required Map<String, dynamic> rawArguments,
    required String userMessage,
    required List<ChatMessage> history,
    required DateTime now,
  }) async {
    final filePath = rawArguments['file_path'];
    if (filePath is! String || filePath.trim().isEmpty) {
      return ToolArgumentResolution.invalid(
        errorCode: 'invalid_file_path',
        errorSummary: 'Delete failed: missing file_path',
      );
    }

    return ToolArgumentResolution.valid({
      'file_path': filePath.trim(),
    });
  }

  @override
  ToolArgumentResolution bindApprovalTarget(ToolExecutionContext context) {
    final path =
        context.hostAdapters.fileTools?.pathPolicy.normalizeSandboxPath(
      context.arguments['file_path'] as String,
      cwd: context.cwd,
    );
    final target = path?.agentPath;
    if (target == null) {
      return ToolArgumentResolution.invalid(
        errorCode: path?.errorCode ?? 'unsupported_tool',
        errorSummary: '无法确认要删除的路径',
      );
    }
    return ToolArgumentResolution.valid({'file_path': target});
  }

  @override
  Future<ToolResult> execute(ToolExecutionContext context) async {
    if (!context.explicitlyConfirmed) {
      return const ToolResult(
        toolName: 'Delete',
        status: ToolExecutionStatus.failure,
        summary: '删除需要用户逐次确认',
        errorMessage: 'explicit_approval_required',
      );
    }
    final fileTools = context.hostAdapters.fileTools;
    final writeService = fileTools?.writeService;
    if (fileTools == null || writeService == null) {
      return const ToolResult(
        toolName: 'Delete',
        status: ToolExecutionStatus.failure,
        summary: 'Delete failed: file tool adapters unavailable',
        errorMessage: 'unsupported_tool',
      );
    }

    final approvedPath = context.arguments['file_path'];
    if (approvedPath is! String || !approvedPath.startsWith('/')) {
      return const ToolResult(
        toolName: 'Delete',
        status: ToolExecutionStatus.failure,
        summary: '请重新发起删除请求以确认目标路径',
        errorMessage: 'missing_approved_path',
      );
    }
    final resolution = fileTools.pathPolicy.normalizeSandboxPath(
      approvedPath,
      cwd: context.cwd,
    );
    if (!resolution.isValid || resolution.relativePath == null) {
      return ToolResult(
        toolName: 'Delete',
        status: ToolExecutionStatus.failure,
        summary: 'Delete failed: invalid file path',
        errorMessage: resolution.errorCode ?? 'invalid_file_path',
      );
    }

    final agentPath = resolution.agentPath!;
    if (_isMemoryRoot(agentPath)) {
      return const ToolResult(
        toolName: 'Delete',
        status: ToolExecutionStatus.failure,
        summary: 'Delete failed: cannot delete memory root',
        errorMessage: 'cannot_delete_memory_root',
      );
    }
    if (_isMemoryIndex(agentPath)) {
      return const ToolResult(
        toolName: 'Delete',
        status: ToolExecutionStatus.failure,
        summary: 'Delete failed: cannot delete memory index',
        errorMessage: 'cannot_delete_memory_index',
      );
    }

    if (!_isMemoryPath(agentPath)) {
      final workspace = context.workspace;
      if (workspace == null ||
          !_isWithinWorkspace(
            agentPath: agentPath,
            workspace: workspace,
          )) {
        return const ToolResult(
          toolName: 'Delete',
          status: ToolExecutionStatus.failure,
          summary: 'Delete failed: path outside current workspace',
          errorMessage: 'path_outside_workspace',
        );
      }

      if (_normalizeAgentPath(agentPath) ==
          _normalizeAgentPath(workspace.fileRoot)) {
        return const ToolResult(
          toolName: 'Delete',
          status: ToolExecutionStatus.failure,
          summary: 'Delete failed: cannot delete current workspace root',
          errorMessage: 'cannot_delete_workspace_root',
        );
      }

      if (isManagedReactModuleTarget(agentPath)) {
        return const ToolResult(
          toolName: 'Delete',
          status: ToolExecutionStatus.failure,
          summary: '无法单独删除小应用的伴随模块文件',
          errorMessage: 'cannot_delete_application_module',
          data: {
            'message':
                'Cannot delete a managed companion module or its directory directly because it is part of a compiled React application bundle. Edit the module or entry file, or delete/replace the application instead.',
          },
        );
      }
    }

    try {
      final outcome = await writeService.deletePath(
        isCancellationRequested: context.isCancellationRequested,
        relativePath: resolution.relativePath!,
      );
      return ToolResult(
        toolName: 'Delete',
        status: ToolExecutionStatus.success,
        summary: '已删除路径：$agentPath',
        data: {
          'filePath': agentPath,
          'message': '已删除路径：$agentPath',
          ...outcome.toJson(),
        },
      );
    } on FileToolWriteCancelled {
      return const ToolResult.notExecutedAfterStop(toolName: 'Delete');
    } on FileToolWriteException catch (error) {
      return ToolResult(
        toolName: 'Delete',
        status: ToolExecutionStatus.failure,
        summary: '删除路径失败',
        data: {
          'filePath': resolution.agentPath,
          'message': '删除路径失败\n实际文件路径：${resolution.agentPath}',
        },
        errorMessage: error.code,
      );
    }
  }

  bool _isWithinWorkspace({
    required String agentPath,
    required ResolvedWorkspace workspace,
  }) {
    final normalizedAgentPath = _normalizeAgentPath(agentPath);
    final normalizedWorkspaceRoot = _normalizeAgentPath(workspace.fileRoot);
    if (normalizedAgentPath == normalizedWorkspaceRoot) {
      return true;
    }
    final workspacePrefix =
        normalizedWorkspaceRoot == '/' ? '/' : '$normalizedWorkspaceRoot/';
    return normalizedAgentPath.startsWith(workspacePrefix);
  }

  String _normalizeAgentPath(String pathValue) {
    final trimmed = pathValue.trim().replaceAll('\\', '/');
    if (trimmed.isEmpty) {
      return '/';
    }
    final withRoot = trimmed.startsWith('/') ? trimmed : '/$trimmed';
    return withRoot.length > 1 && withRoot.endsWith('/')
        ? withRoot.substring(0, withRoot.length - 1)
        : withRoot;
  }

  bool _isMemoryPath(String agentPath) {
    final normalized = _normalizeAgentPath(agentPath).toLowerCase();
    return normalized == '/memories' || normalized.startsWith('/memories/');
  }

  bool _isMemoryRoot(String agentPath) {
    return _normalizeAgentPath(agentPath).toLowerCase() == '/memories';
  }

  bool _isMemoryIndex(String agentPath) {
    return _normalizeAgentPath(agentPath).toLowerCase() ==
        '/memories/memory.md';
  }
}
