import '../models/chat_group.dart';
import '../models/chat/chat_attachment.dart';
import '../models/chat_message.dart';
import 'chat_storage.dart';

/// A chronological page whose first turn includes its opening user message.
typedef HistoryPage = ({List<ChatMessage> messages, bool hasMore});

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

  /// A single page lookup avoids decoding the web attachment store per row.
  Future<List<Map<String, dynamic>>> historyAttachmentRows(Set<int> ids);

  /// Load at least [limit] rows, extending to a user boundary. During navigation
  /// include the requested row and its question in the same update.
  Future<HistoryPage> historyPage(
    int groupId, {
    ChatMessage? before,
    int limit = 20,
    int? throughMessageId,
  }) async {
    assert(limit > 0);
    final rows = <ChatMessage>[];
    int? firstPageEnd;
    var targetSeen = throughMessageId == null;
    var hasMore = false;
    await for (final row in historyRows(groupId: groupId, before: before)) {
      if (rows.length >= limit && rows.last.isUser) {
        firstPageEnd ??= rows.length;
        if (targetSeen) {
          hasMore = true;
          break;
        }
      }
      final message = ChatMessage.fromMap(row);
      rows.add(message);
      if (message.id == throughMessageId) targetSeen = true;
    }
    // A deleted target must not expand the conversation to its entire history.
    if (!targetSeen && firstPageEnd != null) {
      rows.removeRange(firstPageEnd, rows.length);
      hasMore = true;
    }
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
    for (final message in rows.reversed) {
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
    return (messages: messages, hasMore: hasMore);
  }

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
        if (group.id != null && group.backendId == localAgentBackendId)
          group.id: group,
    };
    final term = query.trim();
    if (local.isEmpty || term.isEmpty) return [];
    final pattern =
        RegExp(RegExp.escape(term), caseSensitive: false, unicode: true);
    final hits = <HistoryHit>[];
    await for (final row in historyRows()) {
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
