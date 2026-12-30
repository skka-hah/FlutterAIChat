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
        supportedPlatforms: const ['android', 'ios', 'macos', 'web'],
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
              maxItems: WebSearchBatch.maxQueries,
              description:
                  'Optionally add independent search queries to query; combined total must not exceed ${WebSearchBatch.maxQueries}. Omit or use an empty list when there are no additional terms.',
              localizedDescription: LocalizedToolText(
                english:
                    'Optionally add independent search queries to query; combined total must not exceed ${WebSearchBatch.maxQueries}. Omit or use an empty list when there are no additional terms.',
                chinese:
                    'query 和 queries 可选填一个或同时填写，合并后最多 ${WebSearchBatch.maxQueries} 个查询词；没有额外词时可省略 queries 或传空列表。',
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
    final terms = <String>[];
    if (query != null) {
      if (query is! String || query.trim().isEmpty) {
        return ToolArgumentResolution.invalid(
          errorCode: 'invalid_query',
          errorSummary: '联网搜索失败：缺少有效查询词',
        );
      }
      terms.add(query.trim());
    }
    if (queries != null) {
      if (queries is! List ||
          queries.any((item) => item is! String || item.trim().isEmpty)) {
        return ToolArgumentResolution.invalid(
          errorCode: 'invalid_queries',
          errorSummary: '请提供单个查询词，或提供 1 至 ${WebSearchBatch.maxQueries} 个有效查询词',
          errorContextText:
              'Provide query, queries, or both, with 1–${WebSearchBatch.maxQueries} nonempty search terms in total.',
        );
      }
      terms.addAll(queries.cast<String>().map((item) => item.trim()));
    }
    if (terms.isEmpty) {
      return ToolArgumentResolution.invalid(
        errorCode: 'invalid_query',
        errorSummary: '联网搜索失败：缺少有效查询词',
      );
    }
    if (terms.length > WebSearchBatch.maxQueries) {
      return ToolArgumentResolution.invalid(
        errorCode: 'invalid_queries',
        errorSummary: '请提供不超过 ${WebSearchBatch.maxQueries} 个有效查询词',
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
      if (queries is List && queries.isNotEmpty)
        'queries': terms.toSet().toList()
      else
        'query': terms.single,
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
Query and queries are optional. Supply either one or both; when both are present, their terms are combined into one batch of up to ${WebSearchBatch.maxQueries} searches. If query supplies the only term, queries may be omitted or empty. The batch shares a deduplicated result list and a limited excerpt budget.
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
围绕用户的实际问题精准检索。query 和 queries 都是可选的；可只填其中一个，也可同时填写并合并搜索，最多 4 个查询词。query 已提供唯一查询词时，queries 可省略或传空列表。整批结果按网址去重，共享摘要篇幅。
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
