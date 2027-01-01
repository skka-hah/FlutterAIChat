import 'dart:io';

import 'package:path/path.dart' as p;

import '../../models/chat/chat_attachment.dart';
import '../../utils/logger.dart';
import '../attachments/document_input.dart';
import '../attachments/managed_attachment_copies.dart';
import '../file_tools/file_tool_write_service.dart';
import '../workspace/workspace_binding_service.dart';

typedef WorkspaceDocumentRootResolver = Future<Directory> Function();
typedef WorkspaceDocumentWorkspaceIdResolver = Future<String?> Function();

/// Result of persisting an uploaded document file into workspace storage.
class StoredWorkspaceDocument {
  const StoredWorkspaceDocument({
    required this.localId,
    required this.agentPath,
    required this.byteSize,
  });

  final String localId;
  final String agentPath;
  final int byteSize;
}

/// Persists uploaded document bytes under
/// `/workspaces/<workspaceId>/attachments/documents/<localId>_<fileName>`
/// with strict path-segment validation, symlink rejection, and atomic
/// exclusive creation.
class WorkspaceDocumentStorage {
  WorkspaceDocumentStorage({
    required WorkspaceDocumentRootResolver resolveRootDirectory,
    WorkspaceDocumentWorkspaceIdResolver? resolveWorkspaceId,
    WorkspaceBindingService? workspaceBindingService,
  })  : _resolveRootDirectory = resolveRootDirectory,
        _resolveWorkspaceId = resolveWorkspaceId ?? _defaultWorkspaceIdResolver,
        _workspaceBindingService =
            workspaceBindingService ?? WorkspaceBindingService();

  static const String _tag = 'WorkspaceDocumentStorage';
  static const String _folder = 'documents';
  static int _collisionSequence = 0;

  final WorkspaceDocumentRootResolver _resolveRootDirectory;
  final WorkspaceDocumentWorkspaceIdResolver _resolveWorkspaceId;
  final WorkspaceBindingService _workspaceBindingService;

  /// Binds storage to the owning conversation workspace even if the active
  /// conversation changes mid-operation.
  WorkspaceDocumentStorage forWorkspace(
    WorkspaceDocumentWorkspaceIdResolver resolve,
  ) =>
      WorkspaceDocumentStorage(
        resolveRootDirectory: _resolveRootDirectory,
        resolveWorkspaceId: resolve,
        workspaceBindingService: _workspaceBindingService,
      );

  /// Persists raw document [bytes] into workspace-scoped attachment storage.
  Future<StoredWorkspaceDocument> persistBytes({
    required String localId,
    required String fileName,
    required List<int> bytes,
  }) async {
    if (bytes.isEmpty) {
      throw ArgumentError('document bytes must not be empty');
    }
    if (bytes.length > DocumentInput.maxBytes) {
      throw const FormatException('Document exceeds the 12 MiB storage limit');
    }

    final root = await _resolveRootDirectory();
    final workspace = _workspaceBindingService
        .resolveWorkspaceId(await _resolveWorkspaceId());
    if (![workspace.workspaceId, localId, fileName]
        .every(ManagedAttachmentCopies.validSegment)) {
      throw const FormatException('Invalid document attachment name');
    }

    Future<StoredWorkspaceDocument> save(String candidateId) {
      final agentPath =
          '${workspace.fileRoot}/attachments/$_folder/${candidateId}_$fileName';
      return _withValidatedDocumentFile(
        root,
        agentPath,
        action: (file) async {
          await file.create(exclusive: true);
          try {
            await file.writeAsBytes(bytes, flush: true);
          } catch (_) {
            try {
              await file.delete();
            } on FileSystemException {
              Logger.w(_tag, 'Could not remove partial document');
            }
            rethrow;
          }
          return StoredWorkspaceDocument(
            localId: candidateId,
            agentPath: agentPath,
            byteSize: bytes.length,
          );
        },
      );
    }

    var candidateId = localId;
    for (var attempt = 0; attempt < 5; attempt++) {
      try {
        return await save(candidateId);
      } on PathExistsException {
        _collisionSequence++;
        candidateId =
            '${DateTime.now().microsecondsSinceEpoch}_${_collisionSequence}_$localId';
      }
    }
    return save(candidateId);
  }

  /// Persists [bytes] for a [ChatAttachment] of kind `document` and returns the
  /// updated attachment pointing to the saved workspace agent path.
  Future<ChatAttachment> persistAttachment({
    required ChatAttachment attachment,
    required List<int> bytes,
  }) async {
    if (attachment.kind != ChatAttachmentKind.document) {
      throw ArgumentError('attachment.kind must be ChatAttachmentKind.document');
    }
    final stored = await persistBytes(
      localId: attachment.localId,
      fileName: attachment.fileName,
      bytes: bytes,
    );
    return attachment.copyWith(
      localId: stored.localId,
      localPath: stored.agentPath,
      byteSize: stored.byteSize,
      status: ChatAttachmentStatus.ready,
      updatedAt: DateTime.now(),
    );
  }

  static Future<T> _withValidatedDocumentFile<T>(
    Directory root,
    String agentPath, {
    required Future<T> Function(File) action,
  }) {
    final parts = agentPath.split('/');
    if (parts.length != 6 ||
        parts.first.isNotEmpty ||
        parts[1] != 'workspaces' ||
        parts[3] != 'attachments' ||
        parts[4] != _folder ||
        parts.skip(1).any((segment) => !ManagedAttachmentCopies.validSegment(segment))) {
      throw const FormatException('Invalid document attachment path');
    }
    final file = File(p.joinAll([root.path, ...parts.skip(1)]));
    return FileToolWriteService.withHostFileLock(file.path, () async {
      var parent = root;
      await parent.create(recursive: true);
      for (final segment in [null, ...parts.sublist(1, 5)]) {
        if (segment != null) {
          parent = Directory(p.join(parent.path, segment));
        }
        final type =
            await FileSystemEntity.type(parent.path, followLinks: false);
        if (type == FileSystemEntityType.notFound) {
          await parent.create();
        } else if (type != FileSystemEntityType.directory) {
          throw const FileSystemException('Invalid document directory');
        }
      }
      return action(file);
    });
  }

  static Future<String?> _defaultWorkspaceIdResolver() async => null;
}
