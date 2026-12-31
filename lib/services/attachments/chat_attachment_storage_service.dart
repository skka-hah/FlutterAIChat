import 'dart:convert';
import 'dart:io';

import '../../models/chat/chat_attachment.dart';
import '../../utils/logger.dart';
import '../workspace/workspace_binding_service.dart';
import 'managed_attachment_copies.dart';

typedef AttachmentRootDirectoryResolver = Future<Directory> Function();
typedef AttachmentWorkspaceIdResolver = Future<String?> Function();

/// Persists selected images into app-managed storage.
class ChatAttachmentStorageService {
  ChatAttachmentStorageService({
    required AttachmentRootDirectoryResolver resolveRootDirectory,
    AttachmentWorkspaceIdResolver? resolveWorkspaceId,
    WorkspaceBindingService? workspaceBindingService,
    ManagedAttachmentCopies? copies,
  })  : _copies = copies,
        _resolveRootDirectory = resolveRootDirectory,
        _resolveWorkspaceId = resolveWorkspaceId ?? _defaultWorkspaceIdResolver,
        _workspaceBindingService =
            workspaceBindingService ?? WorkspaceBindingService();

  final ManagedAttachmentCopies? _copies;
  final AttachmentRootDirectoryResolver _resolveRootDirectory;
  final AttachmentWorkspaceIdResolver _resolveWorkspaceId;
  final WorkspaceBindingService _workspaceBindingService;

  /// Bind storage to the owning conversation, even when the active chat changes.
  ChatAttachmentStorageService forWorkspace(
          AttachmentWorkspaceIdResolver resolve) =>
      ChatAttachmentStorageService(
        resolveRootDirectory: _resolveRootDirectory,
        resolveWorkspaceId: resolve,
        copies: _copies,
        workspaceBindingService: _workspaceBindingService,
      );

  /// Import a copy without changing the picker original.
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

    final stored = await _persist(
      folder: 'persisted',
      localId: attachment.localId,
      fileName: attachment.fileName,
      write: (file) => sourceFile.openRead().pipe(file.openWrite()),
    );
    Logger.runtime(
        'ChatAttachmentStorageService', 'persistSelectedImage completed',
        data: {'byteCount': attachment.byteSize});
    return attachment.copyWith(
      localId: stored.id,
      localPath: stored.path,
      thumbnailPath: stored.path
          .replaceFirst('/attachments/persisted/', '/attachments/thumbs/'),
      status: ChatAttachmentStatus.ready,
      providerFileRefJson: {
        ...?attachment.providerFileRefJson,
      },
      updatedAt: DateTime.now(),
    );
  }

  /// Save each generated image before it can appear in a tool result.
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

    final stored = await _persist(
      folder: 'generated',
      localId: localId,
      fileName: fileName,
      write: (file) => file.writeAsBytes(bytes, flush: true),
    );
    return ChatAttachment(
      localId: stored.id,
      kind: ChatAttachmentKind.image,
      source: ChatAttachmentSource.providerFile,
      fileName: fileName,
      mimeType: mimeType.isNotEmpty ? mimeType : decodedMimeType,
      byteSize: bytes.length,
      localPath: stored.path,
      status: ChatAttachmentStatus.ready,
      providerFileRefJson: {
        ...?providerFileRefJson,
      },
    );
  }

  /// Persist locally captured image bytes into `/workspaces/.../attachments/persisted/`
  /// so they satisfy host-file resolution, draft recovery, and cold-start cleanup.
  Future<ChatAttachment> persistImageBytes({
    required String localId,
    required String fileName,
    required String mimeType,
    required List<int> bytes,
  }) async {
    if (bytes.isEmpty) {
      throw ArgumentError('image bytes must not be empty');
    }
    final stored = await _persist(
      folder: 'persisted',
      localId: localId,
      fileName: fileName,
      write: (file) => file.writeAsBytes(bytes, flush: true),
    );
    return ChatAttachment(
      localId: stored.id,
      kind: ChatAttachmentKind.image,
      source: ChatAttachmentSource.localFile,
      fileName: fileName,
      mimeType: mimeType,
      byteSize: bytes.length,
      localPath: stored.path,
      status: ChatAttachmentStatus.ready,
      updatedAt: DateTime.now(),
    );
  }

  Future<({String id, String path})> _persist({
    required String folder,
    required String localId,
    required String fileName,
    required Future<void> Function(File) write,
  }) async {
    final root = await _resolveRootDirectory();
    final workspace = _workspaceBindingService
        .resolveWorkspaceId(await _resolveWorkspaceId());
    if (![workspace.workspaceId, localId, fileName]
        .every(ManagedAttachmentCopies.validSegment)) {
      throw const FormatException('Invalid attachment name');
    }
    // A retry after changing chats can reuse a local ID. Preserve any previous
    // copy and keep the on-disk name consistent with the returned attachment.
    Future<({String id, String path})> save(String id) {
      final path = '${workspace.fileRoot}/attachments/$folder/${id}_$fileName';
      return ManagedAttachmentCopies.withFile(root, path, create: true,
          action: (file) async {
        await file.create(exclusive: true);
        try {
          await write(file);
        } catch (_) {
          try {
            await file.delete();
          } on FileSystemException {
            Logger.w('ChatAttachmentStorageService',
                'Could not remove partial image');
          }
          rethrow;
        }
        await _copies?.record(path, file);
        return (id: id, path: path);
      });
    }

    try {
      return await save(localId);
    } on PathExistsException {
      return save('${DateTime.now().microsecondsSinceEpoch}_$localId');
    }
  }

  static Future<String?> _defaultWorkspaceIdResolver() async {
    return null;
  }
}
