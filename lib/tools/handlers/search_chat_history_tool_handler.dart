import '../../models/tool/tool_argument_property.dart';
import '../../models/tool/tool_argument_schema.dart';
import '../../models/tool/tool_definition.dart';
import '../../models/tool/localized_tool_text.dart';
import '../../models/chat_event.dart';
import '../../models/chat_message.dart';
import '../../services/chat_history_sources.dart';
import '../../services/tool_executor.dart';
import '../core/tool_argument_resolution.dart';
import '../core/tool_execution_context.dart';
import '../core/tool_handler.dart';

/// Host callback used to search persisted messages for the active chat group.
typedef ChatHistorySearcher = Future<ToolResult> Function({
  required int groupId,
  required List<String> queries,
  required int maxResults,
  int? beforeMessageId,
});

/// Read earlier completed pairs. The host supplies both active boundaries.
typedef ChatHistoryRangeReader = Future<ToolResult> Function({
  required int groupId,
  required int currentTurnId,
  required int beforeMessageId,
  required int maxResults,
  int? beforeTurnId,
});

/// Read saved web excerpts with both active boundaries supplied by the host.
typedef ChatHistorySourcesReader = Future<ToolResult> Function({
  required int groupId,
  required int currentTurnId,
  required int beforeMessageId,
  required List<String> queries,
  required Uri? sourceUrl,
  required int maxResults,
  required DateTime now,
  HistorySourceScope scope,
});

/// Handles the complete runtime behavior for the `search_chat_history` tool.
class SearchChatHistoryToolHandler extends ToolHandler {
  SearchChatHistoryToolHandler({
    required ChatHistorySearcher searcher,
    ChatHistoryRangeReader? rangeReader,
    ChatHistorySourcesReader? sourcesReader,
  })  : _searcher = searcher,
        _rangeReader = rangeReader,
        _sourcesReader = sourcesReader;

  final ChatHistorySearcher _searcher;
  final ChatHistoryRangeReader? _rangeReader;
  final ChatHistorySourcesReader? _sourcesReader;

  static const _description =
      'Look up missing context from earlier in this chat. Use query and/or '
      'queries for independent terms in one scan, or use a range of '
      'completed text exchanges. Prefer newer instructions '
      'over historical excerpts. When the user asks to reuse sources already '
      'read in this conversation, use range sources with specific terms or '
      'the source URL; set scope to all_local only when looking up a page '
      'previously read in another local conversation. It returns saved '
      'excerpts with the original retrieval time. This tool does not search '
      'the web or open URLs.';
  static const _range =
      'Use earliest for the first completed exchanges or earlier for those '
      'preceding beforeTurnId, without query or queries. Use sources with query, '
      'queries or sourceUrl to find earlier fetched pages. All ranges exclude the current request.';
  static const _query =
      'A short literal term from chat history or a saved source. '
      'Omit range for text search, or set it to sources.';
  static const _queries = 'Up to 4 independent literal terms including query. '
      'Terms share maxResults. Omit range for text search, or set it to sources.';
  static const _sourceUrl =
      'Only for sources. Match this exact earlier requested '
      'or final URL, ignoring the fragment.';
  static const _scope =
      'Only for sources. Default current searches only earlier turns in this '
      'conversation; all_local also includes completed turns from other local '
      'conversations within the last 30 days.';

  @override
  ToolDefinition get definition => const ToolDefinition(
        name: 'search_chat_history',
        title: 'Search Chat History',
        localizedTitle: LocalizedToolText(
          english: 'Search Chat History',
          chinese: '搜索聊天记录',
        ),
        descriptionForModel: _description,
        localizedDescriptionForModel: LocalizedToolText(
          english: _description,
          chinese:
              '查找本对话中缺失的前文。query 和 queries 可合并扫描，也可按范围读取已完成的文字问答。历史节选与新要求冲突时，以新要求为准。用户要求复用已读取的网页来源时，填 range 为 sources，再按具体词或网址查已有节选及原读取时间；仅在需要跨本地会话复用之前读过的网页时将 scope 设为 all_local。此工具不联网搜索或读取网址。',
        ),
        isConcurrencySafe: true,
        canReadAlongsideQuestion: true,
        supportedPlatforms: [
          'android',
          'ios',
          'web',
          'macos',
          'windows',
          'linux',
        ],
        parameters: {
          'query': 'string?',
          'queries': 'string[]?',
          'range': 'string?',
          'beforeTurnId': 'int?',
          'sourceUrl': 'string?',
          'scope': 'string?',
          'maxResults': 'int?',
        },
        argumentSchema: ToolArgumentSchema(
          properties: {
            'query': ToolArgumentProperty.string(
              description: _query,
              localizedDescription: LocalizedToolText(
                english: _query,
                chinese: '输入历史正文或旧来源的简短原文。正文搜索省略 range，来源搜索填 sources。',
              ),
            ),
            'queries': ToolArgumentProperty(
              type: 'array',
              maxItems: ToolExecutor.maxHistoryQueries,
              description: _queries,
              localizedDescription: LocalizedToolText(
                english: _queries,
                chinese:
                    '与 query 合并后最多 4 个字面词，共用 maxResults。正文搜索省略 range，来源搜索填 sources。',
              ),
              items: ToolArgumentProperty.string(
                description: 'One literal term.',
                localizedDescription: LocalizedToolText(
                  english: 'One literal term.',
                  chinese: '一个字面词。',
                ),
              ),
            ),
            'range': ToolArgumentProperty.string(
              description: _range,
              enumValues: ['earliest', 'earlier', 'sources'],
              localizedDescription: LocalizedToolText(
                english: _range,
                chinese:
                    'earliest 读取最早的问答，earlier 读取 beforeTurnId 之前的问答，与 query、queries 互斥。sources 查已读取网页，需提供 query、queries 或 sourceUrl。所有范围都排除本次请求。',
              ),
            ),
            'beforeTurnId': ToolArgumentProperty.integer(
              description:
                  'Only for earlier. Use a turnId from the history boundary or the first returned turn.',
              localizedDescription: LocalizedToolText(
                english:
                    'Only for earlier. Use a turnId from the history boundary or the first returned turn.',
                chinese: '仅 earlier 必填。使用历史边界或上次返回的第一轮 turnId。',
              ),
            ),
            'sourceUrl': ToolArgumentProperty.string(
              description: _sourceUrl,
              localizedDescription: LocalizedToolText(
                english: _sourceUrl,
                chinese: '仅用于 sources。按之前的请求地址或最终地址精确匹配，忽略锚点。',
              ),
            ),
            'scope': ToolArgumentProperty.string(
              description: _scope,
              enumValues: ['current', 'all_local'],
              localizedDescription: LocalizedToolText(
                english: _scope,
                chinese:
                    '仅用于 sources。默认 current 仅查当前会话；all_local 额外查最近 30 天内其他本地已完成会话的网页来源。',
              ),
            ),
            'maxResults': ToolArgumentProperty.integer(
              description:
                  'Default 3 or one per term if larger. Up to 10 text excerpts, 3 completed exchanges, or 3 saved sources.',
              localizedDescription: LocalizedToolText(
                english:
                    'Default 3 or one per term if larger. Up to 10 text excerpts, 3 completed exchanges, or 3 saved sources.',
                chinese: '默认 3，多于 3 个词时按词数。最多 10 条摘录、3 组已完成问答或 3 项旧网页来源。',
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
    final query = rawArguments['query'];
    final queries = rawArguments['queries'];
    final range = rawArguments['range'];
    final before = rawArguments['beforeTurnId'];
    final rawSourceUrl = rawArguments['sourceUrl'];
    final rawScope = rawArguments['scope'];
    final sources = range == 'sources';
    final maxResults = rawArguments['maxResults'];
    final count = maxResults is num && maxResults.isFinite
        ? maxResults.toInt()
        : queries is List && queries.length > 3
            ? 4
            : 3;
    if (!sources && (range != null || before != null)) {
      if (query != null ||
          rawSourceUrl != null ||
          rawScope != null ||
          (queries != null && (queries is! List || queries.isNotEmpty)) ||
          !(range == 'earliest' && before == null ||
              range == 'earlier' && before is int && before > 0)) {
        return ToolArgumentResolution.invalid(
          errorCode: 'invalid_history_range',
          errorSummary: '请指定查询词、最早问答，或提供更早问答的轮次边界',
        );
      }
      return ToolArgumentResolution.valid({
        'range': range,
        if (before != null) 'beforeTurnId': before,
        'maxResults': count.clamp(1, 3),
      });
    }
    final terms = <String>[];
    if (query != null) {
      if (query is! String || query.trim().isEmpty) {
        return ToolArgumentResolution.invalid(
          errorCode: 'invalid_query',
          errorSummary: '搜索历史记录失败：缺少有效查询词',
        );
      }
      terms.add(query.trim());
    }
    if (queries != null) {
      if (queries is! List ||
          queries.any((term) => term is! String || term.trim().isEmpty)) {
        return ToolArgumentResolution.invalid(
          errorCode: 'invalid_queries',
          errorSummary: '请提供 1 至 4 个有效查询词',
        );
      }
      terms.addAll(queries.cast<String>().map((term) => term.trim()));
    }
    if (terms.length > ToolExecutor.maxHistoryQueries) {
      return ToolArgumentResolution.invalid(
        errorCode: 'invalid_queries',
        errorSummary: '请提供不超过 4 个有效查询词',
      );
    }
    if (sources) {
      final sourceUrl = historySourceUrl(rawSourceUrl);
      final scope = rawScope == null
          ? HistorySourceScope.current
          : HistorySourceScope.fromWireValue(rawScope);
      if (before != null ||
          scope == null ||
          terms.any((term) => term.length > 120) ||
          (rawSourceUrl != null && sourceUrl == null) ||
          (terms.isEmpty && sourceUrl == null)) {
        return ToolArgumentResolution.invalid(
          errorCode: 'invalid_history_source_filter',
          errorSummary: '请提供简短的来源查询词或一个完整的网址',
        );
      }
      return ToolArgumentResolution.valid({
        'range': 'sources',
        'queries': terms.toSet().toList(),
        if (sourceUrl != null) 'sourceUrl': sourceUrl.toString(),
        if (scope != HistorySourceScope.current) 'scope': scope.wireValue,
        'maxResults': count.clamp(1, 3),
      });
    }
    if (rawSourceUrl != null || rawScope != null) {
      return ToolArgumentResolution.invalid(
        errorCode: 'invalid_history_source_filter',
        errorSummary: '按网址或范围查找仅适用于已读取的网页来源',
      );
    }
    if (terms.isNotEmpty) {
      final normalizedTerms = terms.toSet().toList();
      return ToolArgumentResolution.valid({
        if ((queries is List && queries.isNotEmpty) || query == null)
          'queries': normalizedTerms
        else
          'query': normalizedTerms.single,
        'maxResults': (maxResults is num && maxResults.isFinite
                ? maxResults.toInt()
                : terms.length > 3
                    ? 4
                    : 3)
            .clamp(1, 10),
      });
    }
    return ToolArgumentResolution.invalid(
      errorCode: 'invalid_query',
      errorSummary: '搜索历史记录失败：缺少有效查询词',
    );
  }

  @override
  Future<ToolResult> execute(ToolExecutionContext context) {
    // The current request is already stored. Exclude this turn by row ID so
    // an identical question from an earlier turn can still be found.
    final start = ChatEvent.firstInputMessageId(
        context.currentTurnEvents, context.groupId);
    final range = context.arguments['range'];
    if (range != null) {
      final current = context.currentTurnEvents
          .where((event) => event.groupId == context.groupId)
          .firstOrNull;
      if (start == null || current == null) {
        return Future.value(const ToolResult(
          toolName: 'search_chat_history',
          status: ToolExecutionStatus.failure,
          summary: '无法确认本轮对话的历史范围',
          errorMessage: 'history_boundary_unavailable',
        ));
      }
      final sourcesReader = _sourcesReader;
      if (range == 'sources' && sourcesReader != null) {
        final scope = HistorySourceScope.fromWireValue(
              context.arguments['scope'],
            ) ??
            HistorySourceScope.current;
        return sourcesReader(
          groupId: context.groupId,
          currentTurnId: current.turnId,
          beforeMessageId: start,
          queries: (context.arguments['queries'] as List).cast<String>(),
          sourceUrl: historySourceUrl(context.arguments['sourceUrl']),
          maxResults: context.arguments['maxResults'] as int,
          now: context.now,
          scope: scope,
        );
      }
      final reader = _rangeReader;
      if (range == 'sources' || reader == null) {
        return Future.value(const ToolResult(
          toolName: 'search_chat_history',
          status: ToolExecutionStatus.failure,
          summary: '无法确认本轮对话的历史范围',
          errorMessage: 'history_boundary_unavailable',
        ));
      }
      return reader(
        groupId: context.groupId,
        currentTurnId: current.turnId,
        beforeMessageId: start,
        beforeTurnId: context.arguments['beforeTurnId'] as int?,
        maxResults: context.arguments['maxResults'] as int,
      );
    }
    return _searcher(
      groupId: context.groupId,
      queries: context.arguments['queries'] is List
          ? (context.arguments['queries'] as List).cast<String>()
          : [context.arguments['query'] as String],
      maxResults: context.arguments['maxResults'] as int,
      beforeMessageId: start,
    );
  }
}
