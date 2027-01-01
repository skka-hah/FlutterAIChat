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

  static const _description = 'Submit a flat lineup of current mainstream '
      'models for this provider. Cover active families and tiers, including '
      'multiple noteworthy versions when they offer distinct choices. Use the '
      'requested purpose to rank models and explain their fit. Give each exact '
      'catalog ID one row. List the roles supported by the available evidence '
      'and leave roles empty for mainstream choices whose app roles are unverified. '
      'Omit unknown capability claims and back web observations with pages already read.';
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
        descriptionForModel: _description,
        localizedDescriptionForModel: LocalizedToolText(
          english: _description,
          chinese: '提交该供应商当前的主流模型清单，覆盖仍活跃的系列和档位。一个系列有多个值得选用的版本时可以分别列出。'
              '依据具体用途排序并解释适用性。目录中每个精确模型 ID 只占一行。填写证据支持的角色，角色待核实的主流型号可保留空数组。'
              '省略未知能力，联网观察引用已读页面。',
        ),
        supportedPlatforms: [
          'android',
          'ios',
          'web',
          'macos',
          'windows',
          'linux',
        ],
        argumentSchema: _SubmissionSchema(
          required: ['recommendations', 'observations'],
          properties: {
            'recommendations': ToolArgumentProperty(
              type: 'array',
              description: 'Flat lineup with one row per distinct catalog ID.',
              localizedDescription: LocalizedToolText(
                english: 'Flat lineup with one row per distinct catalog ID.',
                chinese: '按精确模型 ID 列出的推荐清单，每个 ID 只出现一次。',
              ),
              items: ToolArgumentProperty(
                type: 'object',
                description: 'One catalog model and all its proposed roles.',
                additionalProperties: false,
                required: [
                  'modelId',
                  'family',
                  'roles',
                  'reason',
                  'evidenceIds'
                ],
                properties: {
                  'modelId': _modelId,
                  'family': ToolArgumentProperty.string(
                    description: 'Short provider family or tier label, up to '
                        '64 characters. Use an empty string when unknown.',
                    localizedDescription: LocalizedToolText(
                      english: 'Short provider family or tier label, up to '
                          '64 characters. Use an empty string when unknown.',
                      chinese: '供应商的简短系列或档位名称，最多 64 个字符。未知时填空字符串。',
                    ),
                  ),
                  'roles': ToolArgumentProperty(
                    type: 'array',
                    description:
                        'Supported app roles, each listed at most once. '
                        'Use an empty array when the roles are unverified.',
                    localizedDescription: LocalizedToolText(
                      english: 'Supported app roles, each listed at most once. '
                          'Use an empty array when the roles are unverified.',
                      chinese: '有依据的应用角色，每个角色只列一次。角色待核实时填空数组。',
                    ),
                    items: ToolArgumentProperty.string(
                      description: 'Proposed app role.',
                      enumValues: _roles,
                    ),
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

  /// Accepts no roles or a list of distinct, recognized roles.
  static bool hasValidRoles(List<Object?> roles) =>
      roles.every(_roles.contains) && roles.toSet().length == roles.length;

  static bool _isRecommendation(Object? value) {
    if (value is! Map || value.length != 5) return false;
    final family = value['family'];
    final roles = value['roles'];
    final evidence = value['evidenceIds'];
    return _isText(value['modelId']) &&
        family is String &&
        family.trim().runes.length <= 64 &&
        roles is List &&
        hasValidRoles(roles) &&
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
