import '../../models/artifact/artifact_record.dart';
import '../../models/artifact/artifact_type.dart';
import '../../models/tool/localized_tool_text.dart';
import '../../models/tool/tool_argument_property.dart';
import '../../models/tool/tool_result.dart';
import '../../repositories/artifact_repository.dart';
import '../../services/artifact/artifact_file_storage_service.dart';
import '../../services/artifact/artifact_source_sanitizer.dart';
import '../core/tool_execution_context.dart';

/// Saves an editable source file and updates the latest index for its group.
/// Earlier deliveries always refer to the distinct path returned by storage.
class ArtifactSourcePublisher {
  const ArtifactSourcePublisher({
    required this.artifactRepository,
    required this.fileStorageService,
    this.sanitizer = const ArtifactSourceSanitizer(),
  });

  /// Index of the newest creation under each model-supplied ID.
  final ArtifactRepository artifactRepository;

  /// Allocates a new file even for repeated IDs.
  final ArtifactFileStorageService fileStorageService;

  /// Validates the fragment before workspace promotion or disk writes.
  final ArtifactSourceSanitizer sanitizer;

  /// The ID is a filename hint, never an application data key.
  static const idRule =
      'Stable kebab-case identifier, 1–40 characters using a–z, 0–9 and hyphens.';

  /// Common filename constraints for both types of authored output.
  static const idProperty = ToolArgumentProperty.string(
    description: idRule,
    localizedDescription: LocalizedToolText(
      english: idRule,
      chinese: '稳定的 kebab-case 标识，限 1 至 40 个小写英文字母、数字或连字符。',
    ),
  );

  /// Reject path separators and traversal before handing an ID to storage.
  static bool validId(String value) =>
      RegExp(r'^[a-z0-9-]{1,40}$').hasMatch(value.trim());

  /// Publish only the saved reference and host-selected metadata, never source.
  Future<ToolResult> publish(
    ToolExecutionContext context, {
    required ArtifactType type,
    required String source,
    String? replacesInstanceId,
    ({String instanceId, String description, List<String> uses})? application,
  }) async {
    final toolName = context.toolName;
    final label = application == null ? '可视化' : '应用';
    final artifactId = context.arguments['id'] as String;
    final title = context.arguments['title'] as String;
    final sanitized = sanitizer.sanitize(source, toolName: toolName);
    if (!sanitized.isValid) {
      return ToolResult(
        toolName: toolName,
        status: ToolExecutionStatus.failure,
        summary: '创建$label失败',
        data: {
          'artifactId': artifactId,
          'reason': sanitized.errorCode ?? 'invalid_source',
          if (sanitized.correction != null) 'message': sanitized.correction,
        },
        errorMessage: sanitized.errorCode ?? 'invalid_source',
      );
    }

    final transition = context.workspace?.isDefault == true
        ? await context.hostAdapters.workspace
            ?.ensureWorkspaceForLongLivedOutput(
            context.groupId,
          )
        : null;
    final created = await fileStorageService.saveArtifactSource(
      groupId: context.groupId,
      artifactId: artifactId,
      title: title,
      type: type,
      source: sanitized.sanitizedSource,
      warnings: sanitized.warnings,
      independentPath: application != null,
    );

    await artifactRepository.upsertRecord(
      ArtifactRecord(
        artifactId: artifactId,
        groupId: context.groupId,
        title: title,
        type: type,
        sourcePath: created.sourcePath,
        originTurnId: 0,
        createdAt: context.now,
        lastUpdatedAt: context.now,
      ),
    );

    return ToolResult(
      toolName: toolName,
      status: ToolExecutionStatus.success,
      summary: '已创建$label：$artifactId',
      data: {
        ...created.toJson(),
        if (application != null) ...{
          // Host-issued namespace, user-facing purpose and declared modules.
          'instanceId': application.instanceId,
          'description': application.description,
          'uses': application.uses,
          if (replacesInstanceId != null)
            'replacesInstanceId': replacesInstanceId,
        },
        if (transition != null) 'workspaceId': transition.workspace.workspaceId,
        if ((transition?.reminderMessage ?? '').isNotEmpty)
          'workspaceChangeReminder': transition!.reminderMessage,
        'message': '已创建$label：$artifactId\nsourcePath：${created.sourcePath}',
      },
    );
  }
}
