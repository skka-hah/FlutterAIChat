import 'dart:typed_data';

import '../models/llm/llm_config.dart';
import '../models/tool/tool_result.dart';
import '../storage/chat_storage.dart';
import '../storage/local_chat_history.dart';
import 'chat_history_sources.dart';
import 'web_search/web_search_types.dart';

export '../models/tool/tool_result.dart';
export 'web_search/web_search_types.dart'
    show WebSearchOptions, WebSearchTimeRange, WebSearchTopic;

/// Fetches webpage content and returns a normalized tool result payload.
typedef WebpageFetcher = Future<ToolResult> Function({
  required int groupId,
  required String url,
  required String prompt,
  LLMConfig? sideRuntimeConfigOverride,
});

/// Searches the web, optionally requesting described image candidates.
typedef WebSearcher = Future<ToolResult> Function({
  required String query,
  int? maxResults,
  bool includeImages,
  WebSearchOptions? options,
});

/// Creates a reminder entry in the host platform and returns a tool result.
typedef ReminderCreator = Future<ToolResult> Function({
  required String title,
  String? dueAt,
  String? note,
});

/// Creates a calendar event in the host platform and returns a tool result.
typedef CalendarEventCreator = Future<ToolResult> Function({
  required String title,
  required String startAt,
  String? endAt,
  String? location,
  String? notes,
});

/// Shares a prepared text result via the host platform share surface.
typedef ResultSharer = Future<ToolResult> Function({
  required String text,
  String? subject,
});

/// Validated reference image input passed to an image editing endpoint.
class ReferenceImageInput {
  const ReferenceImageInput({
    required this.bytes,
    required this.mimeType,
    required this.fileName,
    required this.agentPath,
  });

  final Uint8List bytes;
  final String mimeType;
  final String fileName;
  final String agentPath;
}

/// Base signature for text-to-image generators without reference images.
typedef BaseImageGenerator = Future<ToolResult> Function({
  required String prompt,
  required String? model,
  required String size,
  required String? quality,
  String? format,
  String? background,
  String? provider,
  String? apiKey,
  String? baseUrl,
});

/// Generates or edits image output and returns normalized generated image metadata.
typedef ImageGenerator = Future<ToolResult> Function({
  required String prompt,
  required String? model,
  required String size,
  required String? quality,
  String? format,
  String? background,
  String? provider,
  String? apiKey,
  String? baseUrl,
  List<ReferenceImageInput> referenceImages,
});

class ToolExecutor {
  ToolExecutor({
    required ChatStorage chatStorage,
    WebSearcher? webSearcher,
    WebpageFetcher? webpageFetcher,
    ReminderCreator? reminderCreator,
    CalendarEventCreator? calendarEventCreator,
    ResultSharer? resultSharer,
    BaseImageGenerator? imageGenerator,
  })  : _chatStorage = chatStorage,
        _webSearcher = webSearcher,
        _webpageFetcher = webpageFetcher,
        _reminderCreator = reminderCreator,
        _calendarEventCreator = calendarEventCreator,
        _resultSharer = resultSharer,
        _imageGenerator = imageGenerator;

  final ChatStorage _chatStorage;
  final WebSearcher? _webSearcher;
  final WebpageFetcher? _webpageFetcher;
  final ReminderCreator? _reminderCreator;
  final CalendarEventCreator? _calendarEventCreator;
  final ResultSharer? _resultSharer;
  final BaseImageGenerator? _imageGenerator;

  /// Bound the number of literal matchers per history scan.
  static const maxHistoryQueries = 4;

  /// Scan only this group's earlier messages. A single term returns the
  /// newest excerpts. Multiple terms share a limit, with one result per term
  /// before seconds. queryIndices point into the ordered queryOutcomes list.
  Future<ToolResult> executeSearchChatHistory({
    required int groupId,
    required List<String> queries,
    int maxResults = 3,
    int? beforeMessageId,
  }) async {
    final terms = queries.map((q) => q.trim()).toSet().toList();
    if (queries.length > maxHistoryQueries ||
        terms.isEmpty ||
        terms.contains('')) {
      final reason = queries.length > maxHistoryQueries
          ? 'invalid_queries'
          : 'empty_query';
      return ToolResult(
        toolName: 'search_chat_history',
        status: ToolExecutionStatus.failure,
        summary: '搜索失败：请提供 1 至 4 个有效查询词',
        data: {'reason': reason},
        errorMessage: reason,
      );
    }

    // RegExp matches Unicode literals consistently on SQLite and Web.
    final patterns = [
      for (final term in terms)
        RegExp(RegExp.escape(term), caseSensitive: false, unicode: true),
    ];
    final limit = maxResults.clamp(1, 10);
    final rows = [for (final _ in terms) <Map<String, dynamic>>[]];
    final storage = _chatStorage;
    final history = storage is LocalChatHistory
        ? storage.messagesMatchingTerms(
            groupId,
            queries: terms,
            beforeMessageId: beforeMessageId,
          )
        : storage.messagesForSearch(
            groupId,
            beforeMessageId: beforeMessageId,
          );
    await for (final message in history) {
      // Share identical excerpts within this message only. Distant terms in
      // one long message still need separate windows around their offsets.
      final excerpts = <String, Map<String, dynamic>>{};
      for (final (index, pattern) in patterns.indexed) {
        if (rows[index].length == limit) continue;
        final hit = pattern.firstMatch(message.text);
        if (hit == null) continue;
        final text = _historyExcerpt(message.text, hit.start, hit.end);
        final entry = excerpts.putIfAbsent(
            text,
            () => {
                  'id': message.id,
                  'text': text,
                  'role': message.role.name,
                  'timestamp': message.timestamp.toIso8601String(),
                  if (terms.length > 1) 'queryIndices': <int>[],
                });
        if (terms.length > 1) (entry['queryIndices'] as List<int>).add(index);
        rows[index].add(entry);
      }
      if (rows.every((row) => row.length >= limit)) break;
    }

    final matches = <Map<String, dynamic>>{};
    for (var rank = 0; rank < limit && matches.length < limit; rank++) {
      for (final row in rows) {
        if (rank < row.length) matches.add(row[rank]);
        if (matches.length == limit) break;
      }
    }
    String label(String q) => _historyExcerpt(q, 0, q.length);
    return ToolResult(
      toolName: 'search_chat_history',
      status: ToolExecutionStatus.success,
      summary: '已执行：搜索历史记录',
      data: {
        if (terms.length == 1)
          'query': label(terms.single)
        else
          'queryOutcomes': [
            for (final (index, term) in terms.indexed)
              {
                'query': label(term),
                'status': 'success',
                'resultCount': rows[index].length
              }
          ],
        'matchCount': matches.length,
        'matches': matches.toList(),
      },
    );
  }

  /// Read a bounded chronological list of opening questions and final answers.
  /// The current request's message and turn boundaries come from the host.
  Future<ToolResult> readChatHistoryRange({
    required int groupId,
    required int currentTurnId,
    required int beforeMessageId,
    required int maxResults,
    int? beforeTurnId,
  }) async {
    final storage = _chatStorage;
    if (storage is! LocalChatHistory) {
      return _unsupportedToolResult('search_chat_history');
    }
    if (beforeMessageId <= 0 ||
        currentTurnId <= 0 ||
        (beforeTurnId != null &&
            (beforeTurnId <= 0 || beforeTurnId >= currentTurnId))) {
      return const ToolResult(
        toolName: 'search_chat_history',
        status: ToolExecutionStatus.failure,
        summary: '无效的历史范围',
        errorMessage: 'invalid_history_range',
      );
    }
    final rows = await storage.completedTextTurns(
      groupId,
      currentTurnId: currentTurnId,
      beforeMessageId: beforeMessageId,
      beforeTurnId: beforeTurnId,
      limit: maxResults.clamp(1, 3),
    );
    return ToolResult(
      toolName: 'search_chat_history',
      status: ToolExecutionStatus.success,
      summary: '已查阅 ${rows.length} 组历史问答',
      data: {
        'range': beforeTurnId == null ? 'earliest' : 'earlier',
        if (beforeTurnId != null) 'beforeTurnId': beforeTurnId,
        'turns': [
          for (final row in beforeTurnId == null ? rows : rows.reversed)
            {
              'turnId': row.turnId,
              'timestamp': row.timestamp.toIso8601String(),
              'question': _historyExcerpt(row.question, 0, 0),
              'answer': _historyExcerpt(row.answer, 0, 0),
            }
        ],
      },
    );
  }

  /// Reads existing web evidence with both active boundaries supplied by the host.
  Future<ToolResult> readChatHistorySources({
    required int groupId,
    required int currentTurnId,
    required int beforeMessageId,
    required List<String> queries,
    required Uri? sourceUrl,
    required int maxResults,
    required DateTime now,
    HistorySourceScope scope = HistorySourceScope.current,
  }) async {
    final storage = _chatStorage;
    if (storage is! LocalChatHistory) {
      return _unsupportedToolResult('search_chat_history');
    }
    return readSavedWebSources(
      storage: storage,
      groupId: groupId,
      currentTurnId: currentTurnId,
      beforeMessageId: beforeMessageId,
      queries: queries,
      sourceUrl: sourceUrl,
      maxResults: maxResults,
      now: now,
      scope: scope,
    );
  }

  /// Runs an external web search through an injected search adapter.
  Future<ToolResult> executeWebSearch({
    required String query,
    int? maxResults,
    bool includeImages = false,
    WebSearchOptions? options,
  }) async {
    final searcher = _webSearcher;
    if (searcher == null) {
      return _unsupportedToolResult('web_search');
    }
    return searcher(
      query: query,
      maxResults: maxResults,
      includeImages: includeImages,
      options: options,
    );
  }

  /// Loads webpage content through an injected fetcher to keep platform code out
  /// of the executor itself.
  Future<ToolResult> executeFetchWebpage({
    required int groupId,
    required String url,
    required String prompt,
    LLMConfig? sideRuntimeConfigOverride,
  }) async {
    final fetcher = _webpageFetcher;
    if (fetcher == null) {
      return _unsupportedToolResult('fetch_webpage');
    }
    return fetcher(
      groupId: groupId,
      url: url,
      prompt: prompt,
      sideRuntimeConfigOverride: sideRuntimeConfigOverride,
    );
  }

  /// Creates a reminder through an injected platform adapter.
  Future<ToolResult> executeCreateReminder({
    required String title,
    String? dueAt,
    String? note,
  }) async {
    final creator = _reminderCreator;
    if (creator == null) {
      return _unsupportedToolResult('create_reminder');
    }
    return creator(title: title, dueAt: dueAt, note: note);
  }

  /// Creates a calendar event through an injected platform adapter.
  Future<ToolResult> executeCreateCalendarEvent({
    required String title,
    required String startAt,
    String? endAt,
    String? location,
    String? notes,
  }) async {
    final creator = _calendarEventCreator;
    if (creator == null) {
      return _unsupportedToolResult('create_calendar_event');
    }
    return creator(
      title: title,
      startAt: startAt,
      endAt: endAt,
      location: location,
      notes: notes,
    );
  }

  /// Shares a text result through an injected platform adapter.
  Future<ToolResult> executeShareResult({
    required String text,
    String? subject,
  }) async {
    final sharer = _resultSharer;
    if (sharer == null) {
      return _unsupportedToolResult('share_result');
    }
    return sharer(text: text, subject: subject);
  }

  /// Generates or edits an image through an injected provider adapter.
  Future<ToolResult> executeGenerateImage({
    required String prompt,
    required String? model,
    required String size,
    required String? quality,
    String? format,
    String? background,
    String? provider,
    String? apiKey,
    String? baseUrl,
    List<ReferenceImageInput> referenceImages = const <ReferenceImageInput>[],
  }) async {
    final generator = _imageGenerator;
    if (generator == null) {
      return _unsupportedToolResult('generate_image');
    }
    if (generator is ImageGenerator) {
      return generator(
        prompt: prompt,
        model: model,
        size: size,
        quality: quality,
        format: format,
        background: background,
        provider: provider,
        apiKey: apiKey,
        baseUrl: baseUrl,
        referenceImages: referenceImages,
      );
    }
    if (referenceImages.isNotEmpty) {
      return const ToolResult(
        toolName: 'generate_image',
        status: ToolExecutionStatus.failure,
        summary: '编辑图片失败：当前生图适配器不支持参考图片',
        data: {'reason': 'image_editing_not_supported'},
        errorMessage: 'image_editing_not_supported',
      );
    }
    return generator(
      prompt: prompt,
      model: model,
      size: size,
      quality: quality,
      format: format,
      background: background,
      provider: provider,
      apiKey: apiKey,
      baseUrl: baseUrl,
    );
  }

  String _historyExcerpt(String text, int hitStart, int hitEnd) {
    const width = 240;
    if (text.length <= width) return text.trim();
    final padding = (width - (hitEnd - hitStart)).clamp(0, width) ~/ 2;
    var start = (hitStart - padding).clamp(0, text.length - width);
    var end = start + width;
    // RegExp offsets are UTF-16. Never cut a supplementary character in half.
    bool insidePair(int index) =>
        index < text.length && (text.codeUnitAt(index) & 0xfc00) == 0xdc00;
    if (insidePair(start)) start++;
    if (insidePair(end)) end--;
    final excerpt = text.substring(start, end).trim();
    return '${start > 0 ? '…' : ''}$excerpt${end < text.length ? '…' : ''}';
  }

  /// Normalizes the "adapter not wired yet" case into a stable failure result
  /// so the UI can render it without special-case exception handling.
  ToolResult _unsupportedToolResult(String toolName) {
    return ToolResult(
      toolName: toolName,
      status: ToolExecutionStatus.failure,
      summary: '工具暂不可用：$toolName',
      data: const {
        'reason': 'unsupported_tool',
      },
      errorMessage: 'unsupported_tool',
    );
  }
}
