import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../models/artifact/application_display.dart';
import '../../models/chat_message.dart';
import '../../models/tool/localized_tool_text.dart';
import '../../models/tool/tool_argument_property.dart';
import '../../models/tool/tool_argument_schema.dart';
import '../../models/tool/tool_definition.dart';
import '../../models/tool/tool_result.dart';
import '../../repositories/artifact_repository.dart';
import '../../services/application/application_headless_inspector.dart';
import '../../services/application/application_react_compiler.dart';
import '../../services/application/application_source_path.dart';
import '../../services/application/application_store.dart';
import '../../services/application/capabilities.dart';
import '../../services/artifact/artifact_file_storage_service.dart';
import '../../services/artifact/artifact_source_sanitizer.dart';
import '../../services/file_tools/file_tool_path_policy.dart';
import '../../services/file_tools/file_tool_root_service.dart';
import '../core/tool_argument_resolution.dart';
import '../core/tool_execution_context.dart';
import '../core/tool_handler.dart';
import 'artifact_source_publisher.dart';

typedef ApplicationHeadlessInspectorRunner
    = Future<ApplicationHeadlessInspectionOutcome> Function(
  ApplicationHeadlessInspectionRequest request, {
  bool Function()? isCancelled,
});

/// Mounts an application owned by the current conversation inside an isolated
/// headless WebView to verify rendering, layout, interaction steps, and runtime
/// errors without touching persisted user data or device hardware.
class InspectApplicationToolHandler extends ToolHandler {
  InspectApplicationToolHandler({
    required ArtifactRepository artifactRepository,
    required ArtifactFileStorageService fileStorageService,
    Future<Set<String>> Function()? availableModules,
    ApplicationReactCompiler compileReact = compileApplicationReact,
    ApplicationHeadlessInspectorRunner? inspector,
  })  : _artifactRepository = artifactRepository,
        _fileStorageService = fileStorageService,
        _availableModules = availableModules,
        _compileReact = compileReact,
        _inspector = inspector ?? ApplicationHeadlessInspector().inspect;

  static const int maxActions = 6;
  static const int maxWaitMs = 1500;
  static const double _maxCoordinate = 10000;
  static const int _maxTargetLength = 200;
  static const int _maxValueLength = 1000;

  final ArtifactRepository _artifactRepository;
  final ArtifactFileStorageService _fileStorageService;
  final Future<Set<String>> Function()? _availableModules;
  final ApplicationReactCompiler _compileReact;
  final ApplicationHeadlessInspectorRunner _inspector;

  ApplicationStore get _store =>
      ApplicationStore.forSandbox(_fileStorageService.rootDirectory);

  @override
  ToolDefinition get definition => const ToolDefinition(
        name: 'inspect_application',
        title: 'Inspect Application',
        localizedTitle: LocalizedToolText(
          english: 'Inspect Application',
          chinese: '检查应用',
        ),
        descriptionForModel: _englishDescription,
        localizedDescriptionForModel: LocalizedToolText(
          english: _englishDescription,
          chinese: _chineseDescription,
        ),
        supportedPlatforms: ['android', 'ios'],
        isConcurrencySafe: false,
        argumentSchema: ToolArgumentSchema(
          properties: {
            'source_path': ToolArgumentProperty.string(
              description:
                  'Exact saved sourcePath of an active application created in this conversation.',
              localizedDescription: LocalizedToolText(
                english:
                    'Exact saved sourcePath of an active application created in this conversation.',
                chinese: '本对话中已创建的当前应用的完整 sourcePath。',
              ),
            ),
            'actions': ToolArgumentProperty(
              type: 'array',
              maxItems: maxActions,
              description:
                  'Optional list of up to 6 UI interaction steps to run before collecting the inspection report.',
              localizedDescription: LocalizedToolText(
                english:
                    'Optional list of up to 6 UI interaction steps to run before collecting the inspection report.',
                chinese: '可选，采集自检报告前顺序执行的最多 6 步界面交互操作。',
              ),
              items: ToolArgumentProperty(
                type: 'object',
                description:
                    'One interaction step: tap, input, drag, or wait.',
                localizedDescription: LocalizedToolText(
                  english: 'One interaction step: tap, input, drag, or wait.',
                  chinese: '单步交互：tap、input、drag 或 wait。',
                ),
                properties: {
                  'type': ToolArgumentProperty.string(
                    enumValues: _actionTypes,
                    description: 'Action kind: tap, input, drag, or wait.',
                    localizedDescription: LocalizedToolText(
                      english: 'Action kind: tap, input, drag, or wait.',
                      chinese: '操作类型：tap、input、drag 或 wait。',
                    ),
                  ),
                  'target': ToolArgumentProperty.string(
                    description:
                        'CSS selector or visible button/input label for tap, input, or drag.',
                    localizedDescription: LocalizedToolText(
                      english:
                          'CSS selector or visible button/input label for tap, input, or drag.',
                      chinese: '用于 tap、input 或 drag 的 CSS 选择器或可见文本/标签。',
                    ),
                  ),
                  'value': ToolArgumentProperty.string(
                    description: 'Text value to enter when type is input.',
                    localizedDescription: LocalizedToolText(
                      english: 'Text value to enter when type is input.',
                      chinese: 'type 为 input 时要填入的文本内容。',
                    ),
                  ),
                  'from_x': ToolArgumentProperty(
                    type: 'number',
                    description: 'Starting X coordinate for drag or tap.',
                    localizedDescription: LocalizedToolText(
                      english: 'Starting X coordinate for drag or tap.',
                      chinese: 'drag 或 tap 的起始 X 坐标。',
                    ),
                  ),
                  'from_y': ToolArgumentProperty(
                    type: 'number',
                    description: 'Starting Y coordinate for drag or tap.',
                    localizedDescription: LocalizedToolText(
                      english: 'Starting Y coordinate for drag or tap.',
                      chinese: 'drag 或 tap 的起始 Y 坐标。',
                    ),
                  ),
                  'to_x': ToolArgumentProperty(
                    type: 'number',
                    description: 'Ending X coordinate for drag.',
                    localizedDescription: LocalizedToolText(
                      english: 'Ending X coordinate for drag.',
                      chinese: 'drag 的结束 X 坐标。',
                    ),
                  ),
                  'to_y': ToolArgumentProperty(
                    type: 'number',
                    description: 'Ending Y coordinate for drag.',
                    localizedDescription: LocalizedToolText(
                      english: 'Ending Y coordinate for drag.',
                      chinese: 'drag 的结束 Y 坐标。',
                    ),
                  ),
                  'ms': ToolArgumentProperty.integer(
                    description: 'Wait duration in milliseconds (0 to 2000).',
                    localizedDescription: LocalizedToolText(
                      english: 'Wait duration in milliseconds (0 to 2000).',
                      chinese: '等待毫秒数（0 到 2000）。',
                    ),
                  ),
                },
                required: ['type'],
              ),
            ),
            'viewport': ToolArgumentProperty.string(
              enumValues: _viewports,
              description:
                  'Optional inspection viewport orientation: portrait or landscape.',
              localizedDescription: LocalizedToolText(
                english:
                    'Optional inspection viewport orientation: portrait or landscape.',
                chinese: '可选自检视口方向：portrait 或 landscape。',
              ),
            ),
          },
          required: ['source_path'],
        ),
      );

  @override
  Future<ToolArgumentResolution> normalizeArguments({
    required Map<String, dynamic> rawArguments,
    required String userMessage,
    required List<ChatMessage> history,
    required DateTime now,
  }) async {
    ToolArgumentResolution invalid(String field, String advice) =>
        ToolArgumentResolution.invalid(
          errorCode: 'invalid_inspect_application_$field',
          errorSummary: '检查应用失败，参数 $field 无效',
          errorContextText:
              'Retry inspect_application with a valid $field. $advice',
        );

    final rawSourcePath = rawArguments['source_path'];
    if (rawSourcePath is! String || rawSourcePath.trim().isEmpty) {
      return invalid(
        'source_path',
        'Provide the exact sourcePath of an active application in this conversation.',
      );
    }
    final sourcePath = rawSourcePath.trim();

    final rawViewport = rawArguments['viewport'];
    String? viewport;
    if (rawViewport != null) {
      if (rawViewport is! String || !_viewports.contains(rawViewport)) {
        return invalid('viewport', 'Choose portrait or landscape.');
      }
      viewport = rawViewport;
    }

    final normalizedActions = <Map<String, dynamic>>[];
    final rawActions = rawArguments['actions'];
    if (rawActions != null) {
      if (rawActions is! List) {
        return invalid(
          'actions',
          'Provide a JSON array of up to $maxActions action objects.',
        );
      }
      if (rawActions.length > maxActions) {
        return invalid(
          'actions',
          'Provide at most $maxActions interaction steps per inspection.',
        );
      }
      for (var i = 0; i < rawActions.length; i++) {
        final item = rawActions[i];
        if (item is! Map) {
          return invalid(
            'actions',
            'Action #$i must be an object with a valid type (tap, input, drag, or wait).',
          );
        }
        final normalized = _normalizeAction(item, i);
        if (normalized.error != null) {
          return invalid('actions', normalized.error!);
        }
        normalizedActions.add(normalized.action!);
      }
    }

    return ToolArgumentResolution.valid({
      'source_path': sourcePath,
      if (normalizedActions.isNotEmpty) 'actions': normalizedActions,
      if (viewport != null) 'viewport': viewport,
    });
  }

  ({Map<String, dynamic>? action, String? error}) _normalizeAction(
    Map<Object?, Object?> raw,
    int index,
  ) {
    final type = raw['type'];
    if (type is! String || !_actionTypes.contains(type)) {
      return (
        action: null,
        error:
            'Action #$index has invalid type. Choose tap, input, drag, or wait.',
      );
    }

    final target = raw['target'];
    String? trimmedTarget;
    if (target != null) {
      if (target is! String || target.length > _maxTargetLength) {
        return (
          action: null,
          error:
              'Action #$index target must be a string up to $_maxTargetLength characters.',
        );
      }
      final candidate = target.trim();
      if (candidate.isNotEmpty) {
        trimmedTarget = candidate;
      }
    }

    double? readCoord(String key) {
      final value = raw[key];
      if (value == null) return null;
      if (value is! num ||
          !value.isFinite ||
          value < 0 ||
          value > _maxCoordinate) {
        return double.nan;
      }
      return value.toDouble();
    }

    final fromX = readCoord('from_x');
    final fromY = readCoord('from_y');
    final toX = readCoord('to_x');
    final toY = readCoord('to_y');
    if ([fromX, fromY, toX, toY].any((v) => v != null && v.isNaN)) {
      return (
        action: null,
        error: 'Action #$index coordinates must be finite numbers.',
      );
    }

    switch (type) {
      case 'tap':
        // Strict-schema models frequently populate optional coordinate fields
        // with 0 even when tapping a named target. Treat (0, 0) as omitted when
        // a target selector/label is supplied.
        final hasExplicitPoint = fromX != null &&
            fromY != null &&
            (trimmedTarget == null || fromX != 0 || fromY != 0);
        if (trimmedTarget == null && !hasExplicitPoint) {
          return (
            action: null,
            error:
                'Action #$index (tap) requires a target selector/label or both from_x and from_y.',
          );
        }
        return (
          action: {
            'type': 'tap',
            if (trimmedTarget != null) 'target': trimmedTarget,
            if (hasExplicitPoint) ...{'from_x': fromX, 'from_y': fromY},
          },
          error: null,
        );

      case 'input':
        final value = raw['value'];
        if (trimmedTarget == null) {
          return (
            action: null,
            error: 'Action #$index (input) requires a target selector/label.',
          );
        }
        if (value is! String || value.length > _maxValueLength) {
          return (
            action: null,
            error:
                'Action #$index (input) requires a string value up to $_maxValueLength characters.',
          );
        }
        return (
          action: {
            'type': 'input',
            'target': trimmedTarget,
            'value': value,
          },
          error: null,
        );

      case 'drag':
        if (fromX == null || fromY == null || toX == null || toY == null) {
          return (
            action: null,
            error:
                'Action #$index (drag) requires finite from_x, from_y, to_x, and to_y.',
          );
        }
        return (
          action: {
            'type': 'drag',
            if (trimmedTarget != null) 'target': trimmedTarget,
            'from_x': fromX,
            'from_y': fromY,
            'to_x': toX,
            'to_y': toY,
          },
          error: null,
        );

      case 'wait':
        final rawMs = raw['ms'];
        int ms = 300;
        if (rawMs != null) {
          if (rawMs is! num || !rawMs.isFinite) {
            return (
              action: null,
              error:
                  'Action #$index (wait) ms must be an integer between 0 and $maxWaitMs.',
            );
          }
          final rounded = rawMs.round();
          if (rounded < 0 || rounded > maxWaitMs) {
            return (
              action: null,
              error:
                  'Action #$index (wait) ms must be between 0 and $maxWaitMs.',
            );
          }
          ms = rounded;
        }
        return (
          action: {'type': 'wait', 'ms': ms},
          error: null,
        );

      default:
        return (action: null, error: 'Action #$index has unsupported type.');
    }
  }

  @override
  Future<ToolResult> execute(ToolExecutionContext context) async {
    bool cancelled() => context.isCancellationRequested?.call() == true;

    if (cancelled()) {
      return ToolResult.notExecutedAfterStop(toolName: definition.name);
    }
    if (_availableModules != null && (await _availableModules!()).isEmpty) {
      return ToolResult(
        toolName: definition.name,
        status: ToolExecutionStatus.failure,
        summary: '应用功能已禁用',
        errorMessage: 'tool_blocked',
      );
    }

    final sourcePath = context.arguments['source_path'] as String;
    final lifecycle =
        await _artifactRepository.applicationLifecycle(context.groupId);
    if (cancelled()) {
      return ToolResult.notExecutedAfterStop(toolName: definition.name);
    }
    if (_availableModules != null && (await _availableModules!()).isEmpty) {
      return ToolResult(
        toolName: definition.name,
        status: ToolExecutionStatus.failure,
        summary: '应用功能已禁用',
        errorMessage: 'tool_blocked',
      );
    }

    final app = lifecycle.currentAtPath(sourcePath);
    if (app == null || !ApplicationCapabilities.isValidInstanceId(app.instanceId)) {
      return ToolResult(
        toolName: definition.name,
        status: ToolExecutionStatus.failure,
        summary: '无法检查此应用',
        errorMessage: 'application_not_owned',
        data: {
          'sourcePath': sourcePath,
          'message':
              'Provide the exact sourcePath of an active application created in this conversation.',
        },
      );
    }

    final String entrySource;
    try {
      entrySource = await _readVerifiedSource(app.sourcePath);
    } on FileSystemException catch (error) {
      final tooLarge = error.message == 'File too large';
      return ToolResult(
        toolName: definition.name,
        status: ToolExecutionStatus.failure,
        summary: tooLarge ? '应用源码超出体积限制' : '无法读取应用源码',
        errorMessage:
            tooLarge ? 'application_source_too_large' : 'application_source_unreadable',
        data: {
          'sourcePath': app.sourcePath,
          'title': app.title,
          'message': tooLarge
              ? 'The saved application source exceeds the maximum size limit.'
              : 'The saved application source file was moved, symlinked, or could not be read.',
        },
      );
    } catch (_) {
      return ToolResult(
        toolName: definition.name,
        status: ToolExecutionStatus.failure,
        summary: '无法读取应用源码',
        errorMessage: 'application_source_unreadable',
        data: {
          'sourcePath': app.sourcePath,
          'title': app.title,
          'message': 'The saved application source file could not be read.',
        },
      );
    }
    if (cancelled()) {
      return ToolResult.notExecutedAfterStop(toolName: definition.name);
    }
    if (_availableModules != null && (await _availableModules!()).isEmpty) {
      return ToolResult(
        toolName: definition.name,
        status: ToolExecutionStatus.failure,
        summary: '应用功能已禁用',
        errorMessage: 'tool_blocked',
      );
    }

    var companionFiles = const <String, String>{};
    String? compiledScript;
    if (app.applicationRuntime.usesReact) {
      try {
        companionFiles = await readApplicationCompanionFiles(
          _fileStorageService.rootDirectory,
          app.sourcePath,
          maxTotalBytes: ArtifactSourcePublisher.maxCompanionTotalBytes,
          maxFiles: ArtifactSourcePublisher.maxCompanionFiles,
        );
      } on FormatException catch (error) {
        return ToolResult(
          toolName: definition.name,
          status: ToolExecutionStatus.failure,
          summary: '读取应用伴随模块失败',
          errorMessage: 'application_modules_invalid',
          data: {
            'sourcePath': app.sourcePath,
            'title': app.title,
            'message': ApplicationRuntimeError.sanitizeMessage(error.message),
          },
        );
      }
      if (cancelled()) {
        return ToolResult.notExecutedAfterStop(toolName: definition.name);
      }

      final buildKey = applicationBuildSourceKey(entrySource, companionFiles);
      compiledScript = await _store.readBuild(
        context.groupId,
        app.instanceId!,
        app.applicationRuntime.wireValue,
        buildKey,
      );
      if (cancelled()) {
        return ToolResult.notExecutedAfterStop(toolName: definition.name);
      }
      if (compiledScript == null) {
        try {
          compiledScript = await _compileReact(
            entrySource,
            allowThree: app.applicationRuntime.usesThree,
            files: companionFiles,
          );
        } on ApplicationReactCompileException catch (error) {
          if (error.code == 'cancelled' && cancelled()) {
            return ToolResult.notExecutedAfterStop(toolName: definition.name);
          }
          return applicationCompilationFailure(
            definition.name,
            error,
            path: app.sourcePath,
          );
        }
      }
    }

    if (cancelled()) {
      return ToolResult.notExecutedAfterStop(toolName: definition.name);
    }
    if (_availableModules != null && (await _availableModules!()).isEmpty) {
      return ToolResult(
        toolName: definition.name,
        status: ToolExecutionStatus.failure,
        summary: '应用功能已禁用',
        errorMessage: 'tool_blocked',
      );
    }

    final rawActions = context.arguments['actions'] as List?;
    final actions = rawActions == null
        ? const <Map<String, dynamic>>[]
        : rawActions
            .map((item) => Map<String, dynamic>.from(item as Map))
            .toList(growable: false);
    final viewport = context.arguments['viewport'] as String? ??
        (app.applicationOrientation == ApplicationOrientation.landscape
            ? 'landscape'
            : 'portrait');

    final outcome = await _inspector(
      ApplicationHeadlessInspectionRequest(
        sourcePath: app.sourcePath,
        entrySource: entrySource,
        companionFiles: companionFiles,
        runtime: app.applicationRuntime,
        displayMode: app.applicationDisplayMode,
        orientation: app.applicationOrientation,
        uses: app.uses,
        actions: actions,
        viewport: viewport,
        compiledScript: compiledScript,
      ),
      isCancelled: context.isCancellationRequested,
    );

    if (cancelled() || outcome.errorCode == 'cancelled') {
      return ToolResult.notExecutedAfterStop(toolName: definition.name);
    }

    final sanitizedErrors = outcome.runtimeErrors
        .map(ApplicationRuntimeError.sanitizeMessage)
        .toList(growable: false);
    final sanitizedReport = outcome.reportJson == null
        ? const <String, dynamic>{}
        : ApplicationHeadlessInspector.sanitizeInspectionMap(
            outcome.reportJson!,
          );

    if (!outcome.success) {
      return ToolResult(
        toolName: definition.name,
        status: ToolExecutionStatus.failure,
        summary: '应用自检失败：${app.title}',
        errorMessage: outcome.errorCode ?? 'inspect_failed',
        data: {
          'sourcePath': app.sourcePath,
          'title': app.title,
          if (sanitizedReport.isNotEmpty) 'report': sanitizedReport,
          'runtimeErrors': sanitizedErrors,
          'elapsedMs': outcome.elapsedMs,
          'message': ApplicationRuntimeError.sanitizeMessage(
            outcome.errorMessage ?? 'Application inspection failed.',
          ),
        },
      );
    }

    return ToolResult(
      toolName: definition.name,
      status: ToolExecutionStatus.success,
      summary: sanitizedErrors.isEmpty
          ? '已完成应用自检：${app.title}'
          : '应用自检发现 ${sanitizedErrors.length} 个运行时错误：${app.title}',
      data: {
        'sourcePath': app.sourcePath,
        'title': app.title,
        'report': sanitizedReport,
        'runtimeErrors': sanitizedErrors,
        'elapsedMs': outcome.elapsedMs,
      },
    );
  }

  /// Reads an application source file after enforcing sandbox path normalization,
  /// symlink boundary verification, and a pre-read byte-size ceiling.
  Future<String> _readVerifiedSource(String agentPath) async {
    final root = FileToolRootService(
      rootDirectory: _fileStorageService.rootDirectory,
    );
    final resolved = FileToolPathPolicy(rootService: root)
        .normalizeSandboxPath(agentPath, cwd: '/');
    if (!resolved.isValid ||
        resolved.agentPath != agentPath ||
        resolved.relativePath == null) {
      throw const FileSystemException('Invalid file location');
    }
    final file = root.resolveFile(resolved.relativePath!);
    final base = await root.rootDirectory.resolveSymbolicLinks();
    final actual = await file.resolveSymbolicLinks();
    if (!p.equals(actual, p.join(base, resolved.relativePath!))) {
      throw const FileSystemException('File location changed');
    }
    if (await file.length() > ArtifactSourceSanitizer.defaultMaxBytes) {
      throw const FileSystemException('File too large');
    }
    return utf8.decode(await file.readAsBytes());
  }
}

const _actionTypes = ['tap', 'input', 'drag', 'wait'];
const _viewports = ['portrait', 'landscape'];

const _englishDescription = '''
Run a quick headless self-inspection of an active standalone application created in this conversation.
Loads the application in an isolated, ephemeral sandbox (empty in-memory storage, no device hardware access) to report rendered layout, controls, Three.js status, optional interaction step results (up to 6 actions), and any runtime script errors.
Use this after creating or editing a complex application when you want to verify there are no blank screens, clipped layouts, or runtime exceptions.
''';

const _chineseDescription = '''
对本对话中已创建的当前独立应用执行一次快速无头自检。
在隔离的临时沙箱（空内存存储、不触发任何设备硬件权限或界面）中加载应用，返回渲染布局、控件状态、Three.js 状态、可选的最多 6 步交互结果以及运行时脚本错误。
适用于创建或修改复杂应用后验证是否存在白屏、布局截断或运行时异常。
''';
