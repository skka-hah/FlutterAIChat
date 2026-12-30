import '../../models/artifact/application_runtime.dart';
import '../../models/artifact/artifact_create_result.dart';
import '../../models/artifact/artifact_record.dart';
import '../../models/artifact/artifact_type.dart';
import '../../models/tool/localized_tool_text.dart';
import '../../models/tool/tool_argument_property.dart';
import '../../models/tool/tool_result.dart';
import '../../repositories/artifact_repository.dart';
import '../../services/application/application_react_compiler.dart';
import '../../services/application/application_source_path.dart';
import '../../services/application/application_store.dart';
import '../../services/artifact/artifact_file_storage_service.dart';
import '../../services/artifact/artifact_source_sanitizer.dart';
import '../../services/file_tools/file_tool_write_service.dart';
import '../core/tool_execution_context.dart';

/// Saves an editable source file and updates the latest index for its group.
/// Earlier deliveries always refer to the distinct path returned by storage.
class ArtifactSourcePublisher {
  const ArtifactSourcePublisher({
    required this.artifactRepository,
    required this.fileStorageService,
    this.sanitizer = const ArtifactSourceSanitizer(),
    this.compileReact = compileApplicationReact,
    this.active = _active,
  });

  /// Index of the newest creation under each model-supplied ID.
  final ArtifactRepository artifactRepository;

  /// Allocates a new file even for repeated IDs.
  final ArtifactFileStorageService fileStorageService;

  /// Validates the fragment before workspace promotion or disk writes.
  final ArtifactSourceSanitizer sanitizer;

  /// Compile JSX in the isolated host, with a fake available to contract tests.
  final Future<String> Function(String source) compileReact;

  /// Owning execution must still be current after asynchronous compilation.
  final bool Function() active;

  static bool _active() => true;

  ApplicationStore get _applications =>
      ApplicationStore.forSandbox(fileStorageService.rootDirectory);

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
    ({
      String instanceId,
      String description,
      List<String> uses,
      ApplicationRuntime runtime,
    })? application,
  }) async {
    final toolName = context.toolName;
    final cancellation = context.isCancellationRequested;
    if (cancellation?.call() == true) {
      return ToolResult.notExecutedAfterStop(toolName: toolName);
    }
    final label = application == null ? '可视化' : '应用';
    final artifactId = context.arguments['id'] as String;
    final title = context.arguments['title'] as String;
    final react = application?.runtime == ApplicationRuntime.react18;
    final sanitized =
        react ? null : sanitizer.sanitize(source, toolName: toolName);
    if (sanitized != null && !sanitized.isValid) {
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

    if (react) {
      try {
        _checkActive();
        final script = await compileReact(source);
        _checkActive();
        await _applications.saveBuild(context.groupId, application!.instanceId,
            application.runtime.wireValue, source, script,
            active: active);
        _checkActive();
      } on ApplicationReactCompileException catch (error) {
        if (error.code == 'cancelled' && cancellation?.call() == true) {
          return ToolResult.notExecutedAfterStop(toolName: toolName);
        }
        return applicationCompilationFailure(toolName, error);
      }
    }

    if (cancellation?.call() == true) {
      return ToolResult.notExecutedAfterStop(toolName: toolName);
    }
    final transition = context.workspace?.isDefault == true
        ? await context.hostAdapters.workspace
            ?.ensureWorkspaceForLongLivedOutput(
            context.groupId,
          )
        : null;
    final ArtifactCreateResult created;
    try {
      created = await fileStorageService.saveArtifactSource(
        groupId: context.groupId,
        artifactId: artifactId,
        title: title,
        type: type,
        source: sanitized?.sanitizedSource ?? source,
        warnings: sanitized?.warnings ?? const [],
        independentPath: application != null,
        applicationRuntime: application?.runtime,
        commitGuard: () {
          if (cancellation?.call() == true) {
            throw const FileToolWriteCancelled();
          }
          if (react) _checkActive();
        },
      );
    } on FileToolWriteCancelled {
      return ToolResult.notExecutedAfterStop(toolName: toolName);
    } on ApplicationReactCompileException catch (error) {
      if (error.code == 'cancelled' && cancellation?.call() == true) {
        return ToolResult.notExecutedAfterStop(toolName: toolName);
      }
      return applicationCompilationFailure(toolName, error);
    }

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
          if (application.runtime != ApplicationRuntime.html)
            'runtime': application.runtime.wireValue,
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

  /// Called under the file write lock. A failed compile leaves the old file intact.
  Future<void Function()?> prepareApplicationWrite(
      int groupId, String path, String? previousSource, String source) async {
    if (!isManagedReactApplicationSource(path)) return null;
    final lifecycle = await artifactRepository.applicationLifecycle(groupId);
    final application = lifecycle.currentAtPath(path);
    if (previousSource == null ||
        application?.applicationRuntime != ApplicationRuntime.react18) {
      throw const ApplicationReactCompileException('react_edit_unavailable',
          'Open the conversation that owns this active React application to edit it.');
    }
    _checkActive();
    final script = await compileReact(source);
    _checkActive();
    await _applications.saveBuild(groupId, application!.instanceId!,
        application.applicationRuntime.wireValue, source, script,
        previousSource: previousSource, active: active);
    _checkActive();
    return _checkActive;
  }

  void _checkActive() {
    if (!active()) {
      throw const ApplicationReactCompileException(
          'cancelled', 'The owning execution has ended.');
    }
  }
}

/// Pass a bounded compiler diagnostic to the model so it can correct JSX.
ToolResult applicationCompilationFailure(
  String toolName,
  ApplicationReactCompileException error, {
  String? path,
}) =>
    ToolResult(
      toolName: toolName,
      status: ToolExecutionStatus.failure,
      summary: 'React 应用编译失败',
      errorMessage: error.code,
      data: {
        'message': error.message,
        if (error.line != null) 'line': error.line,
        if (error.column != null) 'column': error.column,
        if (path != null) 'filePath': path,
      },
    );
