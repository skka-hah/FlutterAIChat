import 'dart:math';

import '../../models/artifact/application_runtime.dart';
import '../../models/artifact/artifact_type.dart';
import '../../models/chat_message.dart';
import '../../models/tool/localized_tool_text.dart';
import '../../models/tool/tool_argument_property.dart';
import '../../models/tool/tool_argument_schema.dart';
import '../../models/tool/tool_definition.dart';
import '../../models/tool/tool_result.dart';
import '../../services/application/capabilities.dart';
import '../../services/turn_delivery.dart';
import '../core/tool_argument_resolution.dart';
import '../core/tool_execution_context.dart';
import '../core/tool_handler.dart';
import 'artifact_source_publisher.dart';

/// Creates an independently launchable application without executing it.
class CreateApplicationToolHandler extends ToolHandler {
  CreateApplicationToolHandler({
    required ArtifactSourcePublisher publisher,
    required Future<Set<String>> Function() availableModules,
  })  : _publisher = publisher,
        _availableModules = availableModules;

  final ArtifactSourcePublisher _publisher;
  final Future<Set<String>> Function() _availableModules;

  @override
  ToolDefinition get definition => const ToolDefinition(
        name: 'create_application',
        title: 'Create Application',
        localizedTitle: LocalizedToolText(
          english: 'Create Application',
          chinese: '创建应用',
        ),
        descriptionForModel: _english,
        localizedDescriptionForModel: LocalizedToolText(
          english: _english,
          chinese: _chinese,
        ),
        supportedPlatforms: ['android', 'ios'],
        argumentSchema: ToolArgumentSchema(
          properties: {
            'id': ArtifactSourcePublisher.idProperty,
            'title': ToolArgumentProperty.string(
              description:
                  'Short name shown on the entry and native title bar.',
              localizedDescription: LocalizedToolText(
                english: 'Short name shown on the entry and native title bar.',
                chinese: '应用入口和原生导航栏显示的简短名称。',
              ),
            ),
            'description': ToolArgumentProperty.string(
              description: 'Optional one-line purpose for the user.',
              localizedDescription: LocalizedToolText(
                english: 'Optional one-line purpose for the user.',
                chinese: '可选，用一句话说明用途。',
              ),
            ),
            'uses': ToolArgumentProperty(
              type: 'array',
              description:
                  'Declare each module you call as artifact.<module>.<method>. [] enables only storage and haptics.',
              localizedDescription: LocalizedToolText(
                english:
                    'Declare each module you call as artifact.<module>.<method>. [] enables only storage and haptics.',
                chinese:
                    '逐一声明 artifact.<模块>.<方法> 中用到的模块。[] 仅能使用 storage 和 haptics。',
              ),
              items: ToolArgumentProperty.string(
                enumValues: ApplicationCapabilities.moduleNames,
                description:
                    'Available module name from create_application__guideline.',
                localizedDescription: LocalizedToolText(
                  english:
                      'Available module name from create_application__guideline.',
                  chinese: 'create_application__guideline 中可用的模块名。',
                ),
              ),
            ),
            'replaces_source_path': ToolArgumentProperty.string(
              description:
                  'Optional exact sourcePath of an application in this conversation that this new independent instance explicitly replaces. Omit for a separate app. Edit the existing source to preserve its data.',
              localizedDescription: LocalizedToolText(
                english:
                    'Optional exact sourcePath of an application in this conversation that this new independent instance explicitly replaces. Omit for a separate app. Edit the existing source to preserve its data.',
                chinese: '可选，明确由新实例替代的本对话应用的完整 sourcePath。独立应用省略。保留数据时编辑原源码。',
              ),
            ),
            'final_delivery': finalDeliveryProperty,
            'runtime': ToolArgumentProperty.string(
              enumValues: _runtimes,
              description: _runtimeDescription,
              localizedDescription: LocalizedToolText(
                english: _runtimeDescription,
                chinese:
                    '可选创作运行时，默认 html。单文件 JSX 用 react，全屏 Three.js 场景用 three。',
              ),
            ),
            'source': ToolArgumentProperty.string(
              description: _source,
              localizedDescription: LocalizedToolText(
                english: _source,
                chinese:
                    'html 或 three 填写 #artifact-root 内的 HTML，react 填写单文件 JSX。沿用指南的主题和控件。',
              ),
            ),
          },
          required: ['id', 'title', 'uses', 'source'],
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
          errorCode: 'invalid_application_$field',
          errorSummary: '创建应用失败，参数 $field 无效',
          errorContextText:
              'Retry create_application with a valid $field. $advice',
        );

    final id = rawArguments['id'];
    final title = rawArguments['title'];
    final description = rawArguments['description'];
    final uses = rawArguments['uses'];
    final source = rawArguments['source'];
    final runtime = rawArguments['runtime'];
    if (id is! String || !ArtifactSourcePublisher.validId(id)) {
      return invalid('id', ArtifactSourcePublisher.idRule);
    }
    if (title is! String || title.trim().isEmpty) {
      return invalid('title', 'Provide a short nonempty title.');
    }
    if (description != null && description is! String) {
      return invalid('description', 'Provide a string or omit description.');
    }
    if (uses is! List ||
        !uses.every(ApplicationCapabilities.modules.contains)) {
      return invalid('uses',
          'Provide an array of module names from create_application__guideline, or [].');
    }
    if (source is! String || source.trim().isEmpty) {
      return invalid('source',
          'Provide HTML or a single JSX file for the selected runtime.');
    }
    if (runtime != null && !_runtimes.contains(runtime)) {
      return invalid('runtime', 'Choose html, react, or three.');
    }

    final replaces = rawArguments['replaces_source_path'];
    if (replaces != null && replaces is! String) {
      return invalid('replaces_source_path',
          'Provide an exact existing sourcePath or omit it.');
    }
    final replacementPath = (replaces as String?)?.trim();

    return ToolArgumentResolution.valid({
      'id': id.trim(),
      if (replacementPath != null && replacementPath.isNotEmpty)
        'replaces_source_path': replacementPath,
      'title': title.trim(),
      if (description is String && description.trim().isNotEmpty)
        'description': description.trim(),
      'uses': uses.cast<String>().toSet().toList(growable: false),
      if (runtime != null && runtime != 'html') 'runtime': runtime,
      'source': source,
    });
  }

  @override
  Future<ToolResult> execute(ToolExecutionContext context) async {
    // Permissions may have changed since the author read the SDK index.
    final available = await _availableModules();
    final uses = context.arguments['uses'] as List;
    if (available.isEmpty || !uses.every(available.contains)) {
      return ToolResult(
        toolName: definition.name,
        status: ToolExecutionStatus.failure,
        summary: '所需应用能力不可用',
        errorMessage: 'application_capability_unavailable',
        data: {
          'message': available.isEmpty
              ? 'Application creation is disabled.'
              : 'Read create_application__guideline again. Adapt the application to the available modules: ${available.join(', ')}.',
        },
      );
    }
    String? replacesInstanceId;
    final replaces = context.arguments['replaces_source_path'] as String?;
    if (replaces != null) {
      final lifecycle = await _publisher.artifactRepository
          .applicationLifecycle(context.groupId);
      final prior = lifecycle.currentAtPath(replaces);
      if (prior == null) {
        return ToolResult(
          toolName: definition.name,
          status: ToolExecutionStatus.failure,
          summary: '无法替代此应用',
          errorMessage: 'invalid_application_replacement',
          data: {
            'message':
                'Provide the exact sourcePath of a current application in this conversation, or omit replaces_source_path.'
          },
        );
      }
      replacesInstanceId = prior.instanceId;
    }
    // The caller cannot choose or resume a data namespace by reusing an ID.
    final random = Random.secure();
    final instanceId = List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    return _publisher.publish(
      context,
      type: ArtifactType.html,
      source: context.arguments['source'] as String,
      replacesInstanceId: replacesInstanceId,
      application: (
        instanceId: instanceId,
        description: context.arguments['description'] as String? ?? '',
        uses: uses.cast<String>(),
        runtime: switch (context.arguments['runtime']) {
          'react' => ApplicationRuntime.react18,
          'three' => ApplicationRuntime.three180,
          _ => ApplicationRuntime.html,
        },
      ),
    );
  }
}

const _runtimes = ['html', 'react', 'three'];

const _runtimeDescription =
    'Optional authoring runtime. Defaults to html. Use react for single-file JSX or three for a full-screen Three.js scene.';

const _source =
    'Inner HTML of #artifact-root for html or three, or single-file JSX for react. Use the guide’s theme and controls.';

const _english = '''
Create a standalone application the user can open full screen and return to, even when it needs no device access. Keep explanations and interactive illustrations in the reply.

<authoring_protocol>
- Read create_application__guideline before the first version. Apply its mobile design and SDK contract to the initial screen and subsequent states. Declare only needed modules.
- HTML is the default. Use the React runtime for a single JSX entry when the user asks for React.
- Use three for a standalone 3D scene when rotating or zooming helps the user understand spatial relationships. Provide a readable fallback with the same key information.
- When the user wants to bring results back to this conversation, offer an explicit action to place text in the chat draft. The user decides whether to send it.
</authoring_protocol>

<preflight_checklist>
- Imagine opening this on a phone with real content. Can the user see what matters and act immediately? Spend visual detail on that focal point. Let ordinary controls recede.
- Walk through the requested starting state, an interaction and reopening. Keep the working area clear of repeated chrome and management controls. Preserve input when interrupted.
</preflight_checklist>

For changes to an existing app, Read and Edit its sourcePath to retain its data. Use replaces_source_path only when the user explicitly wants a new independent instance to replace an existing one. The old data remains separate. Creation saves an entry. It runs only when opened. Each creation starts with independent data, even with the same id. Edit the existing sourcePath to keep data.
''';

const _chinese = '''
创建用户可以全屏打开、反复使用的独立应用。应用也可以完全不需要设备能力。讲解和交互图示留在回复中。

<authoring_protocol>
- 首次创建前先读取 create_application__guideline。首屏和后续状态都遵循其中的手机设计规范和 SDK 约定。仅声明所需模块。
- 默认使用 HTML。用户要求 React 时，使用单入口 JSX。
- 旋转或缩放能帮助理解空间关系时，可用 three 创建独立 3D 场景，并提供包含同等关键信息的可读备选内容。
- 用户希望把结果带回本对话时，提供明确操作将文字放入对话草稿，由用户决定是否发送。
</authoring_protocol>

<preflight_checklist>
- 想象在手机上打开已有真实内容的应用。用户能否一眼看出重点并直接操作？把视觉细节用在这个重点上，弱化常规控件。
- 核对用户要求的初始内容、一次操作及重新打开后的状态。避免重复的外框和管理操作挤占工作区。操作中断时保留输入。
</preflight_checklist>

修改已有应用时先 Read 再 Edit 原 sourcePath 以保留数据。用户明确要求用独立新实例替代旧应用时才填写 replaces_source_path，旧数据仍独立保留。创建只保存入口，用户打开才运行。同一 id 再次创建也会拥有独立数据。保留原数据时请编辑已有 sourcePath。
''';
