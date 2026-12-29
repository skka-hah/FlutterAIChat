import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../models/artifact/artifact_turn_projection.dart';
import '../models/artifact/artifact_type.dart';
import '../models/chat/chat_attachment.dart';
import '../models/chat_message.dart';
import '../models/response/message_content_type.dart';
import '../models/tool/tool_result.dart';
import '../storage/local_chat_history.dart';
import 'artifact/artifact_turn_resolver.dart';
import 'application/application_lifecycle.dart';
import 'file_tools/file_tool_models.dart';
import 'file_tools/file_tool_path_policy.dart';
import 'file_tools/file_tool_root_service.dart';
import 'workspace/workspace_display_path.dart';

/// Metadata for reopening an existing visual without loading its source.
typedef ConversationVisual = ({
  String id,
  ArtifactType type,
  String? callId,
  int creationMessageId,
});

/// A persisted attachment or a file produced in this conversation.
/// Only the display name is suitable for presentation and export.
class ConversationFile {
  const ConversationFile._({
    required this.name,
    required this.updatedAt,
    required this.messageId,
    required this.uploaded,
    this.agentPath,
    this.visual,
    this.application,
    this.attachment,
    FileToolVersionSnapshot? version,
  }) : _version = version;

  final FileToolVersionSnapshot? _version;

  /// User-facing title with extension, without any storage prefix.
  final String name;

  /// Last operation in the conversation affecting this entry.
  final DateTime updatedAt;

  /// The message that supplied this version.
  final int messageId;

  /// Whether this is an attachment sent by the user.
  final bool uploaded;

  /// Internal, validated path of a tool output. Never a device path.
  final String? agentPath;

  /// Rendering identity for a saved interactive page or SVG.
  final ConversationVisual? visual;

  /// Original creation result for this application's current source file.
  /// Edits retain identity and grants. Deletion removes the association.
  final ArtifactTurnProjection? application;

  /// Existing attachment reference, including text-only document extracts.
  final ChatAttachment? attachment;

  /// Document uploads retain the text seen by the model, not the original.
  bool get isExtract => attachment?.kind == ChatAttachmentKind.document;

  /// Only actual images use the gallery and its save/share actions.
  bool get isImage => attachment?.kind == ChatAttachmentKind.image;

  /// Read only on explicit open or export. Never follow a link outside the
  /// recorded location, including a link in a parent directory.
  Future<Uint8List> readBytes(FileToolRootService? root,
      {int? maxBytes}) async {
    final path = agentPath;
    if (root == null || path == null) throw StateError('File unavailable');
    final resolved = FileToolPathPolicy(rootService: root)
        .normalizeSandboxPath(path, cwd: '/');
    if (!resolved.isValid || resolved.agentPath != path) {
      throw StateError('Invalid file location');
    }
    final file = root.resolveFile(resolved.relativePath!);
    final base = await root.rootDirectory.resolveSymbolicLinks();
    final actual = await file.resolveSymbolicLinks();
    if (!p.equals(actual, p.join(base, resolved.relativePath!))) {
      throw const FileSystemException('File location changed');
    }
    if (maxBytes != null && await file.length() > maxBytes) {
      throw const FileSystemException('File too large');
    }
    final bytes = await file.readAsBytes();
    // An older shared location may have been overwritten by another chat.
    // Do not open or export that replacement as this conversation's file.
    // Match the file tools' stat precision. File.lastModified can truncate
    // fractional seconds on Apple platforms, even for an unchanged file.
    final version = _version;
    if (version != null &&
        (bytes.length != version.sizeBytes ||
            (await file.stat()).modified.millisecondsSinceEpoch !=
                version.modifiedAtMillis)) {
      throw const FileSystemException('File version changed');
    }
    return bytes;
  }
}

bool _isFilePath(String path) {
  final parts = path.split('/');
  return parts.length >= 4 &&
      parts.first.isEmpty &&
      parts[1] == 'workspaces' &&
      !path.contains('\\') &&
      !path.contains('\x00') &&
      !parts.skip(2).any((s) => s.isEmpty || s == '.' || s == '..');
}

const _artifactToolNames = {
  'create_visualization',
  'create_application',
  'Write',
  'Edit',
  'Delete',
};
const _fileToolNames = {..._artifactToolNames, 'generate_image'};

/// A persisted row that can change the conversation's file list.
bool affectsConversationFiles(ChatMessage message) {
  if (message.isUser) return message.attachments.isNotEmpty;
  if (!_isFileToolResult(message)) return false;
  final payload = message.payloadJson!;
  final tool = payload['toolName'];
  if (tool == 'generate_image') return true;
  final data = payload['data'];
  final source = tool == 'create_visualization' || tool == 'create_application';
  final path = data is Map ? data[source ? 'sourcePath' : 'filePath'] : null;
  return path is String && _isFilePath(path);
}

bool _isFileToolResult(ChatMessage message) =>
    message.isAssistant &&
    message.contentType == MessageContentType.toolResult &&
    message.payloadJson?['status'] == ToolExecutionStatus.success.name &&
    _fileToolNames.contains(message.payloadJson?['toolName']);

typedef _FileOperation = ({ChatMessage message, ToolResult result});

Stream<_FileOperation> _fileOperations(
  LocalChatHistory history,
  int groupId, {
  Set<String> payloadValues = const {},
  Set<String> toolNames = _fileToolNames,
  bool Function()? cancelled,
}) async* {
  await for (final row in history.historyToolResults(
    groupId,
    toolNames: toolNames,
    payloadValues: payloadValues,
  )) {
    if (cancelled?.call() == true) return;
    final message = ChatMessage.fromMap(row);
    if (!affectsConversationFiles(message)) continue;
    final result = ToolResult.fromJson(message.payloadJson!);
    if (!result.isSkipped) yield (message: message, result: result);
  }
}

/// Local history is the source of ownership. Multiple conversations can
/// share one storage directory, and the timeline only loads a recent page.
Future<List<ConversationFile>> loadConversationFiles(
  LocalChatHistory history,
  int groupId, {
  bool Function()? cancelled,
  bool artifactsOnly = false,
}) async {
  if ((await history.getGroupById(groupId))?.isLocal != true) return const [];
  final operations = <_FileOperation>[];
  final generated = <int>{};
  await for (final operation in _fileOperations(history, groupId,
      toolNames: artifactsOnly ? _artifactToolNames : _fileToolNames,
      cancelled: cancelled)) {
    if (operation.result.toolName == 'generate_image') {
      generated.add(operation.message.id!);
    } else {
      operations.add(operation);
    }
  }
  if (cancelled?.call() == true) return const [];
  final lifecycle = ApplicationLifecycle.resolve(
      operations.map((op) => op.message).toList(), groupId);
  final files =
      _replayFileOperations(operations, groupId, lifecycle: lifecycle);
  if (artifactsOnly) {
    // The library never needs attachment rows or source bytes. Older app
    // versions remain accessible through the original conversation's files.
    return files.values.where((file) {
      if (file.visual != null) return true;
      final app = file.application;
      if (app == null) return false;
      final current = lifecycle.instances[app.instanceId];
      return current?.applicationState == ApplicationEntryState.current &&
          current?.sourcePath == file.agentPath &&
          current?.sourceMessageId == file.messageId;
    }).toList();
  }
  final attachments = <String, ConversationFile>{};
  for (final row in await history.conversationAttachmentRows(groupId)) {
    if (cancelled?.call() == true) return const [];
    final id = row['message_id'] as int;
    final uploaded = row['owner_role'] == MessageRole.user.name;
    if (!uploaded && !generated.contains(id)) continue;
    final item = ChatAttachment.fromDatabaseMap(row);
    final path = item.localPath;
    if (path != null && path.isNotEmpty && !_isFilePath(path)) continue;
    attachments[item.localId] = ConversationFile._(
      name: p.posix.basename(item.fileName),
      attachment: item,
      updatedAt:
          DateTime.fromMillisecondsSinceEpoch(row['owner_timestamp'] as int),
      messageId: id,
      uploaded: uploaded,
    );
  }
  return [...files.values, ...attachments.values]..sort((a, b) {
      final time = b.updatedAt.compareTo(a.updatedAt);
      return time != 0 ? time : b.messageId.compareTo(a.messageId);
    });
}

/// Revalidate one previously saved application at the point of execution.
/// A single path includes parent directory deletions and same-path rewrites.
Future<ConversationFile?> loadConversationApplication(
  LocalChatHistory history, {
  required int groupId,
  required String sourcePath,
  required String instanceId,
  bool Function()? cancelled,
}) async {
  if (!_isFilePath(sourcePath) ||
      (await history.getGroupById(groupId))?.isLocal != true) {
    return null;
  }
  final directory = p.posix.dirname(sourcePath);
  final operations = await _fileOperations(
    history,
    groupId,
    payloadValues: {sourcePath, directory},
    cancelled: cancelled,
  ).toList();
  if (cancelled?.call() == true) return null;
  final file = _replayFileOperations(operations, groupId,
      onlyPath: sourcePath)[sourcePath];
  return file?.application?.instanceId == instanceId ? file : null;
}

Map<String, ConversationFile> _replayFileOperations(
  List<_FileOperation> operations,
  int groupId, {
  ApplicationLifecycle? lifecycle,
  String? onlyPath,
}) {
  final files = <String, ConversationFile>{};
  for (final (:message, :result) in operations) {
    final data = result.data;
    final visual = result.toolName == 'create_visualization';
    final app = result.toolName == 'create_application';
    final path = data[visual || app ? 'sourcePath' : 'filePath'];
    if (path is! String || !_isFilePath(path)) continue;
    if (onlyPath != null &&
        path != onlyPath &&
        (result.toolName != 'Delete' || !p.posix.isWithin(path, onlyPath))) {
      continue;
    }
    if (result.toolName == 'generate_image') continue;
    if (result.toolName == 'Delete') {
      files.removeWhere((key, _) => key == path || p.posix.isWithin(path, key));
      continue;
    }
    final previous = files[path];
    var name = previous?.name ?? p.posix.basename(path);
    var metadata = previous?.visual;
    var application = previous?.application;
    if (visual || app) {
      final id = data['artifactId'];
      if (id is! String || id.isEmpty) continue;
      final type = ArtifactTypeX.fromWireValue(data['type']?.toString() ?? '');
      if (app) {
        application = ArtifactTurnResolver.savedApplication(
          message: message,
          result: result,
          groupId: groupId,
          turnId: '${groupId}_${message.id}',
        );
        if (application == null) continue;
        final current = lifecycle?.instances[application.instanceId];
        if (current != null) {
          application = application.withApplicationEntry(
            turnId: application.turnId,
            messageId: application.sourceMessageId,
            time: application.createdAt,
            isUpdate: false,
            state: current.applicationState,
            replacement: current.replacement,
          );
        }
        metadata = null;
      } else {
        metadata = (
          id: id,
          type: type,
          callId: result.providerCallId,
          creationMessageId: message.id!,
        );
        application = null;
      }
      final title = workspaceDisplayPath(data['title']?.toString().trim() ?? '')
          .replaceAll(RegExp(r'[\r\n]+'), ' ');
      if (title.isNotEmpty) {
        final extension =
            application?.applicationRuntime.extension ?? '.${type.wireValue}';
        name = title.toLowerCase().endsWith(extension)
            ? title
            : '$title$extension';
      }
    }
    files[path] = ConversationFile._(
      name: name,
      version: switch (data['fileVersion']) {
        {
          'sizeBytes': final int bytes,
          'modifiedAtMillis': final int modified
        } =>
          FileToolVersionSnapshot(sizeBytes: bytes, modifiedAtMillis: modified),
        _ => null,
      },
      updatedAt: message.timestamp,
      messageId: message.id!,
      agentPath: path,
      visual: metadata,
      application: application,
      uploaded: false,
    );
  }
  return files;
}
