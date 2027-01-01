import 'dart:io';

import 'package:path/path.dart' as p;

import '../../models/chat/chat_attachment.dart';
import '../../models/context/planner_context_carrier.dart';

import '../file_tools/agent_path_resolver.dart';
import '../file_tools/file_tool_path_policy.dart';
import '../file_tools/file_tool_root_service.dart';
import 'image_payload_normalizer.dart';

/// Resolves attachment-local agent paths into host-visible files and prepares
/// ephemeral, normalized multimodal image payloads for outbound requests.
class ChatAttachmentHostFileResolver {
  ChatAttachmentHostFileResolver({
    required FileToolRootService rootService,
    ImagePayloadNormalizer? normalizer,
  })  : _rootService = rootService,
        _pathResolver = AgentPathResolver(rootService: rootService),
        _pathPolicy = FileToolPathPolicy(rootService: rootService),
        _normalizer = normalizer ?? ImagePayloadNormalizer();

  static final RegExp _persistedAttachmentPattern = RegExp(
    r'^/workspaces/([^/]+)/attachments/persisted/[^/]+$',
  );
  static final RegExp _workspaceFilePattern = RegExp(
    r'^/workspaces/([^/]+)/.+$',
  );

  final FileToolRootService _rootService;
  final AgentPathResolver _pathResolver;
  final FileToolPathPolicy _pathPolicy;
  final ImagePayloadNormalizer _normalizer;

  /// Make ephemeral copies for the current request. Never persist encoded media
  /// in the turn, transcript, or UI, and never resolve arbitrary tool paths.
  Future<List<PlannerContextCarrier>> forRequest(
    List<PlannerContextCarrier> carriers,
  ) async {
    final result = <PlannerContextCarrier>[];
    for (final carrier in carriers) {
      if (carrier is! SyntheticCarrier || carrier.attachments.isEmpty) {
        result.add(carrier);
        continue;
      }
      if (carrier.role == SyntheticRole.user) {
        result.add(
          SyntheticCarrier.user(
            carrier.content,
            attachments: [
              for (final item in carrier.attachments)
                await _forRequest(item, allowWorkspaceImages: false),
            ],
          ),
        );
        continue;
      }
      if (carrier.role == SyntheticRole.toolResult &&
          carrier.toolCallId != null) {
        result.add(
          SyntheticCarrier.toolResult(
            toolCallId: carrier.toolCallId!,
            content: carrier.content,
            attachments: [
              for (final item in carrier.attachments)
                await _forRequest(item, allowWorkspaceImages: true),
            ],
          ),
        );
        continue;
      }
      result.add(carrier);
    }
    return result;
  }

  Future<ChatAttachment> _forRequest(
    ChatAttachment item, {
    required bool allowWorkspaceImages,
  }) async {
    if (item.kind != ChatAttachmentKind.image) {
      return item;
    }
    if (item.providerFileRefJson?['data_url'] != null) {
      return _normalizer.normalizeAttachment(item);
    }

    final rawPath = item.localPath;
    if (rawPath == null ||
        rawPath.isEmpty ||
        rawPath.contains('\\') ||
        rawPath.contains('\x00') ||
        rawPath.contains('/../') ||
        rawPath.contains('/./')) {
      return item;
    }

    final resolution = _pathPolicy.normalizeSandboxPath(rawPath, cwd: '/');
    final agentPath = resolution.agentPath;
    final relativePath = resolution.relativePath;
    if (!resolution.isValid || agentPath == null || relativePath == null) {
      return item;
    }

    final persistedMatch = _persistedAttachmentPattern.firstMatch(agentPath);
    final isPersistedAttachment = persistedMatch != null &&
        _isValidWorkspaceSegment(persistedMatch.group(1)!) &&
        agentPath.endsWith('/${item.localId}_${item.fileName}');

    final workspaceMatch = _workspaceFilePattern.firstMatch(agentPath);
    final isWorkspaceImage = allowWorkspaceImages &&
        workspaceMatch != null &&
        _isValidWorkspaceSegment(workspaceMatch.group(1)!);

    if (!isPersistedAttachment && !isWorkspaceImage) {
      return item;
    }

    final normalizedMime = item.mimeType.trim().toLowerCase();
    if (!isPersistedAttachment &&
        !ImagePayloadNormalizer.supportedMimeTypes.contains(normalizedMime)) {
      return item;
    }

    final file = _rootService.resolveFile(relativePath);
    if (!await file.exists()) {
      return item;
    }

    // Verify canonical path remains strictly inside the sandbox root so
    // symlinks inside workspaces cannot escape the sandbox.
    final String canonicalRoot;
    final String canonicalFile;
    try {
      canonicalRoot = await _rootService.rootDirectory.resolveSymbolicLinks();
      canonicalFile = await file.resolveSymbolicLinks();
    } on FileSystemException {
      return item;
    }
    if (!(p.equals(canonicalFile, canonicalRoot) ||
        p.isWithin(canonicalRoot, canonicalFile))) {
      return item;
    }
    if (!await FileSystemEntity.isFile(canonicalFile)) {
      return item;
    }

    final bytes = await File(canonicalFile).readAsBytes();
    if (!isPersistedAttachment) {
      final detectedMime = ImagePayloadNormalizer.detectImageMimeType(bytes);
      if (detectedMime == null ||
          !ImagePayloadNormalizer.supportedMimeTypes.contains(detectedMime)) {
        return item;
      }
      return _normalizer.normalizeAttachment(
        item.copyWith(mimeType: detectedMime),
        bytes: bytes,
      );
    }

    return _normalizer.normalizeAttachment(item, bytes: bytes);
  }

  static bool _isValidWorkspaceSegment(String segment) =>
      segment.isNotEmpty && segment != '.' && segment != '..';

  File? resolve(String? localPath) {
    final trimmed = localPath?.trim();
    if (trimmed == null || trimmed.isEmpty) {
      return null;
    }
    if (trimmed.startsWith('file://')) {
      return File(Uri.parse(trimmed).toFilePath());
    }
    if (trimmed.startsWith('/')) {
      if (trimmed.startsWith('/workspaces/') ||
          trimmed.startsWith('/artifacts/') ||
          trimmed.startsWith('/tmp/') ||
          trimmed.startsWith('/memories/')) {
        final resolution = _pathResolver.resolvePath(trimmed, cwd: '/');
        return File(resolution.hostAbsolutePath);
      }
      return File(trimmed);
    }
    return File(trimmed);
  }
}
