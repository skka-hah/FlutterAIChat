import '../models/chat_event.dart';
import '../models/chat_turn.dart';
import '../models/tool/tool_result.dart';
import '../repositories/chat_turn_repository.dart';
import '../storage/local_chat_history.dart';
import 'webpage_text.dart';

const _tool = 'search_chat_history';
const _maxCompletedTurns = 12;
const _maxLinkedTurns = 4;
const _maxCandidates = 32;
const _maxSearchRunes = 12000;
const _maxExcerptRunes = 600;
const _lookback = Duration(days: 30);

/// Parses an HTTP source reference for local matching without fetching it.
Uri? historySourceUrl(Object? value) {
  if (value is! String || value.length > 2048) return null;
  final text = value.trim();
  final uri = Uri.tryParse(text);
  if (uri == null ||
      !const {'http', 'https'}.contains(uri.scheme) ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      RegExp(r'[<>\s]').hasMatch(text)) {
    return null;
  }
  return uri.path.isEmpty ? uri.replace(path: '/') : uri;
}

/// Finds bounded excerpts from completed tasks in the owning local chat.
/// The active turn and opening message IDs are supplied by the runtime.
Future<ToolResult> readSavedWebSources({
  required LocalChatHistory storage,
  required int groupId,
  required int currentTurnId,
  required int beforeMessageId,
  required List<String> queries,
  required Uri? sourceUrl,
  required int maxResults,
  required DateTime now,
}) async {
  if (beforeMessageId <= 0 ||
      currentTurnId <= 0 ||
      (await storage.getGroupById(groupId))?.isLocal != true) {
    return const ToolResult(
      toolName: _tool,
      status: ToolExecutionStatus.failure,
      summary: '无法确认本轮对话的来源范围',
      errorMessage: 'history_boundary_unavailable',
    );
  }
  final completed = await storage.completedTextTurns(
    groupId,
    currentTurnId: currentTurnId,
    beforeMessageId: beforeMessageId,
    beforeTurnId: currentTurnId,
    limit: _maxCompletedTurns,
  );
  final turns = <int>{};
  final repository = ChatTurnRepository(storage);
  for (final row in completed) {
    final turn = await storage.getTurn(row.turnId);
    if (turn == null ||
        turn.groupId != groupId ||
        turn.status != ChatTurnStatus.completed ||
        turn.id! >= currentTurnId) {
      continue;
    }
    turns.addAll(await repository.taskTurnIds(turn, limit: _maxLinkedTurns));
  }
  final events = await storage.recentWebFetchEvents(
    groupId,
    turnIds: turns,
    from: now.subtract(_lookback),
    through: now,
    limit: _maxCandidates,
  );
  final patterns = queries
      .map((query) =>
          RegExp(RegExp.escape(query), caseSensitive: false, unicode: true))
      .toList(growable: false);
  final urlFilter = sourceUrl?.removeFragment();
  final seen = <Uri>{};
  final sources = <Map<String, dynamic>>[];
  final limit = maxResults.clamp(1, 3);
  for (final event in events) {
    if (event.groupId != groupId ||
        !turns.contains(event.turnId) ||
        event.eventType != ChatEventType.toolResult) {
      continue;
    }
    final payload = event.payloadJson;
    final data = payload?['data'];
    if (payload == null ||
        payload['toolName'] != 'fetch_webpage' ||
        payload['status'] != ToolExecutionStatus.success.name ||
        payload['errorMessage'] != null ||
        data is! Map) {
      continue;
    }
    final requested = historySourceUrl(data['url']);
    final url = historySourceUrl(data['finalUrl'] ?? data['url']);
    if (url == null) continue;
    final key = url.removeFragment();
    if (seen.contains(key) ||
        (urlFilter != null &&
            urlFilter != key &&
            urlFilter != requested?.removeFragment())) {
      continue;
    }
    final processed = data['processedByModel'] == true;
    final raw = data[processed ? 'rawExcerpt' : 'processedContent'];
    if (raw is! String) continue;
    final rawText = raw.trim();
    if (rawText.isEmpty) continue;
    final title = String.fromCharCodes(
        (readableWebpageTitle(data['title']) ?? url.host).runes.take(160));
    final searchable =
        String.fromCharCodes(rawText.runes.take(_maxSearchRunes));
    final bodyMatch = patterns
        .map((pattern) => pattern.firstMatch(searchable))
        .whereType<RegExpMatch>()
        .firstOrNull;
    if (patterns.isNotEmpty &&
        bodyMatch == null &&
        !patterns.any((pattern) =>
            pattern.hasMatch('$title\n$url\n${requested ?? ''}'))) {
      continue;
    }
    var start = ((bodyMatch?.start ?? 0) - 120).clamp(0, searchable.length);
    if (start > 0 && (searchable.codeUnitAt(start) & 0xfc00) == 0xdc00) start++;
    final excerpt = String.fromCharCodes(
        searchable.substring(start).runes.take(_maxExcerptRunes));
    seen.add(key);
    sources.add({
      'url': url.toString(),
      'title': title,
      'excerpt': excerpt,
      'retrievedAt': event.createdAt.toUtc().toIso8601String(),
      'truncated': processed || start != 0 || excerpt.length < rawText.length,
      'sourceTurnId': event.turnId,
    });
    if (sources.length >= limit) break;
  }
  return ToolResult(
    toolName: _tool,
    status: ToolExecutionStatus.success,
    summary: sources.isEmpty ? '未找到可复用的网页来源' : '找到 ${sources.length} 项已读取的网页来源',
    data: {'range': 'sources', 'sources': sources},
  );
}
