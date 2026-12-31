import 'dart:convert';

import 'package:ai_chat/models/agent/chat_turn_step.dart';
import 'package:ai_chat/models/artifact/artifact_record.dart';
import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/models/session/session_context_snapshot.dart';
import 'package:ai_chat/models/session/session_runtime_config.dart';
import 'package:ai_chat/models/session/session_runtime_marker.dart';
import 'package:ai_chat/storage/chat_storage.dart';

/// In-memory [ChatStorage] implementation for unit and widget tests.
///
/// Supports full CRUD for groups, messages, attachments, turns, steps, events,
/// artifacts, session snapshots, runtime configs, and runtime markers, along
/// with operation recording and optional failure injection.
class FakeChatStorage implements ChatStorage {
  FakeChatStorage({
    Iterable<ChatGroup>? initialGroups,
    Map<int, List<ChatMessage>>? initialMessagesByGroup,
    Map<int, SessionRuntimeConfig>? initialRuntimeConfigs,
    this.databaseConnected = true,
  }) {
    if (initialGroups != null) {
      for (final group in initialGroups) {
        final id = group.id ?? _nextGroupId++;
        if (id >= _nextGroupId) {
          _nextGroupId = id + 1;
        }
        groups[id] = group.copyWith(id: id);
      }
    }
    if (initialMessagesByGroup != null) {
      for (final entry in initialMessagesByGroup.entries) {
        final seeded = <ChatMessage>[];
        for (final message in entry.value) {
          final id = message.id ?? _nextMessageId++;
          if (id >= _nextMessageId) {
            _nextMessageId = id + 1;
          }
          seeded.add(message.copyWith(id: id));
          if (message.attachments.isNotEmpty) {
            messageAttachments[id] =
                List<ChatAttachment>.from(message.attachments);
          }
        }
        messagesByGroup[entry.key] = seeded;
      }
    }
    if (initialRuntimeConfigs != null) {
      for (final entry in initialRuntimeConfigs.entries) {
        final config = entry.value;
        final id = config.id ?? _nextRuntimeConfigId++;
        if (id >= _nextRuntimeConfigId) {
          _nextRuntimeConfigId = id + 1;
        }
        runtimeConfigsByGroup[entry.key] = config.copyWith(id: id);
      }
    }
  }

  /// Returned by [testDatabaseConnection].
  bool databaseConnected;

  /// One-shot error thrown by the very next storage method invocation, then
  /// automatically cleared.
  Object? errorOnNextOperation;

  /// Persistent error map keyed by method name (for example `'insertMessage'`).
  final Map<String, Object> operationErrors = <String, Object>{};

  final Map<String, Object> _oneShotOperationErrors = <String, Object>{};

  /// Chronological list of storage method names called on this fake.
  final List<String> recordedOperations = <String>[];

  final Map<int, ChatGroup> groups = <int, ChatGroup>{};
  final Map<int, List<ChatMessage>> messagesByGroup =
      <int, List<ChatMessage>>{};
  final Map<int, List<ChatAttachment>> messageAttachments =
      <int, List<ChatAttachment>>{};
  final Map<int, ChatTurn> turns = <int, ChatTurn>{};
  final Map<int, ChatTurnStep> turnSteps = <int, ChatTurnStep>{};
  final List<ChatEvent> events = <ChatEvent>[];
  final List<ArtifactRecord> artifactRecords = <ArtifactRecord>[];
  final Map<int, List<SessionContextSnapshot>> snapshotsByGroup =
      <int, List<SessionContextSnapshot>>{};
  final Map<int, SessionRuntimeConfig> runtimeConfigsByGroup =
      <int, SessionRuntimeConfig>{};
  final Map<int, List<SessionRuntimeMarker>> runtimeMarkersByGroup =
      <int, List<SessionRuntimeMarker>>{};

  /// Convenience audit trails for write assertions.
  final List<ChatMessage> insertedMessages = <ChatMessage>[];
  final List<({int messageId, List<ChatAttachment> attachments})>
      insertedAttachments =
      <({int messageId, List<ChatAttachment> attachments})>[];
  final List<({int messageId, String? reasoningContent})>
      updatedReasoningCalls = <({int messageId, String? reasoningContent})>[];

  int _nextGroupId = 1;
  int _nextMessageId = 1;
  int _nextTurnId = 1;
  int _nextTurnStepId = 1;
  int _nextEventId = 1;
  int _nextArtifactId = 1;
  int _nextSnapshotId = 1;
  int _nextRuntimeConfigId = 1;
  int _nextRuntimeMarkerId = 1;

  /// Injects an error to throw whenever [operation] is called.
  void failOperation(String operation, Object error) {
    operationErrors[operation] = error;
  }

  /// Injects a one-shot error to throw the next time [operation] is called,
  /// then clears it automatically.
  void failOperationOnce(String operation, Object error) {
    _oneShotOperationErrors[operation] = error;
  }

  /// Clears all persistent and one-shot injected errors.
  void clearErrors() {
    errorOnNextOperation = null;
    _oneShotOperationErrors.clear();
    operationErrors.clear();
  }

  void _recordAndCheckError(String operation) {
    recordedOperations.add(operation);
    final oneShot = errorOnNextOperation;
    if (oneShot != null) {
      errorOnNextOperation = null;
      throw oneShot;
    }
    final oneShotForOp = _oneShotOperationErrors.remove(operation);
    if (oneShotForOp != null) {
      throw oneShotForOp;
    }
    final persistent = operationErrors[operation];
    if (persistent != null) {
      throw persistent;
    }
  }

  @override
  Future<int> insertGroup(ChatGroup group) async {
    _recordAndCheckError('insertGroup');
    final id = group.id ?? _nextGroupId++;
    if (id >= _nextGroupId) {
      _nextGroupId = id + 1;
    }
    groups[id] = group.copyWith(id: id);
    return id;
  }

  @override
  Future<List<ChatGroup>> getAllGroups() async {
    _recordAndCheckError('getAllGroups');
    final list = groups.values.toList()
      ..sort((a, b) => b.lastMessageAt.compareTo(a.lastMessageAt));
    return list;
  }

  @override
  Future<ChatGroup?> getGroupById(int id) async {
    _recordAndCheckError('getGroupById');
    return groups[id];
  }

  @override
  Future<ChatGroup?> getLatestGroup() async {
    _recordAndCheckError('getLatestGroup');
    if (groups.isEmpty) {
      return null;
    }
    final list = groups.values.toList()
      ..sort((a, b) => b.lastMessageAt.compareTo(a.lastMessageAt));
    return list.first;
  }

  @override
  Future<void> updateGroupLastMessageTime(int groupId) async {
    _recordAndCheckError('updateGroupLastMessageTime');
    final existing = groups[groupId];
    if (existing != null) {
      groups[groupId] = existing.copyWith(lastMessageAt: DateTime.now());
    }
  }

  @override
  Future<void> updateGroupWorkspaceId(int groupId, String? workspaceId) async {
    _recordAndCheckError('updateGroupWorkspaceId');
    final existing = groups[groupId];
    if (existing != null) {
      groups[groupId] = existing.copyWith(workspaceId: workspaceId);
    }
  }

  @override
  Future<void> updateGroupSystemPrompt(
    int groupId,
    String? systemPrompt,
  ) async {
    _recordAndCheckError('updateGroupSystemPrompt');
    final existing = groups[groupId];
    if (existing != null) {
      groups[groupId] = ChatGroup(
        id: existing.id,
        title: existing.title,
        createdAt: existing.createdAt,
        lastMessageAt: existing.lastMessageAt,
        systemPrompt: systemPrompt,
        isSummarized: existing.isSummarized,
        workspaceId: existing.workspaceId,
        backendId: existing.backendId,
        backendSessionId: existing.backendSessionId,
      );
    }
  }

  @override
  Future<void> updateGroupTitle(
    int groupId,
    String title, {
    bool isSummarized = true,
  }) async {
    _recordAndCheckError('updateGroupTitle');
    final existing = groups[groupId];
    if (existing != null) {
      groups[groupId] = existing.copyWith(
        title: title,
        isSummarized: isSummarized,
      );
    }
  }

  @override
  Future<void> deleteGroup(int groupId) async {
    _recordAndCheckError('deleteGroup');
    groups.remove(groupId);
    final removedMessages =
        messagesByGroup.remove(groupId) ?? const <ChatMessage>[];
    for (final message in removedMessages) {
      if (message.id != null) {
        messageAttachments.remove(message.id);
      }
    }
    final removedTurnIds = turns.values
        .where((turn) => turn.groupId == groupId)
        .map((turn) => turn.id)
        .whereType<int>()
        .toSet();
    turns.removeWhere((_, turn) => turn.groupId == groupId);
    turnSteps.removeWhere((_, step) => removedTurnIds.contains(step.turnId));
    events.removeWhere((event) => event.groupId == groupId);
    artifactRecords.removeWhere((record) => record.groupId == groupId);
    snapshotsByGroup.remove(groupId);
    runtimeConfigsByGroup.remove(groupId);
    runtimeMarkersByGroup.remove(groupId);
  }

  @override
  Future<int> insertTurn(ChatTurn turn) async {
    _recordAndCheckError('insertTurn');
    final id = turn.id ?? _nextTurnId++;
    if (id >= _nextTurnId) {
      _nextTurnId = id + 1;
    }
    turns[id] = turn.copyWith(id: id);
    return id;
  }

  @override
  Future<ChatTurn?> getTurn(int id) async {
    _recordAndCheckError('getTurn');
    return turns[id];
  }

  @override
  Future<List<ChatTurn>> getTurnsByGroup(int groupId) async {
    _recordAndCheckError('getTurnsByGroup');
    final list = turns.values
        .where((turn) => turn.groupId == groupId)
        .toList()
      ..sort((a, b) => (a.id ?? 0).compareTo(b.id ?? 0));
    return list;
  }

  @override
  Future<void> updateTurn(ChatTurn turn) async {
    _recordAndCheckError('updateTurn');
    final id = turn.id;
    if (id != null) {
      turns[id] = turn;
    }
  }

  @override
  Future<int> insertTurnStep(ChatTurnStep step) async {
    _recordAndCheckError('insertTurnStep');
    final id = step.id ?? _nextTurnStepId++;
    if (id >= _nextTurnStepId) {
      _nextTurnStepId = id + 1;
    }
    turnSteps[id] = step.copyWith(id: id);
    return id;
  }

  @override
  Future<ChatTurnStep?> getTurnStep(int id) async {
    _recordAndCheckError('getTurnStep');
    return turnSteps[id];
  }

  @override
  Future<List<ChatTurnStep>> getTurnSteps(int turnId) async {
    _recordAndCheckError('getTurnSteps');
    final list = turnSteps.values
        .where((step) => step.turnId == turnId)
        .toList()
      ..sort((a, b) {
        final stepCmp = a.stepIndex.compareTo(b.stepIndex);
        return stepCmp != 0 ? stepCmp : (a.id ?? 0).compareTo(b.id ?? 0);
      });
    return list;
  }

  @override
  Future<void> updateTurnStep(ChatTurnStep step) async {
    _recordAndCheckError('updateTurnStep');
    final id = step.id;
    if (id != null) {
      turnSteps[id] = step;
    }
  }

  @override
  Future<int> insertOrReplaceArtifactRecord(ArtifactRecord record) async {
    _recordAndCheckError('insertOrReplaceArtifactRecord');
    final existingIndex = artifactRecords.indexWhere(
      (item) =>
          item.groupId == record.groupId &&
          item.artifactId == record.artifactId,
    );
    if (existingIndex >= 0) {
      final existingId = artifactRecords[existingIndex].id ?? _nextArtifactId++;
      artifactRecords[existingIndex] = record.copyWith(id: existingId);
      return existingId;
    }
    final id = record.id ?? _nextArtifactId++;
    if (id >= _nextArtifactId) {
      _nextArtifactId = id + 1;
    }
    artifactRecords.add(record.copyWith(id: id));
    return id;
  }

  @override
  Future<ArtifactRecord?> getArtifactRecord({
    required int groupId,
    required String artifactId,
  }) async {
    _recordAndCheckError('getArtifactRecord');
    for (final record in artifactRecords) {
      if (record.groupId == groupId && record.artifactId == artifactId) {
        return record;
      }
    }
    return null;
  }

  @override
  Future<ArtifactRecord?> getArtifactRecordByPath({
    required int groupId,
    required String sourcePath,
  }) async {
    _recordAndCheckError('getArtifactRecordByPath');
    for (final record in artifactRecords) {
      if (record.groupId == groupId && record.sourcePath == sourcePath) {
        return record;
      }
    }
    return null;
  }

  @override
  Future<List<ArtifactRecord>> listArtifactRecordsForGroup(int groupId) async {
    _recordAndCheckError('listArtifactRecordsForGroup');
    final list = artifactRecords
        .where((record) => record.groupId == groupId)
        .toList()
      ..sort((a, b) => b.lastUpdatedAt.compareTo(a.lastUpdatedAt));
    return list;
  }

  @override
  Future<void> updateArtifactRecord(ArtifactRecord record) async {
    _recordAndCheckError('updateArtifactRecord');
    final index = artifactRecords.indexWhere(
      (item) =>
          (record.id != null && item.id == record.id) ||
          (item.groupId == record.groupId &&
              item.artifactId == record.artifactId),
    );
    if (index >= 0) {
      artifactRecords[index] = record;
    }
  }

  @override
  Future<int> insertEvent(ChatEvent event) async {
    _recordAndCheckError('insertEvent');
    final id = event.id ?? _nextEventId++;
    if (id >= _nextEventId) {
      _nextEventId = id + 1;
    }
    events.add(event.copyWith(id: id));
    return id;
  }

  @override
  Future<int> getNextEventSequence(int turnId) async {
    _recordAndCheckError('getNextEventSequence');
    var maxSeq = 0;
    for (final event in events) {
      if (event.turnId == turnId && event.sequence > maxSeq) {
        maxSeq = event.sequence;
      }
    }
    return maxSeq + 1;
  }

  @override
  Future<List<ChatEvent>> getEventsByTurn(int turnId) async {
    _recordAndCheckError('getEventsByTurn');
    final list = events.where((event) => event.turnId == turnId).toList()
      ..sort((a, b) {
        final seqCmp = a.sequence.compareTo(b.sequence);
        return seqCmp != 0 ? seqCmp : (a.id ?? 0).compareTo(b.id ?? 0);
      });
    return list;
  }

  @override
  Future<List<ChatEvent>> getEventsByGroup(int groupId) async {
    _recordAndCheckError('getEventsByGroup');
    final list = events.where((event) => event.groupId == groupId).toList()
      ..sort((a, b) {
        final turnCmp = a.turnId.compareTo(b.turnId);
        if (turnCmp != 0) return turnCmp;
        final seqCmp = a.sequence.compareTo(b.sequence);
        return seqCmp != 0 ? seqCmp : (a.id ?? 0).compareTo(b.id ?? 0);
      });
    return list;
  }

  @override
  Future<int> insertSessionContextSnapshot(
    SessionContextSnapshot snapshot,
  ) async {
    _recordAndCheckError('insertSessionContextSnapshot');
    final id = snapshot.id ?? _nextSnapshotId++;
    if (id >= _nextSnapshotId) {
      _nextSnapshotId = id + 1;
    }
    final stored = snapshot.copyWith(id: id);
    (snapshotsByGroup[snapshot.groupId] ??= <SessionContextSnapshot>[])
        .add(stored);
    return id;
  }

  @override
  Future<SessionContextSnapshot?> getLatestSessionContextSnapshotByGroup(
    int groupId,
  ) async {
    _recordAndCheckError('getLatestSessionContextSnapshotByGroup');
    final list = snapshotsByGroup[groupId];
    if (list == null || list.isEmpty) {
      return null;
    }
    return list.last;
  }

  @override
  Future<void> updateSessionContextSnapshot(
    SessionContextSnapshot snapshot,
  ) async {
    _recordAndCheckError('updateSessionContextSnapshot');
    final list = snapshotsByGroup[snapshot.groupId];
    if (list == null) {
      return;
    }
    final index = list.indexWhere((item) => item.id == snapshot.id);
    if (index >= 0) {
      list[index] = snapshot;
    }
  }

  @override
  Future<int> insertSessionRuntimeConfig(SessionRuntimeConfig config) async {
    _recordAndCheckError('insertSessionRuntimeConfig');
    final id = config.id ?? _nextRuntimeConfigId++;
    if (id >= _nextRuntimeConfigId) {
      _nextRuntimeConfigId = id + 1;
    }
    runtimeConfigsByGroup[config.groupId] = config.copyWith(id: id);
    return id;
  }

  @override
  Future<SessionRuntimeConfig?> getSessionRuntimeConfigByGroup(
    int groupId,
  ) async {
    _recordAndCheckError('getSessionRuntimeConfigByGroup');
    return runtimeConfigsByGroup[groupId];
  }

  @override
  Future<void> updateSessionRuntimeConfig(SessionRuntimeConfig config) async {
    _recordAndCheckError('updateSessionRuntimeConfig');
    runtimeConfigsByGroup[config.groupId] = config;
  }

  @override
  Future<int> insertSessionRuntimeMarker(SessionRuntimeMarker marker) async {
    _recordAndCheckError('insertSessionRuntimeMarker');
    final id = marker.id ?? _nextRuntimeMarkerId++;
    if (id >= _nextRuntimeMarkerId) {
      _nextRuntimeMarkerId = id + 1;
    }
    final stored = marker.copyWith(id: id);
    (runtimeMarkersByGroup[marker.groupId] ??= <SessionRuntimeMarker>[])
        .add(stored);
    return id;
  }

  @override
  Future<SessionRuntimeMarker?> getLatestSessionRuntimeMarkerByGroup(
    int groupId,
  ) async {
    _recordAndCheckError('getLatestSessionRuntimeMarkerByGroup');
    final list = runtimeMarkersByGroup[groupId];
    if (list == null || list.isEmpty) {
      return null;
    }
    return list.last;
  }

  @override
  Future<void> updateSessionRuntimeMarker(SessionRuntimeMarker marker) async {
    _recordAndCheckError('updateSessionRuntimeMarker');
    final list = runtimeMarkersByGroup[marker.groupId];
    if (list == null) {
      return;
    }
    final index = list.indexWhere((item) => item.id == marker.id);
    if (index >= 0) {
      list[index] = marker;
    }
  }

  @override
  Future<int> insertMessage(ChatMessage message, int groupId) async {
    _recordAndCheckError('insertMessage');
    final id = message.id ?? _nextMessageId++;
    if (id >= _nextMessageId) {
      _nextMessageId = id + 1;
    }
    final stored = message.copyWith(id: id);
    (messagesByGroup[groupId] ??= <ChatMessage>[]).add(stored);
    insertedMessages.add(stored);
    if (message.attachments.isNotEmpty) {
      messageAttachments[id] = List<ChatAttachment>.from(message.attachments);
    }
    final group = groups[groupId];
    if (group != null) {
      groups[groupId] = group.copyWith(lastMessageAt: stored.timestamp);
    }
    return id;
  }

  @override
  Future<void> insertMessageAttachments(
    int messageId,
    List<ChatAttachment> attachments,
  ) async {
    _recordAndCheckError('insertMessageAttachments');
    final copy = List<ChatAttachment>.from(attachments);
    messageAttachments[messageId] = copy;
    insertedAttachments.add((messageId: messageId, attachments: copy));
  }

  @override
  Future<List<ChatAttachment>> getMessageAttachments(int messageId) async {
    _recordAndCheckError('getMessageAttachments');
    return List<ChatAttachment>.from(
      messageAttachments[messageId] ?? const <ChatAttachment>[],
    );
  }

  @override
  Stream<ChatMessage> messagesForSearch(
    int groupId, {
    int? beforeMessageId,
  }) async* {
    _recordAndCheckError('messagesForSearch');
    final source = List<ChatMessage>.from(
      messagesByGroup[groupId] ?? const <ChatMessage>[],
    )..sort((a, b) {
        final tsCmp = b.timestamp.compareTo(a.timestamp);
        if (tsCmp != 0) return tsCmp;
        return (b.id ?? 0).compareTo(a.id ?? 0);
      });
    for (final message in source) {
      final id = message.id;
      if (beforeMessageId != null && id != null && id >= beforeMessageId) {
        continue;
      }
      yield message;
    }
  }

  @override
  Future<List<ChatMessage>> getMessagesByGroup(int groupId) async {
    _recordAndCheckError('getMessagesByGroup');
    final list = List<ChatMessage>.from(
      messagesByGroup[groupId] ?? const <ChatMessage>[],
    )..sort(compareChatMessagesForTimeline);
    return list.map(_hydrateMessage).toList(growable: false);
  }

  @override
  Future<List<ChatMessage>> getMessagesByGroupWithPagination({
    required int groupId,
    required int limit,
    required int offset,
  }) async {
    _recordAndCheckError('getMessagesByGroupWithPagination');
    final descending = List<ChatMessage>.from(
      messagesByGroup[groupId] ?? const <ChatMessage>[],
    )..sort((a, b) {
        final tsCmp = b.timestamp.compareTo(a.timestamp);
        if (tsCmp != 0) return tsCmp;
        return (b.id ?? 0).compareTo(a.id ?? 0);
      });
    final page = descending
        .skip(offset)
        .take(limit)
        .map(_hydrateMessage)
        .toList(growable: false);
    return page.reversed.toList(growable: false);
  }

  @override
  Future<int> getGroupMessageCount(int groupId) async {
    _recordAndCheckError('getGroupMessageCount');
    return messagesByGroup[groupId]?.length ?? 0;
  }

  @override
  Future<void> deleteGroupMessages(int groupId) async {
    _recordAndCheckError('deleteGroupMessages');
    final removed = messagesByGroup.remove(groupId) ?? const <ChatMessage>[];
    for (final message in removed) {
      if (message.id != null) {
        messageAttachments.remove(message.id);
      }
    }
  }

  @override
  Future<void> updateMessage(int id, String newText) async {
    _recordAndCheckError('updateMessage');
    _updateMessageById(id, (msg) => msg.copyWith(text: newText));
  }

  @override
  Future<void> updateMessageReasoning(int id, String? reasoningContent) async {
    _recordAndCheckError('updateMessageReasoning');
    updatedReasoningCalls.add(
      (messageId: id, reasoningContent: reasoningContent),
    );
    _updateMessageById(
      id,
      (msg) => ChatMessage(
        id: msg.id,
        text: msg.text,
        role: msg.role,
        timestamp: msg.timestamp,
        status: msg.status,
        reasoningContent: reasoningContent,
        contentType: msg.contentType,
        payloadJson: msg.payloadJson,
        referenceJson: msg.referenceJson,
        attachments: msg.attachments,
      ),
    );
  }

  @override
  Future<void> updateMessageStatus(int id, MessageStatus status) async {
    _recordAndCheckError('updateMessageStatus');
    _updateMessageById(id, (msg) => msg.copyWith(status: status));
  }

  @override
  Future<void> updateStructuredMessage(
    int id, {
    required String text,
    required MessageStatus status,
    required MessageContentType contentType,
    String? payloadJson,
  }) async {
    _recordAndCheckError('updateStructuredMessage');
    Map<String, dynamic>? decodedPayload;
    if (payloadJson != null && payloadJson.isNotEmpty) {
      final decoded = jsonDecode(payloadJson);
      if (decoded is Map) {
        decodedPayload = Map<String, dynamic>.from(decoded);
      }
    }
    _updateMessageById(
      id,
      (msg) => msg.copyWith(
        text: text,
        status: status,
        contentType: contentType,
        payloadJson: decodedPayload,
      ),
    );
  }

  @override
  Future<void> deleteMessage(int id) async {
    _recordAndCheckError('deleteMessage');
    messageAttachments.remove(id);
    for (final list in messagesByGroup.values) {
      list.removeWhere((msg) => msg.id == id);
    }
  }

  @override
  Future<bool> testDatabaseConnection() async {
    _recordAndCheckError('testDatabaseConnection');
    return databaseConnected;
  }

  ChatMessage _hydrateMessage(ChatMessage message) {
    final id = message.id;
    final attachments = id == null
        ? message.attachments
        : (messageAttachments[id] ?? message.attachments);
    if (attachments.isEmpty) {
      return message;
    }
    final nextReferenceJson = <String, dynamic>{
      ...?message.referenceJson,
      'attachments':
          attachments.map((attachment) => attachment.toJson()).toList(),
    };
    return message.copyWith(
      attachments: List<ChatAttachment>.from(attachments),
      referenceJson: nextReferenceJson,
    );
  }

  void _updateMessageById(
    int id,
    ChatMessage Function(ChatMessage current) transform,
  ) {
    for (final list in messagesByGroup.values) {
      for (var i = 0; i < list.length; i++) {
        if (list[i].id == id) {
          list[i] = transform(list[i]);
          return;
        }
      }
    }
  }
}
