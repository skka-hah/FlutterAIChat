import 'dart:io';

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
      if (!_isWithinCanonicalRoot(absolutePath, rootPath)) {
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
    if (resolution.isValid && resolution.absolutePath != null) {
      final canonicalTarget = _canonicalizePath(resolution.absolutePath!);
      final canonicalSkills =
          _canonicalizePath(_rootService.resolveHostPath('skills'));
      if (canonicalTarget != null &&
          canonicalSkills != null &&
          (path.equals(canonicalTarget, canonicalSkills) ||
              path.isWithin(canonicalSkills, canonicalTarget))) {
        return const FileToolPathResolution.invalid(
          errorCode: 'skill_path_read_only',
        );
      }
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

  bool _isWithinCanonicalRoot(String absolutePath, String rootPath) {
    final canonicalRoot = _canonicalizePath(rootPath);
    if (canonicalRoot == null) {
      return false;
    }
    final canonicalTarget = _canonicalizePath(absolutePath);
    if (canonicalTarget == null) {
      return false;
    }
    return path.equals(canonicalTarget, canonicalRoot) ||
        path.isWithin(canonicalRoot, canonicalTarget);
  }

  /// Resolves symlinks on the nearest existing ancestor/target so neither an
  /// existing symlink nor a symlinked parent of a non-existent path can escape
  /// the sandbox root.
  String? _canonicalizePath(String hostPath, {int depth = 0}) {
    if (depth > 16) {
      return null;
    }
    var current = path.normalize(path.absolute(hostPath));
    final trailingSegments = <String>[];

    while (true) {
      final entityType = FileSystemEntity.typeSync(current, followLinks: false);
      if (entityType != FileSystemEntityType.notFound) {
        String resolvedBase;
        try {
          final entity = entityType == FileSystemEntityType.directory
              ? Directory(current)
              : File(current);
          resolvedBase = entity.resolveSymbolicLinksSync();
        } on FileSystemException {
          if (entityType != FileSystemEntityType.link) {
            return null;
          }
          try {
            final linkTarget = Link(current).targetSync();
            final parent = path.dirname(current);
            final candidate = path.isAbsolute(linkTarget)
                ? linkTarget
                : path.join(parent, linkTarget);
            final resolvedLink =
                _canonicalizePath(candidate, depth: depth + 1);
            if (resolvedLink == null) {
              return null;
            }
            resolvedBase = resolvedLink;
          } on FileSystemException {
            return null;
          }
        }
        return trailingSegments.isEmpty
            ? path.normalize(resolvedBase)
            : path.normalize(
                path.joinAll([resolvedBase, ...trailingSegments.reversed]),
              );
      }

      final parent = path.dirname(current);
      if (parent == current) {
        return path.normalize(
          trailingSegments.isEmpty
              ? current
              : path.joinAll([current, ...trailingSegments.reversed]),
        );
      }
      trailingSegments.add(path.basename(current));
      current = parent;
    }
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
