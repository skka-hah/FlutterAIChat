import 'package:path/path.dart' as path;

import 'agent_path.dart';
import 'agent_path_resolver.dart';
import 'file_tool_models.dart';
import 'file_tool_root_service.dart';

class FileToolPathPolicy {
  FileToolPathPolicy({
    required FileToolRootService rootService,
  })  : _rootService = rootService,
        _pathResolver = AgentPathResolver(rootService: rootService);

  final FileToolRootService _rootService;
  final AgentPathResolver _pathResolver;

  FileToolPathResolution normalizeSandboxPath(
    String rawPath, {
    required String cwd,
  }) {
    final sanitized = _sanitize(rawPath);
    final sanitizedCwd = _sanitize(cwd);
    if (sanitized == null || sanitizedCwd == null) {
      return const FileToolPathResolution.invalid(errorCode: 'empty_path');
    }
    try {
      final resolved = _pathResolver.resolvePath(sanitized, cwd: sanitizedCwd);
      final absolutePath = resolved.hostAbsolutePath;
      final rootPath = _rootService.rootPath;
      if (!(path.equals(absolutePath, rootPath) ||
          path.isWithin(rootPath, absolutePath))) {
        return const FileToolPathResolution.invalid(
          errorCode: 'path_outside_sandbox',
        );
      }
      return FileToolPathResolution.valid(
        agentPath: resolved.agentAbsolutePath,
        relativePath: resolved.relativePathFromRoot,
        absolutePath: resolved.hostAbsolutePath,
      );
    } on AgentPathEscapeException {
      return const FileToolPathResolution.invalid(
        errorCode: 'path_outside_sandbox',
      );
    }
  }

  /// Installed skill packages can be replaced only through skill management.
  FileToolPathResolution normalizeWritablePath(String rawPath,
      {required String cwd}) {
    final resolution = normalizeSandboxPath(rawPath, cwd: cwd);
    final agentPath = resolution.agentPath?.toLowerCase();
    if (agentPath == '/skills' ||
        (agentPath?.startsWith('/skills/') ?? false)) {
      return const FileToolPathResolution.invalid(
          errorCode: 'skill_path_read_only');
    }
    return resolution;
  }

  /// An omitted directory searches the execution's cwd, just like a dot.
  FileToolPathResolution normalizeDirectoryPath(
    String? rawPath, {
    required String cwd,
  }) {
    final trimmed = rawPath?.trim() ?? '';
    return normalizeSandboxPath(trimmed.isEmpty ? '.' : trimmed, cwd: cwd);
  }

  String? _sanitize(String rawPath) {
    final trimmed = rawPath.trim().replaceAll('\\', '/');
    if (trimmed.isEmpty) {
      return null;
    }
    if (trimmed.contains('\x00')) {
      return null;
    }
    return trimmed;
  }
}
