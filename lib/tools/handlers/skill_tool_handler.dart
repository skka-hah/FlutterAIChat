import '../../models/chat_message.dart';
import '../../models/skill/invoked_skill_context.dart';
import '../../models/tool/localized_tool_text.dart';
import '../../models/tool/tool_argument_property.dart';
import '../../models/tool/tool_argument_schema.dart';
import '../../models/tool/tool_definition.dart';
import '../../models/tool/tool_result.dart';
import '../../services/skills/skill_invocation_guard.dart';
import '../../services/skills/skill_context_formatter.dart';
import '../../services/skills/skill_runtime_service.dart';
import '../core/tool_argument_resolution.dart';
import '../core/tool_execution_context.dart';
import '../core/tool_handler.dart';

/// Explicitly loads one available skill into the current conversation flow.
class SkillToolHandler extends ToolHandler {
  SkillToolHandler({
    required SkillRuntimeService skillRuntimeService,
    SkillInvocationGuard invocationGuard = const SkillInvocationGuard(),
    SkillContextFormatter skillContextFormatter = const SkillContextFormatter(),
  })  : _skillRuntimeService = skillRuntimeService,
        _invocationGuard = invocationGuard,
        _skillContextFormatter = skillContextFormatter;

  final SkillRuntimeService _skillRuntimeService;
  final SkillInvocationGuard _invocationGuard;
  final SkillContextFormatter _skillContextFormatter;

  static const _englishDescription =
      'Load a clearly applicable skill before continuing by passing its ID as skill. '
      'If the available list is incomplete, use catalog_query to search the full '
      'catalog. An empty query browses it. Use the returned offset for the next page. '
      'Search results list metadata only. Load a skill before its first use in a turn. '
      'For the rest of that turn, follow its instructions already in context.';
  static const _chineseDescription =
      '任务明显匹配某个技能时，先将技能 ID 作为 skill 参数加载。可用列表不完整时，'
      '通过 catalog_query 查找完整目录，空字符串可浏览，下一页使用结果中的 offset。'
      '查询只返回元数据。每轮首次使用技能时加载，之后沿用本轮上下文中的指令。';

  @override
  ToolDefinition get definition => const ToolDefinition(
        name: 'skill',
        title: 'Skill',
        localizedTitle: LocalizedToolText(
          english: 'Skill',
          chinese: '技能',
        ),
        descriptionForModel: _englishDescription,
        localizedDescriptionForModel: LocalizedToolText(
          english: _englishDescription,
          chinese: _chineseDescription,
        ),
        supportedPlatforms: [
          'android',
          'ios',
          'web',
          'macos',
          'windows',
          'linux',
        ],
        argumentSchema: ToolArgumentSchema(
          properties: {
            'skill': ToolArgumentProperty.string(
              description:
                  'Skill name or canonical skill identifier to invoke.',
              localizedDescription: LocalizedToolText(
                english: 'Skill name or canonical skill identifier to invoke.',
                chinese: '要调用的技能名称或规范技能标识。',
              ),
            ),
            'catalog_query': ToolArgumentProperty.string(
              description:
                  'Search by ID, name, or description. An empty string browses all skills.',
              localizedDescription: LocalizedToolText(
                english:
                    'Search by ID, name, or description. An empty string browses all skills.',
                chinese: '按 ID、名称或描述查找，空字符串浏览全部技能。',
              ),
            ),
            'offset': ToolArgumentProperty.integer(
              description:
                  'Offset returned by the previous page for the same query.',
              localizedDescription: LocalizedToolText(
                english:
                    'Offset returned by the previous page for the same query.',
                chinese: '同一查询上一页返回的偏移量。',
              ),
            ),
            'args': ToolArgumentProperty.string(
              description:
                  'Optional raw argument string reserved for future skill-specific use.',
              localizedDescription: LocalizedToolText(
                english:
                    'Optional raw argument string reserved for future skill-specific use.',
                chinese: '可选原始参数字符串，预留给未来技能特定用法。',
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
    final skill = rawArguments['skill'];
    final query = rawArguments['catalog_query'];
    // A planner can fill the unused field with a blank string. A blank query
    // still explicitly browses the catalog when no Skill ID was supplied.
    if (query is String &&
        (skill == null || (skill is String && skill.trim().isEmpty))) {
      final offset = rawArguments['offset'];
      return ToolArgumentResolution.valid({
        'catalog_query': query.trim(),
        'offset': offset is int && offset >= 0 ? offset : 0,
      });
    }
    if (skill is! String ||
        skill.trim().isEmpty ||
        (query != null && (query is! String || query.trim().isNotEmpty))) {
      return ToolArgumentResolution.invalid(
        errorCode: 'invalid_skill',
        errorSummary: 'Skill failed: provide either skill or catalog_query.',
      );
    }

    final args = rawArguments['args'];
    return ToolArgumentResolution.valid({
      'skill': skill.trim(),
      if (args is String && args.trim().isNotEmpty) 'args': args.trim(),
    });
  }

  @override
  Future<ToolResult> execute(ToolExecutionContext context) async {
    if (context.arguments['catalog_query'] case final String query) {
      return _searchCatalog(query, context.arguments['offset'] as int? ?? 0);
    }
    final skillName = (context.arguments['skill'] as String?)?.trim() ?? '';
    final entry =
        await _skillRuntimeService.resolveSkillForInvocation(skillName);
    if (entry == null) return _unavailable(skillName);
    if (_invocationGuard.wasSkillInvoked(
      events: context.currentTurnEvents,
      skillId: entry.id,
      skillName: entry.name,
    )) {
      return ToolResult(
        toolName: 'skill',
        status: ToolExecutionStatus.success,
        summary: 'Skill reused: ${entry.name}',
        data: {
          'skillId': entry.id,
          'name': entry.name,
          'duplicateInvocation': true,
          'reloadPerformed': false,
        },
      );
    }

    final descriptor = await _skillRuntimeService.loadSkillForInvocation(entry);
    if (descriptor == null) return _unavailable(skillName);
    final invoked = _skillContextFormatter.prepareInvokedContext(
      InvokedSkillContext.fromDescriptor(descriptor),
    );

    return ToolResult(
      toolName: 'skill',
      status: ToolExecutionStatus.success,
      summary: 'Skill loaded: ${descriptor.name}',
      data: {
        ...invoked.toJson(),
        'duplicateInvocation': false,
        'reloadPerformed': true,
      },
    );
  }

  ToolResult _unavailable(String skillName) => ToolResult(
        toolName: 'skill',
        status: ToolExecutionStatus.failure,
        summary: 'Skill failed: skill not available',
        data: {'skill': skillName},
        errorMessage: 'skill_not_available',
      );

  Future<ToolResult> _searchCatalog(String query, int offset) async {
    const pageSize = 10;
    final catalog = await _skillRuntimeService.listSkillCatalogEntries();
    final terms = query.toLowerCase().split(RegExp(r'\s+'));
    final matches = catalog.where((skill) {
      final text =
          '${skill.id} ${skill.name} ${skill.description}'.toLowerCase();
      return terms.every(text.contains);
    }).toList()
      ..sort((a, b) => a.id.compareTo(b.id));
    final page = matches.skip(offset).take(pageSize).toList(growable: false);
    final end = offset + page.length;
    return ToolResult(
      toolName: 'skill',
      status: ToolExecutionStatus.success,
      summary: 'Skill catalog: ${matches.length} matches',
      data: {
        'catalogEntries': page.map(_skillContextFormatter.catalogLine).toList(),
        'totalMatches': matches.length,
        if (end < matches.length) 'nextOffset': end,
      },
    );
  }
}
