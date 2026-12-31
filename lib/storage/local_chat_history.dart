import 'dart:convert';

import '../models/chat_group.dart';
import '../models/chat_event.dart';
import '../models/chat/chat_attachment.dart';
import '../models/chat/send_message_request.dart';
import '../models/chat_message.dart';
import '../models/chat_turn.dart';
import 'chat_storage.dart';

/// A chronological page whose first turn includes its opening user message.
typedef HistoryPage = ({List<ChatMessage> messages, bool hasMore});

/// A chronological set of complete turns with independently pageable ends.
typedef HistoryWindow = ({
  List<ChatMessage> messages,
  bool hasOlder,
  bool hasNewer,
});

/// Opening text and delivered text from one completed turn, without tool state.
typedef HistoryTurn = ({
  int turnId,
  DateTime timestamp,
  String question,
  String answer,
});

/// A match in a persisted, user-visible body. Excerpts exclude tool metadata.
typedef HistoryHit = ({
  ChatGroup group,
  int messageId,
  MessageRole role,
  String excerpt,
});

/// The two local stores can scan text without loading attachment contents and
/// can page by the oldest persisted row instead of a changing UI row count.
mixin LocalChatHistory implements ChatStorage {
  /// Opening and suspended turns in local conversations, ordered for recovery.
  Future<List<ChatTurn>> unfinishedLocalTurns();

  /// Commits the compacted parent and its fresh continuation in one write.
  Future<int> commitCompactionContinuation(
      int parentTurnId, ChatTurn continuation);

  /// The owning persisted terminal answer, without decoding the full turn.
  Future<ChatEvent?> latestFinalAnswer(int groupId, int turnId);

  /// The latest question or approval and events that may have closed it,
  /// ordered by turn sequence. Excludes earlier tool and model output.
  Future<List<ChatEvent>> latestInteractionEvents(int groupId, int turnId);

  /// Cards and possible timeline boundaries from the request onward, in
  /// display order. Never expand attachments, references or reasoning.
  Future<List<ChatMessage>> interactionMessagesSince(
      int groupId, DateTime requestedAt);

  /// Stored types that can introduce or supersede an interaction card.
  static const interactionCardTypes = {
    'actionConfirmation',
    'askUserQuestionPrompt',
    'askUserQuestionResult',
  };

  /// Atomically remove these two persisted rows and any owned transcript.
  /// Returns false for a stale, foreign or unsupported pair.
  Future<bool> deletePlainQuestionAndAnswer({
    required int groupId,
    required int questionId,
    required int answerId,
    required bool Function() canDelete,
  });

  /// Candidate tool results in timeline order.
  /// The optional payload values narrow a lookup before decoding candidates.
  /// Callers must still validate the actual keys and owning action.
  Stream<Map<String, dynamic>> historyToolResults(
    int groupId, {
    required Set<String> toolNames,
    Set<String> payloadValues = const {},
    bool includeOpeningMessage = false,
  });

  /// Local group IDs that currently have at least one matching tool result.
  Future<Set<int>> groupsWithToolResults({
    required Set<String> toolNames,
    bool successOnly = true,
  });

  /// Ready attachments and their persisted message role/time for this group.
  Future<List<Map<String, dynamic>>> conversationAttachmentRows(int groupId);

  /// Match encoded string literals as a prefilter only. Including their
  /// quotation marks avoids matching an ID or tool name by substring.
  static Iterable<String> historyPayloadTokens(Set<String> values) =>
      values.map(jsonEncode);

  /// Fetch the first completed pairs or the closest pairs before a cursor.
  /// Both the turn and its opening message must precede the active request.
  Future<List<HistoryTurn>> completedTextTurns(
    int groupId, {
    required int currentTurnId,
    required int beforeMessageId,
    required int limit,
    int? beforeTurnId,
  });

  /// Saved fetch results in verified earlier turn IDs, newest first.
  Future<List<ChatEvent>> recentWebFetchEvents(
    int groupId, {
    required Set<int> turnIds,
    required DateTime from,
    required DateTime through,
    required int limit,
  });

  /// Saved fetch results from completed turns in other local conversations,
  /// newest first. Excludes [excludeGroupId] and external session backends.
  Future<List<ChatEvent>> recentCrossGroupWebFetchEvents({
    required int excludeGroupId,
    required DateTime from,
    required DateTime through,
    required int limit,
  });

  // Bound the payload transferred and decoded for each candidate. Large or
  // unsupported results remain in history but are outside this lookup.
  static const webFetchPayloadLimit = 524288;
  static const webFetchNameToken = '"toolName":"fetch_webpage"';
  static const webFetchSuccessToken = '"status":"success"';

  /// An explicit skill reminder can precede the opening user event. A
  /// compacted turn instead records its opening message on a status event.
  static HistoryTurn? readHistoryTurn(
    Map<String, dynamic> turn,
    Iterable<Map<String, dynamic>> markers,
    int beforeMessageId,
  ) {
    final first = ChatEvent.firstInputMessageId(
        markers.map(ChatEvent.fromMap), turn['group_id'] as int);
    if (first == null || first <= 0 || first >= beforeMessageId) return null;
    final question = turn['user_input'] as String;
    final answer = turn['final_response_text'] as String;
    if (question.trim().isEmpty || answer.trim().isEmpty) return null;
    return (
      turnId: turn['id'] as int,
      timestamp: DateTime.fromMillisecondsSinceEpoch(turn['created_at'] as int),
      question: question,
      answer: answer,
    );
  }

  /// Exclude reasoning, references and attachment data from both searches.
  static const searchColumns = [
    'id',
    'group_id',
    'role',
    'status',
    'content_type',
    'text',
    'timestamp',
    'payload_json',
  ];

  /// A completed planner note is not a delivered answer, and a failed
  /// terminal message can carry the same final-answer marker as a success.
  static ChatMessage? searchBody(Map<String, dynamic> row) {
    if (row['content_type'] != 'plainText') return null;
    final assistant = row['role'] == MessageRole.assistant.name;
    if (!assistant && row['role'] != MessageRole.user.name) return null;
    if (assistant && row['status'] != MessageStatus.completed.name) return null;
    final message = ChatMessage.fromMap({
      for (final key in searchColumns) key: row[key],
    });
    if (assistant && message.payloadJson?['isFinalAnswer'] != true) return null;
    // Payloads identify the record but are never part of a search result.
    return message..payloadJson = null;
  }

  /// Newest first. A null group requests only searchable columns across groups.
  Stream<Map<String, dynamic>> historyRows({int? groupId, ChatMessage? before});

  /// Oldest first, after a persisted row in timestamp and ID order.
  Stream<Map<String, dynamic>> newerHistoryRows(int groupId, ChatMessage after);

  /// A missing or foreign target returns null without expanding the history.
  Future<HistoryWindow?> historyWindow(
    int groupId, {
    required int aroundMessageId,
    int limit = 20,
  });

  /// A single page lookup avoids decoding the web attachment store per row.
  Future<List<Map<String, dynamic>>> historyAttachmentRows(Set<int> ids);

  /// Read the latest or an older page, in chronological display order.
  Future<HistoryPage> historyPage(
    int groupId, {
    ChatMessage? before,
    int limit = 20,
  }) async {
    assert(limit > 0);
    final page = await _readPage(
      historyRows(groupId: groupId, before: before),
      limit: limit,
    );
    return (
      messages: await _withAttachments(page.messages),
      hasMore: page.hasMore
    );
  }

  /// Read towards the present. Here hasMore means there are newer messages.
  Future<HistoryPage> newerHistoryPage(
    int groupId, {
    required ChatMessage after,
    int limit = 20,
  }) async {
    assert(limit > 0);
    final page = await _readPage(
      newerHistoryRows(groupId, after),
      limit: limit,
      forward: true,
    );
    return (
      messages: await _withAttachments(page.messages),
      hasMore: page.hasMore
    );
  }

  /// The stores provide directional cursors so the Web store can reuse a
  /// single decoded preferences array for both halves of a window.
  Future<HistoryWindow> assembleHistoryWindow({
    required ChatMessage anchor,
    required int limit,
    required Stream<Map<String, dynamic>> Function(ChatMessage) older,
    required Stream<Map<String, dynamic>> newer,
  }) async {
    assert(limit > 0);
    var left = await _readPage(
      older(anchor),
      limit: (limit + 1) ~/ 2,
      anchor: anchor,
    );
    // Even when the left side consumes the budget, finish the target turn.
    final right = await _readPage(
      newer,
      limit: limit - left.messages.length,
      forward: true,
    );
    final missing = limit - left.messages.length - right.messages.length;
    if (missing > 0 && left.hasMore) {
      final extra = await _readPage(older(left.messages.first), limit: missing);
      left = (
        messages: [...extra.messages, ...left.messages],
        hasMore: extra.hasMore
      );
    }
    return (
      messages: await _withAttachments([...left.messages, ...right.messages]),
      hasOlder: left.hasMore,
      hasNewer: right.hasMore,
    );
  }

  /// Accepted follow-ups stay with the opening user message of their turn.
  static bool startsTurn(ChatMessage message) =>
      message.isUser &&
      message.payloadJson?['dispatchMode'] !=
          SendMessageDispatchMode.steer.name;

  Future<HistoryPage> _readPage(
    Stream<Map<String, dynamic>> source, {
    required int limit,
    ChatMessage? anchor,
    bool forward = false,
  }) async {
    final rows = <ChatMessage>[if (anchor != null) anchor];
    var hasMore = false;
    await for (final row in source) {
      final message = ChatMessage.fromMap(row);
      // Backward pages include their first question; forward pages stop
      // just before the next question. An accepted follow-up belongs to both
      // its opening question and its answer, regardless of direction.
      if (rows.length >= limit &&
          (forward ? startsTurn(message) : startsTurn(rows.last))) {
        hasMore = true;
        break;
      }
      rows.add(message);
    }
    return (
      messages: forward ? rows : rows.reversed.toList(),
      hasMore: hasMore
    );
  }

  Future<List<ChatMessage>> _withAttachments(List<ChatMessage> rows) async {
    // Close the SQLite cursor before querying the attachment store.
    final attachmentsById = <int, List<ChatAttachment>>{};
    if (rows.isNotEmpty) {
      final stored =
          await historyAttachmentRows(rows.map((m) => m.id!).toSet());
      for (final attachment in stored) {
        (attachmentsById[attachment['message_id'] as int] ??= [])
            .add(ChatAttachment.fromDatabaseMap(attachment));
      }
    }
    final messages = <ChatMessage>[];
    for (final message in rows) {
      final attachments = attachmentsById[message.id];
      messages.add(attachments == null
          ? message
          : message.copyWith(
              attachments: attachments,
              referenceJson: {
                ...?message.referenceJson,
                'attachments':
                    attachments.map((item) => item.toJson()).toList(),
              },
            ));
    }
    return messages;
  }

  /// Case-folded form used for literal substring prefiltering across Unicode.
  static String normalizeSearchText(String text) => text
      .toLowerCase()
      .replaceAll('\u03c2', '\u03c3')
      .replaceAll('\u017f', 's')
      .replaceAll('\u212a', 'k');

  /// Turkish dotted/dotless I can expand length under Dart's `.toLowerCase()`.
  static bool hasSpecialUnicodeFold(String text) =>
      text.contains('\u0130') || text.contains('\u0131');

  /// Candidate searchable body rows for literal [query] in [groupIds],
  /// newest first. Stores may prefilter via indexes; callers still verify
  /// exact Unicode matching and build bounded excerpts.
  Stream<Map<String, dynamic>> searchBodyCandidates(
    Set<int> groupIds,
    String query,
  ) =>
      historyRows();

  /// Candidate searchable messages in [groupId] matching at least one literal
  /// term in [queries], newest first.
  Stream<ChatMessage> messagesMatchingTerms(
    int groupId, {
    required List<String> queries,
    int? beforeMessageId,
  }) =>
      messagesForSearch(groupId, beforeMessageId: beforeMessageId);

  /// Literal Unicode search. Restrict matches to the supplied local groups,
  /// never planner text, reasoning, tools, or a remote session's cached rows.
  Future<List<HistoryHit>> searchBodies(
    List<ChatGroup> groups,
    String query, {
    int limit = 30,
    bool Function()? cancelled,
  }) async {
    final local = {
      for (final group in groups)
        if (group.id != null && group.isLocal) group.id!: group,
    };
    final term = query.trim();
    if (local.isEmpty || term.isEmpty) return [];
    final pattern =
        RegExp(RegExp.escape(term), caseSensitive: false, unicode: true);
    final hits = <HistoryHit>[];
    await for (final row
        in searchBodyCandidates(local.keys.toSet(), term)) {
      if (cancelled?.call() ?? false) break;
      final group = local[row['group_id']];
      if (group == null || row['content_type'] != 'plainText') continue;
      final text = row['text'] as String;
      final match = pattern.firstMatch(text);
      if (match == null) continue;
      final message = searchBody(row);
      if (message == null) continue;
      final start = (match.start - 10).clamp(0, text.length);
      final end = (match.end + 60).clamp(0, text.length);
      bool splitPair(int index) =>
          index < text.length && (text.codeUnitAt(index) & 0xfc00) == 0xdc00;
      final excerpt = text
          .substring(splitPair(start) ? start + 1 : start,
              splitPair(end) ? end - 1 : end)
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      hits.add((
        group: group,
        messageId: message.id!,
        role: message.role,
        excerpt:
            "${start > 0 ? '…' : ''}$excerpt${end < text.length ? '…' : ''}",
      ));
      if (hits.length >= limit) break;
    }
    return hits;
  }
}
