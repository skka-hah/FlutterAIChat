import 'dart:io';
import 'dart:convert';

import 'package:path/path.dart' as p;

import '../../models/chat/chat_attachment.dart';
import '../../utils/logger.dart';
import '../workspace/workspace_binding_service.dart';

typedef AttachmentRootDirectoryResolver = Future<Directory> Function();
typedef AttachmentWorkspaceIdResolver = Future<String?> Function();

/// Persists selected images into app-managed storage.
class ChatAttachmentStorageService {
  ChatAttachmentStorageService({
    required AttachmentRootDirectoryResolver resolveRootDirectory,
    AttachmentWorkspaceIdResolver? resolveWorkspaceId,
    WorkspaceBindingService? workspaceBindingService,
  })  : _resolveRootDirectory = resolveRootDirectory,
        _resolveWorkspaceId = resolveWorkspaceId ?? _defaultWorkspaceIdResolver,
        _workspaceBindingService =
            workspaceBindingService ?? WorkspaceBindingService();

  final AttachmentRootDirectoryResolver _resolveRootDirectory;
  final AttachmentWorkspaceIdResolver _resolveWorkspaceId;
  final WorkspaceBindingService _workspaceBindingService;

  /// Bind storage to the owning conversation, even when the active chat changes.
  ChatAttachmentStorageService forWorkspace(AttachmentWorkspaceIdResolver resolve) =>
      ChatAttachmentStorageService(
        resolveRootDirectory: _resolveRootDirectory,
        resolveWorkspaceId: resolve,
        workspaceBindingService: _workspaceBindingService,
      );

  Future<ChatAttachment> persistSelectedImage({
    required ChatAttachment attachment,
  }) async {
    Logger.runtime(
      'ChatAttachmentStorageService',
      'persistSelectedImage started',
      data: {
        'localId': attachment.localId,
        'fileName': attachment.fileName,
        'sourcePath': attachment.localPath,
      },
    );
    final sourcePath = attachment.localPath;
    if (sourcePath == null || sourcePath.trim().isEmpty) {
      throw ArgumentError('attachment.localPath is required');
    }

    final sourceFile = File(sourcePath);
    if (!await sourceFile.exists()) {
      Logger.w(
        'ChatAttachmentStorageService',
        'source image missing before persist: $sourcePath',
      );
      throw FileSystemException('Source image does not exist', sourcePath);
    }

    final root = await _resolveRootDirectory();
    final resolvedWorkspace = _workspaceBindingService.resolveWorkspaceId(
      await _resolveWorkspaceId(),
    );
    final persistedDir = Directory(
      p.join(
        root.path,
        'workspaces',
        resolvedWorkspace.workspaceId,
        'attachments',
        'persisted',
      ),
    );
    final thumbsDir = Directory(
      p.join(
        root.path,
        'workspaces',
        resolvedWorkspace.workspaceId,
        'attachments',
        'thumbs',
      ),
    );
    await persistedDir.create(recursive: true);
    await thumbsDir.create(recursive: true);

    final storedFileName = '${attachment.localId}_${attachment.fileName}';
    final persistedPath = p.join(persistedDir.path, storedFileName);
    final stored = await sourceFile.copy(persistedPath);
    Logger.runtime(
      'ChatAttachmentStorageService',
      'persistSelectedImage completed',
      data: {
        'localId': attachment.localId,
        'persistedPath': persistedPath,
        'byteCount': await stored.length(),
      },
    );

    return attachment.copyWith(
      localPath: _agentPathFor(
        'workspaces/${resolvedWorkspace.workspaceId}/attachments/persisted/$storedFileName',
      ),
      thumbnailPath: _agentPathFor(
        'workspaces/${resolvedWorkspace.workspaceId}/attachments/thumbs/$storedFileName',
      ),
      status: ChatAttachmentStatus.ready,
      providerFileRefJson: {
        ...?attachment.providerFileRefJson,
      },
      updatedAt: DateTime.now(),
    );
  }

  Future<ChatAttachment> persistGeneratedImageDataUrl({
    required String localId,
    required String fileName,
    required String mimeType,
    required String dataUrl,
    Map<String, dynamic>? providerFileRefJson,
  }) async {
    final match = RegExp(
      r'^data:(image\/[a-zA-Z0-9.+-]+);base64,(.+)$',
    ).firstMatch(dataUrl.trim());
    if (match == null) {
      throw ArgumentError('generated image dataUrl is invalid');
    }
    final decodedMimeType = match.group(1)!.trim();
    final bytes = base64Decode(match.group(2)!);

    final root = await _resolveRootDirectory();
    final resolvedWorkspace = _workspaceBindingService.resolveWorkspaceId(
      await _resolveWorkspaceId(),
    );
    final generatedDir = Directory(
      p.join(
        root.path,
        'workspaces',
        resolvedWorkspace.workspaceId,
        'attachments',
        'generated',
      ),
    );
    await generatedDir.create(recursive: true);

    final storedFileName = '${localId}_$fileName';
    final persistedPath = p.join(generatedDir.path, storedFileName);
    await File(persistedPath).writeAsBytes(bytes, flush: true);

    return ChatAttachment(
      localId: localId,
      kind: ChatAttachmentKind.image,
      source: ChatAttachmentSource.providerFile,
      fileName: fileName,
      mimeType: mimeType.isNotEmpty ? mimeType : decodedMimeType,
      byteSize: bytes.length,
      localPath: _agentPathFor(
        'workspaces/${resolvedWorkspace.workspaceId}/attachments/generated/$storedFileName',
      ),
      status: ChatAttachmentStatus.ready,
      providerFileRefJson: {
        ...?providerFileRefJson,
      },
    );
  }

  String _agentPathFor(String relativePath) {
    final normalized = relativePath.replaceAll('\\', '/');
    return normalized.startsWith('/') ? normalized : '/$normalized';
  }

  static Future<String?> _defaultWorkspaceIdResolver() async {
    return null;
  }
}
