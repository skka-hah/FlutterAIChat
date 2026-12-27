import '../../models/tool/tool_argument_property.dart';
import '../../models/tool/tool_argument_schema.dart';
import '../../models/tool/tool_definition.dart';
import '../../models/tool/localized_tool_text.dart';
import '../../models/chat_event.dart';
import '../../models/chat_message.dart';
import '../../models/tool/tool_result.dart';
import '../../services/tool_executor.dart';
import '../core/tool_argument_resolution.dart';
import '../core/tool_execution_context.dart';
import '../core/tool_handler.dart';

/// Host callback used to search persisted messages for the active chat group.
typedef ChatHistorySearcher = Future<ToolResult> Function({
  required int groupId,
  required String query,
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
      'Look up missing context from earlier in this chat. Use either a literal '
      'query or a range of completed text exchanges. Prefer newer instructions '
      'over historical excerpts. This does not search the web or open URLs.';
  static const _range =
      'Omit query. Use earliest for the first exchanges or earlier for the '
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
              '查找本对话中缺失的前文。选择字面查询词或按范围读取已完成的文字问答。历史节选与新要求冲突时，以新要求为准。此工具不联网搜索或读取网址。',
        ),
        isConcurrencySafe: true,
        canReadAlongsideQuestion: true,
        parameters: {
          'query': 'string?',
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
            'range': ToolArgumentProperty.string(
              description: _range,
              enumValues: ['earliest', 'earlier'],
              localizedDescription: LocalizedToolText(
                english: _range,
                chinese:
                    '不填 query。earliest 从最早的问答开始，earlier 取紧邻 beforeTurnId 之前的问答，不含该轮。两者都排除本次请求。',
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
                  'Default 3. Up to 10 literal matches or 3 completed exchanges.',
              localizedDescription: LocalizedToolText(
                english:
                    'Default 3. Up to 10 literal matches or 3 completed exchanges.',
                chinese: '默认 3。最多 10 条字面命中或 3 组已完成问答。',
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
    final range = rawArguments['range'];
    final before = rawArguments['beforeTurnId'];
    final maxResults = rawArguments['maxResults'];
    final count =
        maxResults is num && maxResults.isFinite ? maxResults.toInt() : 3;
    if (range != null || before != null) {
      if (query != null ||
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
    if (query is! String || query.trim().isEmpty) {
      return ToolArgumentResolution.invalid(
        errorCode: 'invalid_query',
        errorSummary: '搜索历史记录失败：缺少有效查询词',
      );
    }

    return ToolArgumentResolution.valid({
      'query': query.trim(),
      'maxResults': count.clamp(1, 10),
    });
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
      query: context.arguments['query'] as String,
      maxResults: context.arguments['maxResults'] as int,
      beforeMessageId: start,
    );
  }
}
