import '../../models/artifact/application_display.dart';
import '../../models/artifact/application_runtime.dart';
import '../../models/artifact/artifact_turn_projection.dart';
import '../../models/artifact/artifact_type.dart';
import '../../models/chat_message.dart';
import '../../models/response/message_content_type.dart';
import '../../models/tool/tool_result.dart';
import 'application_source_path.dart';
import 'capabilities.dart';

/// Validate the host-issued identity in a successful creation result.
abstract final class ApplicationCreationProjection {
  /// Recover the same host-issued identity in the timeline and file list.
  /// Read the runtime from the creation result before opening the source.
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
    final runtime = ApplicationRuntime.fromSaved(data['runtime']);
    if (!ApplicationCapabilities.isValidInstanceId(instance) ||
        id is! String ||
        id.trim().isEmpty ||
        title is! String ||
        title.trim().isEmpty ||
        data['type'] != 'html' ||
        runtime == null ||
        !isApplicationSourcePath(path, runtime: runtime)) {
      return null;
    }
    final description = data['description'];
    final uses = data['uses'];
    return ArtifactTurnProjection(
      artifactId: id,
      turnId: turnId,
      groupId: groupId,
      instanceId: instance as String,
      applicationRuntime: runtime,
      applicationDisplayMode:
          ApplicationDisplayMode.fromSaved(data['display']),
      applicationOrientation:
          ApplicationOrientation.fromSaved(data['orientation']),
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
}
