import '../../models/chat_message.dart';
import '../../models/tool/tool_argument_property.dart';
import '../../models/tool/tool_argument_schema.dart';
import '../../models/tool/tool_definition.dart';
import '../../models/tool/localized_tool_text.dart';
import '../../services/tool_executor.dart';
import '../core/tool_argument_resolution.dart';
import '../core/tool_execution_context.dart';
import '../core/tool_handler.dart';
import 'web_research_argument.dart';
import 'web_search_batch.dart';

/// Handles the complete runtime behavior for the `web_search` tool.
class WebSearchToolHandler extends ToolHandler {
  WebSearchToolHandler({
    required WebSearcher webSearcher,
    String Function()? currentMonthYearProvider,
  })  : _webSearcher = webSearcher,
        _batch = WebSearchBatch(webSearcher),
        _currentMonthYearProvider =
            currentMonthYearProvider ?? _defaultCurrentMonthYearProvider;

  final WebSearcher _webSearcher;
  final WebSearchBatch _batch;
  final String Function() _currentMonthYearProvider;

  @override
  ToolDefinition get definition => ToolDefinition(
        name: 'web_search',
        title: 'Web Search',
        localizedTitle:
            const LocalizedToolText(english: 'Web Search', chinese: '联网搜索'),
        descriptionForModel: _buildEnglishDescription(),
        localizedDescriptionForModel: LocalizedToolText(
          english: _buildEnglishDescription(),
          chinese: _buildChineseDescription(),
        ),
        isConcurrencySafe: true,
        parameters: const {
          'query': 'string?',
          'queries': 'string[]?',
          'maxResults': 'int?',
          'extendedResearch': 'bool?',
        },
        argumentSchema: const ToolArgumentSchema(
          properties: {
            'query': ToolArgumentProperty.string(
              description:
                  'Short and specific web search query focused on the entity, topic, and qualifiers.',
              localizedDescription: LocalizedToolText(
                english:
                    'Short and specific web search query focused on the entity, topic, and qualifiers.',
                chinese: '短而具体的联网搜索词，应尽量聚焦实体、主题和限定词。',
              ),
            ),
            'queries': ToolArgumentProperty(
              type: 'array',
              minItems: 1,
              maxItems: WebSearchBatch.maxQueries,
              description:
                  'Instead of query, supply 1–${WebSearchBatch.maxQueries} independent search queries to run together.',
              localizedDescription: LocalizedToolText(
                english:
                    'Instead of query, supply 1–${WebSearchBatch.maxQueries} independent search queries to run together.',
                chinese:
                    '并行搜索 1 至 ${WebSearchBatch.maxQueries} 个彼此独立的查询词，与 query 二选一。',
              ),
              items: ToolArgumentProperty.string(
                description: 'One focused query.',
                localizedDescription: LocalizedToolText(
                  english: 'One focused query.',
                  chinese: '一个聚焦的查询词。',
                ),
              ),
            ),
            'maxResults': ToolArgumentProperty.integer(
              description:
                  'Total results shared across all queries (1–10, default 5).',
              localizedDescription: LocalizedToolText(
                english:
                    'Total results shared across all queries (1–10, default 5).',
                chinese: '整批查询共享的结果条数上限，1 至 10 条，默认 5 条。',
              ),
            ),
            'extendedResearch': extendedResearchArgument,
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
    final query = rawArguments['query'];
    final queries = rawArguments['queries'];
    if (rawArguments.containsKey('queries')) {
      if (rawArguments.containsKey('query') ||
          queries is! List ||
          queries.isEmpty ||
          queries.length > WebSearchBatch.maxQueries ||
          queries.any((item) => item is! String || item.trim().isEmpty)) {
        return ToolArgumentResolution.invalid(
          errorCode: 'invalid_queries',
          errorSummary: '请提供单个查询词，或提供 1 至 ${WebSearchBatch.maxQueries} 个有效查询词',
          errorContextText:
              'Provide either query or queries (1–${WebSearchBatch.maxQueries} nonempty strings).',
        );
      }
    } else if (query is! String || query.trim().isEmpty) {
      return ToolArgumentResolution.invalid(
        errorCode: 'invalid_query',
        errorSummary: '联网搜索失败：缺少有效查询词',
      );
    }
    if (rawArguments.containsKey('extendedResearch') &&
        rawArguments['extendedResearch'] is! bool) {
      return ToolArgumentResolution.invalid(
        errorCode: 'invalid_extended_research',
        errorSummary: '联网搜索失败：extendedResearch 必须为布尔值',
      );
    }

    final maxResults =
        rawArguments['maxResults'] ?? rawArguments['num_results'];
    final normalizedMaxResults =
        maxResults is num ? maxResults.toInt().clamp(1, 10) : 5;
    return ToolArgumentResolution.valid({
      if (queries is List)
        'queries': queries.cast<String>().map((q) => q.trim()).toSet().toList()
      else
        'query': (query as String).trim(),
      'maxResults': normalizedMaxResults,
      if (rawArguments['extendedResearch'] == true) 'extendedResearch': true,
    });
  }

  @override
  Future<ToolResult> execute(ToolExecutionContext context) {
    final queries = context.arguments['queries'];
    if (queries is List) {
      return _batch.run(
        queries.cast<String>(),
        maxResults: context.arguments['maxResults'] as int,
      );
    }
    return _webSearcher(
      query: context.arguments['query'] as String,
      maxResults: context.arguments['maxResults'] as int?,
      includeImages: false,
    );
  }

  String _buildEnglishDescription() {
    final currentMonthYear = _currentMonthYearProvider();
    return '''
Allows the model to search the web and use the results to inform responses.
Provides up-to-date information for current events, recent changes, and external references beyond the model's knowledge cutoff.
Use query for a single focused search or queries to run independent searches together. The batch shares a deduplicated result list and a limited excerpt budget.
Cite titles, snippets and URLs directly for claims they support. Read a page when the user asks or when you need specific evidence beyond the snippet.
For visual references use image_search, if available. Independent fact and photo searches can run in parallel.
If the user already provided a URL, prefer fetch_webpage. If the question only depends on current chat context, prefer search_chat_history.

IMPORTANT - Use the correct year in search queries:
- The current month is $currentMonthYear. You MUST use this year when searching for recent information, documentation, or current events.
- If the user asks for "latest" information, do not default to last year.
''';
  }

  String _buildChineseDescription() {
    final currentMonthYear = _currentMonthYearProvider();
    return '''
当用户需要联网获取最新信息、当前事件、近期变化、外部参考资料或超出模型知识截止时间的信息时使用。
围绕用户的实际问题精准检索。单个查询用 query，彼此独立的查询用 queries 同批发出。整批结果按网址去重，共享摘要篇幅。
搜索结果会返回标题、摘要与 URL，可直接引用其中有依据的内容。用户要求读原文，或需要摘要以外的具体证据时，再读取网页。
需要图像素材时可使用 image_search（如可用），彼此独立的资料和图片检索可以并行。
如果用户已经提供 URL，应优先使用 fetch_webpage；如果问题只依赖当前聊天上下文，应优先使用 search_chat_history。

重要要求 - 搜索查询必须使用正确的当前年份：
- 当前月份是 $currentMonthYear。在搜索最新信息、最新文档、最近变化或当前事件时，必须使用当前年份。
- 当用户要求“最新”内容时，不要默认使用去年的年份。
''';
  }

  static String _defaultCurrentMonthYearProvider() {
    final now = DateTime.now();
    const months = <String>[
      'January',
      'February',
      'March',
      'April',
      'May',
      'June',
      'July',
      'August',
      'September',
      'October',
      'November',
      'December',
    ];
    return '${months[now.month - 1]} ${now.year}';
  }
}
