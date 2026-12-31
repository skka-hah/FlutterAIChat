import '../models/chat_event.dart';
import '../models/chat_group.dart';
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
const _maxGroupTitleRunes = 80;
const _lookback = Duration(days: 30);

/// Boundary for reusing saved webpage fetch excerpts.
enum HistorySourceScope {
  current('current'),
  allLocal('all_local');

  const HistorySourceScope(this.wireValue);

  final String wireValue;

  static HistorySourceScope? fromWireValue(Object? value) {
    if (value is! String) return null;
    for (final scope in values) {
      if (scope.wireValue == value) return scope;
    }
    return null;
  }
}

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

/// Finds bounded excerpts from completed tasks in the owning local chat, or
/// across all local chats when [scope] is [HistorySourceScope.allLocal].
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
  HistorySourceScope scope = HistorySourceScope.current,
}) async {
  final currentGroup = await storage.getGroupById(groupId);
  if (beforeMessageId <= 0 ||
      currentTurnId <= 0 ||
      currentGroup?.isLocal != true) {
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
  final currentTurns = <int>{};
  final repository = ChatTurnRepository(storage);
  for (final row in completed) {
    final turn = await storage.getTurn(row.turnId);
    if (turn == null ||
        turn.groupId != groupId ||
        turn.status != ChatTurnStatus.completed ||
        turn.id! >= currentTurnId) {
      continue;
    }
    currentTurns
        .addAll(await repository.taskTurnIds(turn, limit: _maxLinkedTurns));
  }
  final from = now.subtract(_lookback);
  final events = <ChatEvent>[
    ...await storage.recentWebFetchEvents(
      groupId,
      turnIds: currentTurns,
      from: from,
      through: now,
      limit: _maxCandidates,
    ),
  ];

  final localGroupsById = <int, ChatGroup>{groupId: currentGroup!};
  final verifiedForeignTurns = <int, Set<int>>{};
  if (scope == HistorySourceScope.allLocal) {
    final crossEvents = await storage.recentCrossGroupWebFetchEvents(
      excludeGroupId: groupId,
      from: from,
      through: now,
      limit: _maxCandidates,
    );
    if (crossEvents.isNotEmpty) {
      for (final group in await storage.getAllGroups()) {
        if (group.id != null && group.isLocal) {
          localGroupsById[group.id!] = group;
        }
      }
      final foreignGroupIds = {
        for (final event in crossEvents)
          if (localGroupsById.containsKey(event.groupId)) event.groupId,
      };
      for (final foreignGroupId in foreignGroupIds) {
        verifiedForeignTurns[foreignGroupId] =
            await _deliveredLocalTurnIds(storage, repository, foreignGroupId);
      }
      for (final event in crossEvents) {
        final allowedTurns = verifiedForeignTurns[event.groupId];
        if (allowedTurns != null && allowedTurns.contains(event.turnId)) {
          events.add(event);
        }
      }
      events.sort((a, b) {
        final recent = b.createdAt.compareTo(a.createdAt);
        return recent != 0 ? recent : (b.id ?? 0).compareTo(a.id ?? 0);
      });
    }
  }

  final patterns = queries
      .map((query) =>
          RegExp(RegExp.escape(query), caseSensitive: false, unicode: true))
      .toList(growable: false);
  final urlFilter = sourceUrl?.removeFragment();
  final seen = <Uri>{};
  final sources = <Map<String, dynamic>>[];
  final limit = maxResults.clamp(1, 3);
  for (final event in events) {
    final isCurrentGroup = event.groupId == groupId;
    final allowed = isCurrentGroup
        ? currentTurns.contains(event.turnId)
        : scope == HistorySourceScope.allLocal &&
            (verifiedForeignTurns[event.groupId]?.contains(event.turnId) ??
                false);
    if (!allowed || event.eventType != ChatEventType.toolResult) {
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
    final ownerGroup = localGroupsById[event.groupId];
    final groupTitle = ownerGroup == null
        ? null
        : String.fromCharCodes(ownerGroup.title
            .trim()
            .replaceAll(RegExp(r'\s+'), ' ')
            .runes
            .take(_maxGroupTitleRunes));
    sources.add({
      'url': url.toString(),
      'title': title,
      'excerpt': excerpt,
      'retrievedAt': event.createdAt.toUtc().toIso8601String(),
      'truncated': processed || start != 0 || excerpt.length < rawText.length,
      'sourceTurnId': event.turnId,
      if (scope == HistorySourceScope.allLocal) ...{
        'sourceGroupId': event.groupId,
        if (groupTitle != null && groupTitle.isNotEmpty)
          'sourceGroupTitle': groupTitle,
      },
    });
    if (sources.length >= limit) break;
  }
  return ToolResult(
    toolName: _tool,
    status: ToolExecutionStatus.success,
    summary: sources.isEmpty ? '未找到可复用的网页来源' : '找到 ${sources.length} 项已读取的网页来源',
    data: {
      'range': 'sources',
      if (scope == HistorySourceScope.allLocal) 'scope': scope.wireValue,
      'sources': sources,
    },
  );
}

/// Returns delivered completed turns (and their compaction ancestors) for a
/// local conversation, ensuring abandoned or failed chains are excluded.
Future<Set<int>> _deliveredLocalTurnIds(
  LocalChatHistory storage,
  ChatTurnRepository repository,
  int groupId,
) async {
  final turns = await storage.getTurnsByGroup(groupId);
  final delivered = <int>{};
  for (final turn in turns) {
    final id = turn.id;
    if (id == null ||
        turn.groupId != groupId ||
        turn.status != ChatTurnStatus.completed) {
      continue;
    }
    if (turn.userInput.trim().isEmpty ||
        (turn.finalResponseText?.trim().isEmpty ?? true)) {
      continue;
    }
    delivered.addAll(await repository.taskTurnIds(turn, limit: _maxLinkedTurns));
  }
  return delivered;
}
