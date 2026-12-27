import '../../models/artifact/artifact_turn_projection.dart';
import '../../models/artifact/artifact_type.dart';
import '../../models/chat_message.dart';
import '../../models/response/message_content_type.dart';
import '../../models/tool/tool_result.dart';
import '../application/application_source_path.dart';
import '../application/capabilities.dart';
import 'artifact_file_storage_service.dart';

typedef _SavedSource = ({ArtifactSourceVersion version, String source});

class ArtifactTurnResolver {
  ArtifactTurnResolver({
    required ArtifactFileStorageService fileStorageService,
  }) : _fileStorageService = fileStorageService;

  final ArtifactFileStorageService _fileStorageService;

  // Keep only recent documents in the selected history. The second limit
  // bounds retained strings to at most 8 MiB of UTF-16 content.
  static const _maxDocuments = 128;
  static const _maxCodeUnits = 4 * 1024 * 1024;
  int? _groupId;
  Map<String, _SavedSource> _sources = {};

  /// Recover the same host-issued identity in the timeline and file list.
  /// Never read application source or use declarations in the HTML here.
  static ArtifactTurnProjection? savedApplication({
    required ChatMessage message,
    required ToolResult result,
    required int groupId,
    required String turnId,
  }) {
    if (!message.isAssistant ||
        message.contentType != MessageContentType.toolResult ||
        result.toolName != 'create_application' ||
        result.status != ToolExecutionStatus.success ||
        result.isSkipped) {
      return null;
    }
    final data = result.data;
    final instance = data['instanceId'];
    final id = data['artifactId'];
    final path = data['sourcePath'];
    final title = data['title'];
    if (!ApplicationCapabilities.isValidInstanceId(instance) ||
        id is! String ||
        id.trim().isEmpty ||
        title is! String ||
        title.trim().isEmpty ||
        data['type'] != 'html' ||
        !isApplicationSourcePath(path)) {
      return null;
    }
    final description = data['description'];
    final uses = data['uses'];
    return ArtifactTurnProjection(
      artifactId: id,
      turnId: turnId,
      groupId: groupId,
      instanceId: instance as String,
      title: title.trim(),
      description: description is String ? description.trim() : null,
      uses: uses is List
          ? List.unmodifiable(
              ApplicationCapabilities.declared(uses.whereType<String>()))
          : const [],
      type: ArtifactType.html,
      providerCallId: result.providerCallId,
      sourcePath: path as String,
      source: null,
      sourceMessageId: message.id,
      createdAt: message.timestamp,
      updatedAt: message.timestamp,
    );
  }

  List<ArtifactTurnProjection> resolve({
    required List<ChatMessage> messages,
    required int? groupId,
  }) {
    // Use the previous snapshot for lookups until this pass finishes. When
    // earlier pages arrive, old files must not evict the entire recent page
    // before we get a chance to reuse it.
    final previous =
        groupId == _groupId ? _sources : const <String, _SavedSource>{};
    _groupId = groupId;
    _sources = {};
    if (groupId == null || messages.isEmpty) {
      return const <ArtifactTurnProjection>[];
    }

    var retained = 0;
    String? sourceFor(String sourcePath) {
      final resolved = _sources[sourcePath];
      if (resolved != null) return resolved.source;
      try {
        final version = _fileStorageService.sourceVersionSync(sourcePath);
        final saved = previous[sourcePath];
        final source = saved != null && saved.version == version
            ? saved.source
            : _fileStorageService.readArtifactSourceSync(sourcePath);
        if (version != null && source.length <= _maxCodeUnits) {
          _sources[sourcePath] = (version: version, source: source);
          retained += source.length;
          while (_sources.length > _maxDocuments || retained > _maxCodeUnits) {
            retained -= _sources.remove(_sources.keys.first)!.source.length;
          }
        }
        return source;
      } catch (_) {
        return null;
      }
    }

    final sortedMessages = [...messages]..sort(compareChatMessagesForTimeline);
    final occurrences = <ArtifactTurnProjection>[];
    var currentTurnId = '';
    var fallbackUserIndex = 0;

    for (final message in sortedMessages) {
      if (message.isUser) {
        fallbackUserIndex += 1;
        currentTurnId = _buildTurnId(
          groupId: groupId,
          messageId: message.id,
          fallbackIndex: fallbackUserIndex,
        );
        continue;
      }

      currentTurnId = currentTurnId.isEmpty
          ? _buildTurnId(
              groupId: groupId,
              messageId: message.id,
              fallbackIndex: fallbackUserIndex + 1,
            )
          : currentTurnId;

      if (message.contentType != MessageContentType.toolResult) {
        continue;
      }

      final payload = message.payloadJson;
      if (payload == null) {
        continue;
      }
      final result = ToolResult.fromJson(payload);
      if (result.status != ToolExecutionStatus.success) {
        continue;
      }

      if (result.toolName == 'create_application') {
        final application = savedApplication(
          message: message,
          result: result,
          groupId: groupId,
          turnId: currentTurnId,
        );
        if (application != null) occurrences.add(application);
      } else if (result.toolName == 'create_visualization') {
        final sourcePath = (result.data['sourcePath'] ?? '').toString().trim();
        final artifactId = (result.data['artifactId'] ?? '').toString().trim();
        final title = (result.data['title'] ?? artifactId).toString().trim();
        final type = ArtifactTypeX.fromWireValue(
          (result.data['type'] ?? 'html').toString(),
        );
        if (sourcePath.isEmpty || artifactId.isEmpty) {
          continue;
        }

        occurrences.add(
          ArtifactTurnProjection(
            artifactId: artifactId,
            turnId: currentTurnId,
            title: title,
            type: type,
            providerCallId: result.providerCallId,
            sourcePath: sourcePath,
            source: sourceFor(sourcePath),
            sourceMessageId: message.id,
            createdAt: message.timestamp,
            updatedAt: message.timestamp,
          ),
        );
      }
    }

    final projections = occurrences;
    projections.sort((left, right) {
      final turnOrder = left.createdAt.compareTo(right.createdAt);
      if (turnOrder != 0) {
        return turnOrder;
      }
      return left.artifactId.compareTo(right.artifactId);
    });
    return projections;
  }

  String _buildTurnId({
    required int? groupId,
    required int? messageId,
    required int fallbackIndex,
  }) {
    return '${groupId ?? 0}_${messageId ?? 'user_$fallbackIndex'}';
  }
}
