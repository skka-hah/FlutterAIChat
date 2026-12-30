import '../../services/prompt/prompt_locale.dart';
import 'tool_argument_property.dart';

/// Structured input schema exported to the planner layer.
class ToolArgumentSchema {
  /// Tool input fields keyed by argument name.
  final Map<String, ToolArgumentProperty> properties;

  /// Required argument names that must be present for execution.
  final List<String> required;

  /// Whether the schema permits arguments beyond its declared properties.
  final bool? additionalProperties;

  const ToolArgumentSchema({
    required this.properties,
    this.required = const [],
    this.additionalProperties,
  });

  Map<String, dynamic> toJsonSchema({
    PromptLocale locale = PromptLocale.english,
  }) {
    return {
      'type': 'object',
      'properties': {
        for (final entry in properties.entries)
          entry.key: entry.value.toJsonSchema(locale: locale),
      },
      'required': required,
      if (additionalProperties != null)
        'additionalProperties': additionalProperties,
    };
  }
}
