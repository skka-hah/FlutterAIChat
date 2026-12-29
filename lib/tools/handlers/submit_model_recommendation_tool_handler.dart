import '../../models/chat_message.dart';
import '../../models/tool/localized_tool_text.dart';
import '../../models/tool/tool_argument_property.dart';
import '../../models/tool/tool_argument_schema.dart';
import '../../models/tool/tool_definition.dart';
import '../../models/tool/tool_result.dart';
import '../../services/prompt/prompt_locale.dart';
import '../core/tool_argument_resolution.dart';
import '../core/tool_execution_context.dart';
import '../core/tool_handler.dart';

/// Passes a native tool submission to the task's report collector.
class SubmitModelRecommendationToolHandler extends ToolHandler {
  SubmitModelRecommendationToolHandler({
    required ToolResult Function(Map<String, dynamic> arguments) submit,
  }) : _submit = submit;

  /// Stable name for the recommendation task's result tool.
  static const toolName = 'submit_model_recommendation';

  final ToolResult Function(Map<String, dynamic> arguments) _submit;

  static const _roles = ['primary', 'side', 'imageGeneration'];
  static const _fields = [
    'inputModalities.text',
    'inputModalities.image',
    'inputModalities.audio',
    'inputModalities.video',
    'inputModalities.document',
    'outputModalities.text',
    'outputModalities.image',
    'outputModalities.audio',
    'outputModalities.video',
    'outputModalities.document',
    'image.generation',
    'image.editing',
    'image.flexibleSizes',
    'tools',
    'parallelTools',
    'structuredOutput',
    'streaming',
    'canDisableThinking',
    'adaptiveThinking',
    'temperature',
    'topP',
  ];
  static const _modelId = ToolArgumentProperty.string(
    description: 'Exact model ID from the input catalog.',
    localizedDescription: LocalizedToolText(
      english: 'Exact model ID from the input catalog.',
      chinese: '输入目录中的精确模型 ID。',
    ),
  );
  static const _evidenceId = ToolArgumentProperty.string(
    description: 'ID of a page read during the task.',
    localizedDescription: LocalizedToolText(
      english: 'ID of a page read during the task.',
      chinese: '本次任务已读取页面的证据 ID。',
    ),
  );

  @override
  ToolDefinition get definition => const ToolDefinition(
        name: toolName,
        title: 'Submit Model Recommendation',
        localizedTitle: LocalizedToolText(
          english: 'Submit Model Recommendation',
          chinese: '提交模型推荐',
        ),
        descriptionForModel: 'Submit recommendations for the requested use and '
            'capability observations supported by pages already read. Use exact '
            'catalog IDs. Omit unknown claims and any roles without a supported choice.',
        localizedDescriptionForModel: LocalizedToolText(
          english: 'Submit recommendations for the requested use and '
              'capability observations supported by pages already read. Use exact '
              'catalog IDs. Omit unknown claims and any roles without a supported choice.',
          chinese: '提交符合本次用途的推荐和有已读页面证据的能力观察。使用目录中的精确模型 ID。'
              '省略未知能力和无依据的推荐角色。',
        ),
        argumentSchema: _SubmissionSchema(
          required: ['recommendations', 'observations'],
          properties: {
            'recommendations': ToolArgumentProperty(
              type: 'array',
              description: 'Model choices for the requested purpose.',
              localizedDescription: LocalizedToolText(
                english: 'Model choices for the requested purpose.',
                chinese: '符合本次用途的模型推荐。',
              ),
              items: ToolArgumentProperty(
                type: 'object',
                description: 'A catalog model and its proposed role.',
                additionalProperties: false,
                required: ['modelId', 'role', 'reason', 'evidenceIds'],
                properties: {
                  'modelId': _modelId,
                  'role': ToolArgumentProperty.string(
                    description: 'Proposed app role.',
                    enumValues: _roles,
                  ),
                  'reason': ToolArgumentProperty.string(
                    description: 'Short reason grounded in the supplied data.',
                  ),
                  'evidenceIds': ToolArgumentProperty(
                    type: 'array',
                    description: 'Read-page evidence IDs for this choice. May '
                        'be empty if the choice relies on supplied catalog facts.',
                    items: _evidenceId,
                  ),
                },
              ),
            ),
            'observations': ToolArgumentProperty(
              type: 'array',
              description:
                  'Individual capability observations backed by read pages.',
              localizedDescription: LocalizedToolText(
                english:
                    'Individual capability observations backed by read pages.',
                chinese: '由本次已读页面支持的逐项能力观察。',
              ),
              items: ToolArgumentProperty(
                type: 'object',
                description: 'One boolean capability with its exact source.',
                additionalProperties: false,
                required: ['modelId', 'field', 'value', 'evidenceId'],
                properties: {
                  'modelId': _modelId,
                  'field': ToolArgumentProperty.string(
                    description: 'Capability established by the source.',
                    enumValues: _fields,
                  ),
                  'value': ToolArgumentProperty(
                    type: 'boolean',
                    description: 'Whether the capability is supported.',
                  ),
                  'evidenceId': _evidenceId,
                },
              ),
            ),
          },
        ),
      );

  @override
  Future<ToolArgumentResolution> normalizeArguments({
    required Map<String, dynamic> rawArguments,
    required String userMessage,
    required List<ChatMessage> history,
    required DateTime now,
  }) async {
    final recommendations = rawArguments['recommendations'];
    final observations = rawArguments['observations'];
    if (rawArguments.length != 2 ||
        recommendations is! List ||
        !recommendations.every(_isRecommendation) ||
        observations is! List ||
        !observations.every(_isObservation)) {
      return ToolArgumentResolution.invalid(
        errorCode: 'invalid_model_recommendation',
        errorSummary: '模型推荐格式无效',
        errorContextText: 'Submit recommendations and observations as arrays '
            'using the declared fields and value types.',
      );
    }
    return ToolArgumentResolution.valid(rawArguments);
  }

  @override
  Future<ToolResult> execute(ToolExecutionContext context) async =>
      _submit(context.arguments);

  static bool _isText(Object? value) =>
      value is String && value.trim().isNotEmpty;

  static bool _isRecommendation(Object? value) {
    if (value is! Map || value.length != 4) return false;
    final evidence = value['evidenceIds'];
    return _isText(value['modelId']) &&
        _roles.contains(value['role']) &&
        _isText(value['reason']) &&
        evidence is List &&
        evidence.every(_isText);
  }

  static bool _isObservation(Object? value) =>
      value is Map &&
      value.length == 4 &&
      _isText(value['modelId']) &&
      _fields.contains(value['field']) &&
      value['value'] is bool &&
      _isText(value['evidenceId']);
}

class _SubmissionSchema extends ToolArgumentSchema {
  const _SubmissionSchema({required super.properties, required super.required});

  @override
  Map<String, dynamic> toJsonSchema({
    PromptLocale locale = PromptLocale.english,
  }) =>
      {
        ...super.toJsonSchema(locale: locale),
        'additionalProperties': false,
      };
}
