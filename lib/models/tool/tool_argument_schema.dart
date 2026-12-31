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

  /// Optional pre-sanitized JSON Schema object (for dynamic external tools
  /// such as remote MCP tools whose schemas may include nested constructs).
  final Map<String, dynamic>? rawJsonSchema;

  const ToolArgumentSchema({
    this.properties = const <String, ToolArgumentProperty>{},
    this.required = const [],
    this.additionalProperties,
    this.rawJsonSchema,
  });

  /// Creates an argument schema backed by a sanitized JSON Schema object.
  const ToolArgumentSchema.fromJsonSchema(Map<String, dynamic> schema)
      : properties = const <String, ToolArgumentProperty>{},
        required = const [],
        additionalProperties = null,
        rawJsonSchema = schema;

  Map<String, dynamic> toJsonSchema({
    PromptLocale locale = PromptLocale.english,
  }) {
    if (rawJsonSchema != null) {
      return Map<String, dynamic>.from(rawJsonSchema!);
    }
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
