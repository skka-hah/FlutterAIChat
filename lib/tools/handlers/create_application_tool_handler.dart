import 'dart:math';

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

/// Creates an independently launchable HTML application without executing it.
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
            'final_delivery': finalDeliveryProperty,
            'source': ToolArgumentProperty.string(
              description:
                  'Inner HTML of #artifact-root. Start directly with the task below the native title. Use host controls. For repeated content prefer app-list and details.app-detail with secondary actions collapsed. Put scripts last.',
              localizedDescription: LocalizedToolText(
                english:
                    'Inner HTML of #artifact-root. Start directly with the task below the native title. Use host controls. For repeated content prefer app-list and details.app-detail with secondary actions collapsed. Put scripts last.',
                chinese:
                    '填写 #artifact-root 内的 HTML。原生标题下直接呈现任务，使用宿主控件。重复条目优先用 app-list 和 details.app-detail，默认收起次要操作。脚本放在最后。',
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
      return invalid(
          'source', 'Provide the HTML fragment inside #artifact-root.');
    }

    return ToolArgumentResolution.valid({
      'id': id.trim(),
      'title': title.trim(),
      if (description is String && description.trim().isNotEmpty)
        'description': description.trim(),
      'uses': uses.cast<String>().toSet().toList(growable: false),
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
      application: (
        instanceId: instanceId,
        description: context.arguments['description'] as String? ?? '',
        uses: uses.cast<String>(),
      ),
    );
  }
}

const _english = '''
Create a standalone HTML application the user can open full screen and return to, even when it needs no device access. Keep explanations and interactive illustrations in the reply.
Read create_application__guideline before the first version. Declare only needed modules. When the user wants to bring results back to this conversation, offer an explicit action to place text in the chat draft. The user decides whether to send it.
Creation saves an entry. It runs only when opened. Each creation starts with independent data, even with the same id. Edit the existing sourcePath to keep data.
''';

const _chinese = '''
创建用户可以全屏打开、反复使用的独立 HTML 应用。应用也可以完全不需要设备能力。讲解和交互图示留在回复中。
首次创建前先读取 create_application__guideline。仅声明所需模块。用户希望把结果带回本对话时，提供明确操作将文字放入对话草稿，由用户决定是否发送。
创建只保存入口，用户打开才运行。同一 id 再次创建也会拥有独立数据。保留原数据时请编辑已有 sourcePath。
''';
