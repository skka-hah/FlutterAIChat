import '../../models/tool/tool_argument_property.dart';
import '../../models/tool/tool_argument_schema.dart';
import '../../models/tool/tool_definition.dart';
import '../../models/tool/localized_tool_text.dart';
import '../../models/chat_event.dart';
import '../../models/chat_message.dart';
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

/// Handles the complete runtime behavior for the `search_chat_history` tool.
class SearchChatHistoryToolHandler extends ToolHandler {
  SearchChatHistoryToolHandler({
    required ChatHistorySearcher searcher,
    ChatHistoryRangeReader? rangeReader,
  })  : _searcher = searcher,
        _rangeReader = rangeReader;

  final ChatHistorySearcher _searcher;
  final ChatHistoryRangeReader? _rangeReader;

  static const _description =
      'Look up missing context from earlier in this chat. Use query and/or '
      'queries for independent terms in one scan, or use a range of '
      'completed text exchanges. Prefer newer instructions '
      'over historical excerpts. This does not search the web or open URLs.';
  static const _range =
      'Omit query and queries. Use earliest for the first exchanges or earlier for the '
      'exchanges immediately preceding beforeTurnId. Both exclude the current request.';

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
              '查找本对话中缺失的前文。query 和 queries 可只填一个，也可同时填写并合并扫描；或按范围读取已完成的文字问答。历史节选与新要求冲突时，以新要求为准。此工具不联网搜索或读取网址。',
        ),
        isConcurrencySafe: true,
        canReadAlongsideQuestion: true,
        parameters: {
          'query': 'string?',
          'queries': 'string[]?',
          'range': 'string?',
          'beforeTurnId': 'int?',
          'maxResults': 'int?',
        },
        argumentSchema: ToolArgumentSchema(
          properties: {
            'query': ToolArgumentProperty.string(
              description:
                  'Use a short literal query from chat history. Omit range.',
              localizedDescription: LocalizedToolText(
                english:
                    'Use a short literal query from chat history. Omit range.',
                chinese: '用聊天历史中的简短原文搜索。不要同时填写 range。',
              ),
            ),
            'queries': ToolArgumentProperty(
              type: 'array',
              maxItems: ToolExecutor.maxHistoryQueries,
              description:
                  'Optionally add independent literal terms to query in one scan; combined total must not exceed 4. Omit or use an empty list when there are no additional terms. Omit range. Results share maxResults.',
              localizedDescription: LocalizedToolText(
                english:
                    'Optionally add independent literal terms to query in one scan; combined total must not exceed 4. Omit or use an empty list when there are no additional terms. Omit range. Results share maxResults.',
                chinese:
                    'query 和 queries 可选填一个或同时填写，合并后最多 4 个字面词；没有额外词时可省略 queries 或传空列表。不填 range。',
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
              enumValues: ['earliest', 'earlier'],
              localizedDescription: LocalizedToolText(
                english: _range,
                chinese:
                    '不填 query 和 queries。earliest 从最早的问答开始，earlier 取紧邻 beforeTurnId 之前的问答，不含该轮。两者都排除本次请求。',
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
            'maxResults': ToolArgumentProperty.integer(
              description:
                  'Default 3 or one per term if larger. Up to 10 excerpts or 3 completed exchanges.',
              localizedDescription: LocalizedToolText(
                english:
                    'Default 3 or one per term if larger. Up to 10 excerpts or 3 completed exchanges.',
                chinese: '默认 3，多于 3 个词时按词数。最多 10 条摘录或 3 组已完成问答。',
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
    final maxResults = rawArguments['maxResults'];
    final count = maxResults is num && maxResults.isFinite
        ? maxResults.toInt()
        : queries is List && queries.length > 3
            ? 4
            : 3;
    if (range != null || before != null) {
      if (query != null ||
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
    if (context.arguments['range'] != null) {
      final reader = _rangeReader;
      final current = context.currentTurnEvents
          .where((event) => event.groupId == context.groupId)
          .firstOrNull;
      if (reader == null || start == null || current == null) {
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
