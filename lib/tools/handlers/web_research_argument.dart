import '../../models/tool/localized_tool_text.dart';
import '../../models/tool/tool_argument_property.dart';

const _description =
    'Set true only when the user explicitly requests in-depth research or broad source coverage. Leave out for ordinary lookups.';

/// Shared by both web tools. This changes the retrieval allowance locally.
const extendedResearchArgument = ToolArgumentProperty(
  type: 'boolean',
  description: _description,
  localizedDescription: LocalizedToolText(
    english: _description,
    chinese: '仅当用户明确要求深入调查或广泛覆盖多个来源时设为 true。普通查询省略。',
  ),
);
