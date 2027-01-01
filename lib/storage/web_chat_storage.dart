import '../utils/serial_operations.dart';

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/agent/chat_turn_step.dart';
import '../models/artifact/artifact_record.dart';
import '../models/chat/chat_attachment.dart';
import '../models/chat_group.dart';
import '../models/chat_event.dart';
import '../models/chat_message.dart';
import '../models/chat_turn.dart';
import '../models/response/message_content_type.dart';
import '../models/session/session_context_snapshot.dart';
import '../models/session/session_runtime_config.dart';
import '../models/session/session_runtime_marker.dart';
import '../models/tool/tool_result.dart';
import '../utils/logger.dart';
import 'local_chat_history.dart';
import 'question_answer_deletion.dart';
import 'turn_event_reader.dart';

class WebChatStorage with LocalChatHistory implements TurnEventReader {
  static const String _tag = 'WebChatStorage';
  static const String _eventsKey = 'web.chat_events';
  static const String _groupsKey = 'web.chat_groups';
  static const String _messagesKey = 'web.chat_messages';
  static const String _messageAttachmentsKey = 'web.message_attachments';
  static const String _sessionContextSnapshotsKey =
      'web.session_context_snapshots';
  static const String _sessionRuntimeConfigsKey = 'web.session_runtime_configs';
  static const String _sessionRuntimeMarkersKey = 'web.session_runtime_markers';
  static const String _artifactRegistryKey = 'web.artifact_registry';
  static const String _turnsKey = 'web.chat_turns';
  static const String _turnStepsKey = 'web.chat_turn_steps';
  static const String _assistantStateKey = 'web.assistant_state';
  static const String _deletionKey = 'web.history_deletion';
  static const String _idHighWaterKey = 'web.history_id_high_water';

  static final _writesByPreferences = Expando<SerialOperations>();
  final String? Function(String key) _readRawString;
  final Future<bool> Function(String key, String value) _writeRawString;
  final SerialOperations Function() _createWrites;
  // Initialize the queue when the first operation runs in its caller's zone.
  late final SerialOperations _writes = _createWrites();

  WebChatStorage(SharedPreferences preferences)
      : this._(
          preferences.getString,
          (key, value) async {
            try {
              if (await preferences.setString(key, value)) return true;
            } catch (_) {
              // SharedPreferences changes its cache before persisting a write.
              await preferences.reload();
              rethrow;
            }
            await preferences.reload();
            return false;
          },
          () => _writesByPreferences[preferences] ??= SerialOperations(),
        );

  WebChatStorage._(
      this._readRawString, this._writeRawString, this._createWrites);

  String? _knownDeletion;
  Map<String, dynamic> _deletion = const {};
  int? _legacyAttachmentMessageId;
  String? _cachedMessagesRaw;
  String? _cachedMessagesDeletion;
  List<Map<String, dynamic>>? _cachedMessages;
  Map<int, List<Map<String, dynamic>>>? _cachedMessagesByGroup;

  Map<String, dynamic> _pendingDeletion() {
    final raw = _readRawString(_deletionKey);
    if (raw != _knownDeletion) {
      _knownDeletion = raw;
      _deletion = raw == null || raw.isEmpty
          ? const {}
          : (jsonDecode(raw) as Map).cast<String, dynamic>();
    }
    return _deletion;
  }

  String? _readString(String key) {
    final removal = _pendingDeletion()[key] as Map?;
    final raw = _readRawString(key);
    if (removal == null) return raw;
    if (key == _idHighWaterKey || key == _assistantStateKey) {
      return jsonEncode(removal);
    }
    final rows = raw == null ? const [] : jsonDecode(raw) as List;
    final values = (removal['values'] as List).toSet();
    final minTurnId = removal['minTurnId'] as int?;
    return jsonEncode(rows.where((row) {
      if (row is! Map || !values.contains(row[removal['column']])) return true;
      return minTurnId != null &&
          (row['covered_until_turn_id'] as int? ?? 0) < minTurnId;
    }).toList());
  }

  Future<void> _persistString(String key, String value) async {
    if (!await _writeRawString(key, value)) {
      throw StateError('Unable to persist local chat history');
    }
  }

  Future<void> _finishDeletion() async {
    final pending = _pendingDeletion();
    if (pending.isEmpty) return;
    for (final key in pending.keys) {
      await _persistString(key, _readString(key)!);
    }
    await _persistString(_deletionKey, '');
  }

  Future<void> _writeString(String key, String value) async {
    await _finishDeletion();
    await _persistString(key, value);
  }

  /// One persisted record commits the deletion for every reader. Then remove
  /// the old data; a later write can finish that work after an interruption.
  Future<void> _commitDeletion(Map<String, Object> changes) async {
    await _finishDeletion();
    await _persistString(_deletionKey, jsonEncode(changes));
    try {
      await _finishDeletion();
    } catch (_) {
      Logger.w(_tag, 'Local history deletion cleanup will be retried');
    }
  }

  static Map<String, Object> _removal(String column, Iterable<int> values,
          {int? minTurnId}) =>
      {
        'column': column,
        'values': values.toList(),
        if (minTurnId != null) 'minTurnId': minTurnId,
      };

  /// Uses the same records and serialized writes in an isolated process-local
  /// store. The task's turns never reach the user's conversation catalog.
  factory WebChatStorage.inMemory() {
    final data = <String, String>{};
    return WebChatStorage._(
      (key) => data[key],
      (key, value) async {
        data[key] = value;
        return true;
      },
      SerialOperations.new,
    );
  }

  @override
  Future<int> insertGroup(ChatGroup group) => _writes.run(() async {
        final groups = await _readGroups();
        // Historical group deletions could leave a provider binding behind.
        final configs = await _readSessionRuntimeConfigs();
        final nextId = _nextId([
          ...groups.map((row) => row['id'] as int?),
          ...configs.map((row) => row['group_id'] as int?),
        ], key: _groupsKey);
        final storedGroup = group.copyWith(id: nextId);
        groups.add(storedGroup.toMap());
        await _writeGroups(groups);
        return nextId;
      });

  @override
  Future<List<ChatGroup>> getAllGroups() async {
    final groups = await _readGroups();
    final decodedGroups = groups.map(ChatGroup.fromMap).toList();
    decodedGroups.sort((a, b) {
      final time = b.lastMessageAt.compareTo(a.lastMessageAt);
      if (time != 0) return time;
      return (b.id ?? 0).compareTo(a.id ?? 0);
    });
    return decodedGroups;
  }

  @override
  Future<ChatGroup?> getLatestGroup() async {
    final groups = await getAllGroups();
    if (groups.isEmpty) {
      return null;
    }
    return groups.first;
  }

  @override
  Future<ChatGroup?> getGroupById(int id) async {
    final groups = await getAllGroups();
    for (final g in groups) {
      if (g.id == id) return g;
    }
    return null;
  }

  @override
  Future<void> updateGroupLastMessageTime(int groupId) =>
      _writes.run(() => _updateGroupLastMessageTime(groupId));

  Future<void> _updateGroupLastMessageTime(int groupId) async {
    final groups = await _readGroups();
    final updated = groups.map((group) {
      if (group['id'] != groupId) {
        return group;
      }
      return {
        ...group,
        'last_message_at': DateTime.now().millisecondsSinceEpoch,
      };
    }).toList();
    await _writeGroups(updated);
  }

  @override
  Future<void> updateGroupWorkspaceId(int groupId, String? workspaceId) =>
      _writes.run(() async {
        final groups = await _readGroups();
        final updated = groups.map((group) {
          if (group['id'] != groupId) {
            return group;
          }
          return {
            ...group,
            'workspace_id': workspaceId,
          };
        }).toList();
        await _writeGroups(updated);
      });

  @override
  Future<void> updateGroupSystemPrompt(int groupId, String? systemPrompt) =>
      _writes.run(() async {
        final groups = await _readGroups();
        final updated = groups.map((group) {
          if (group['id'] != groupId) {
            return group;
          }
          return {
            ...group,
            'system_prompt': systemPrompt,
          };
        }).toList();
        await _writeGroups(updated);
      });

  @override
  Future<void> updateGroupTitle(int groupId, String title,
          {bool isSummarized = true}) =>
      _writes.run(() async {
        final groups = await _readGroups();
        final updated = groups.map((group) {
          if (group['id'] != groupId) {
            return group;
          }
          return {
            ...group,
            'title': title,
            'is_summarized': isSummarized ? 1 : 0,
          };
        }).toList();
        await _writeGroups(updated);
      });

  @override
  Future<void> deleteGroup(int groupId) => _writes.run(() async {
        final groups = await _readGroups();
        final turns = await _readTurns();
        final turnSteps = await _readTurnSteps();
        final events = await _readEvents();
        final messages = await _readMessages();
        final messageIds = _ownedIds(messages, groupId);
        final turnIds = _ownedIds(turns, groupId);
        final turnIdSet = turnIds.toSet();
        final stepIdSet = {
          for (final step in turnSteps)
            if (turnIdSet.contains(step['turn_id']) && step['id'] is int)
              step['id'] as int,
        };
        final assistantState = _readAssistantStateMap();
        final updatedAssistantState = _cascadeAssistantDeleteGroup(
          assistantState,
          groupId: groupId,
          deletedTurnIds: turnIdSet,
          deletedStepIds: stepIdSet,
        );
        await _commitDeletion({
          _groupsKey: _removal('id', [groupId]),
          _eventsKey: _removal('group_id', [groupId]),
          _messagesKey: _removal('group_id', [groupId]),
          _messageAttachmentsKey: _removal('message_id', messageIds),
          _sessionContextSnapshotsKey: _removal('group_id', [groupId]),
          _sessionRuntimeConfigsKey: _removal('group_id', [groupId]),
          _sessionRuntimeMarkersKey: _removal('group_id', [groupId]),
          _artifactRegistryKey: _removal('group_id', [groupId]),
          _turnsKey: _removal('group_id', [groupId]),
          _turnStepsKey: _removal('turn_id', turnIds),
          if (updatedAssistantState != null)
            _assistantStateKey: updatedAssistantState,
          _idHighWaterKey: _keepIdHistory({
            _groupsKey: groups,
            _messagesKey: messages,
            _turnsKey: turns,
            _eventsKey: events,
          }),
        });
      });

  Map<String, dynamic> _readAssistantStateMap() {
    final raw = _readString(_assistantStateKey);
    if (raw == null || raw.isEmpty) {
      return {
        'homeGroupId': null,
        'nextTaskId': 1,
        'nextRequestId': 1,
        'tasks': <Map<String, dynamic>>[],
        'requests': <Map<String, dynamic>>[],
      };
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return {
          'homeGroupId': null,
          'nextTaskId': 1,
          'nextRequestId': 1,
          'tasks': <Map<String, dynamic>>[],
          'requests': <Map<String, dynamic>>[],
        };
      }
      final map = decoded.cast<String, dynamic>();
      final tasks = (map['tasks'] as List? ?? const [])
          .whereType<Map>()
          .map((row) => Map<String, dynamic>.from(row))
          .toList();
      final requests = (map['requests'] as List? ?? const [])
          .whereType<Map>()
          .map((row) => Map<String, dynamic>.from(row))
          .toList();
      return {
        'homeGroupId': map['homeGroupId'] as int?,
        'nextTaskId': map['nextTaskId'] as int? ?? 1,
        'nextRequestId': map['nextRequestId'] as int? ?? 1,
        'tasks': tasks,
        'requests': requests,
      };
    } catch (_) {
      return {
        'homeGroupId': null,
        'nextTaskId': 1,
        'nextRequestId': 1,
        'tasks': <Map<String, dynamic>>[],
        'requests': <Map<String, dynamic>>[],
      };
    }
  }

  Map<String, dynamic>? _cascadeAssistantDeleteGroup(
    Map<String, dynamic> state, {
    required int groupId,
    required Set<int> deletedTurnIds,
    required Set<int> deletedStepIds,
  }) {
    final tasks = (state['tasks'] as List).cast<Map<String, dynamic>>();
    final requests = (state['requests'] as List).cast<Map<String, dynamic>>();
    final homeGroupId = state['homeGroupId'] as int?;
    if (homeGroupId == null && tasks.isEmpty && requests.isEmpty) {
      return null;
    }
    if (homeGroupId == groupId) {
      return {
        'homeGroupId': null,
        'nextTaskId': state['nextTaskId'] as int,
        'nextRequestId': state['nextRequestId'] as int,
        'tasks': <Map<String, dynamic>>[],
        'requests': <Map<String, dynamic>>[],
      };
    }
    var changed = false;
    final updatedTasks = [
      for (final task in tasks)
        if (task['group_id'] == groupId)
          (() {
            changed = true;
            return {...task, 'group_id': null};
          })()
        else
          task,
    ];
    final updatedRequests = [
      for (final request in requests)
        if (deletedTurnIds.contains(request['source_turn_id']) ||
            deletedTurnIds.contains(request['turn_id']) ||
            deletedStepIds.contains(request['source_step_id']))
          (() {
            changed = true;
            return {
              ...request,
              if (deletedTurnIds.contains(request['source_turn_id']))
                'source_turn_id': null,
              if (deletedTurnIds.contains(request['turn_id'])) 'turn_id': null,
              if (deletedStepIds.contains(request['source_step_id']))
                'source_step_id': null,
            };
          })()
        else
          request,
    ];
    if (!changed) return null;
    return {
      'homeGroupId': homeGroupId,
      'nextTaskId': state['nextTaskId'] as int,
      'nextRequestId': state['nextRequestId'] as int,
      'tasks': updatedTasks,
      'requests': updatedRequests,
    };
  }

  /// Reads assistant and conversation metadata in one consistent snapshot.
  Future<T> readAssistantSnapshot<T>(
    Future<T> Function(WebAssistantStorageSnapshot snapshot) action,
  ) async {
    final snapshot = WebAssistantStorageSnapshot(
      groups: await _readGroups(),
      runtimeConfigs: await _readSessionRuntimeConfigs(),
      turns: await _readTurns(),
      turnSteps: await _readTurnSteps(),
      assistantState: _readAssistantStateMap(),
      nextGroupId: (groups, configs) => _nextId([
        ...groups.map((row) => row['id'] as int?),
        ...configs.map((row) => row['group_id'] as int?),
      ], key: _groupsKey),
      nextRuntimeConfigId: (configs) =>
          _nextId(configs.map((row) => row['id'] as int?)),
    );
    return action(snapshot);
  }

  /// Runs an atomic, serialized assistant state mutation on Web storage.
  Future<T> runAssistantTransaction<T>(
    Future<T> Function(WebAssistantStorageTransaction tx) action,
  ) =>
      _writes.run(() async {
        await _finishDeletion();
        final groups = await _readGroups();
        final configs = await _readSessionRuntimeConfigs();
        final turns = await _readTurns();
        final turnSteps = await _readTurnSteps();
        final assistantState = _readAssistantStateMap();
        final snapshot = WebAssistantStorageSnapshot(
          groups: groups,
          runtimeConfigs: configs,
          turns: turns,
          turnSteps: turnSteps,
          assistantState: assistantState,
          nextGroupId: (g, c) => _nextId([
            ...g.map((row) => row['id'] as int?),
            ...c.map((row) => row['group_id'] as int?),
          ], key: _groupsKey),
          nextRuntimeConfigId: (c) =>
              _nextId(c.map((row) => row['id'] as int?)),
        );
        final tx = WebAssistantStorageTransaction._(snapshot);
        final result = await action(tx);
        if (!tx._dirtyGroups && !tx._dirtyConfigs && !tx._dirtyAssistant) {
          return result;
        }
        final previousGroups = _readRawString(_groupsKey);
        final previousConfigs = _readRawString(_sessionRuntimeConfigsKey);
        final previousAssistant = _readRawString(_assistantStateKey);
        var wroteGroups = false;
        var wroteConfigs = false;
        try {
          if (tx._dirtyGroups) {
            await _persistString(_groupsKey, jsonEncode(tx.groups));
            wroteGroups = true;
          }
          if (tx._dirtyConfigs) {
            await _persistString(
              _sessionRuntimeConfigsKey,
              jsonEncode(tx.runtimeConfigs),
            );
            wroteConfigs = true;
          }
          if (tx._dirtyAssistant) {
            await _persistString(
              _assistantStateKey,
              jsonEncode(tx.assistantState),
            );
          }
        } catch (_) {
          // Restore prior serialized snapshots on a partial persistence error.
          try {
            if (wroteConfigs) {
              await _writeRawString(
                _sessionRuntimeConfigsKey,
                previousConfigs ?? '[]',
              );
            }
            if (wroteGroups) {
              await _writeRawString(_groupsKey, previousGroups ?? '[]');
            }
            if (previousAssistant != null) {
              await _writeRawString(_assistantStateKey, previousAssistant);
            }
          } catch (_) {
            Logger.w(_tag, 'Assistant transaction rollback failed');
          }
          rethrow;
        }
        return result;
      });

  @override
  Future<List<ChatTurn>> unfinishedLocalTurns() async {
    final localIds = (await _readGroups())
        .map(ChatGroup.fromMap)
        .where((group) => group.isLocal)
        .map((group) => group.id)
        .toSet();
    final turns = (await _readTurns())
        .where((row) =>
            localIds.contains(row['group_id']) &&
            unfinishedTurnStatuses.contains(row['status']))
        .map(ChatTurn.fromMap)
        .toList();
    return turns
      ..sort((a, b) {
        final group = a.groupId.compareTo(b.groupId);
        if (group != 0) return group;
        final created = a.createdAt.compareTo(b.createdAt);
        return created != 0 ? created : a.id!.compareTo(b.id!);
      });
  }

  @override
  Future<bool> deletePlainQuestionAndAnswer({
    required int groupId,
    required int questionId,
    required int answerId,
    required bool Function() canDelete,
  }) =>
      _writes.run(() async {
        if (!canDelete() || (await getGroupById(groupId))?.isLocal != true) {
          return false;
        }
        final messages = await _readMessages();
        final groupMessages =
            messages.where((row) => row['group_id'] == groupId).toList()
              ..sort((a, b) {
                final time =
                    (a['timestamp'] as int).compareTo(b['timestamp'] as int);
                return time != 0
                    ? time
                    : (a['id'] as int).compareTo(b['id'] as int);
              });
        final index =
            groupMessages.indexWhere((row) => row['id'] == questionId);
        if (index < 0 ||
            index + 1 >= groupMessages.length ||
            groupMessages[index + 1]['id'] != answerId) {
          return false;
        }
        final question = ChatMessage.fromMap(groupMessages[index]);
        final answer = ChatMessage.fromMap(groupMessages[index + 1]);
        if (!isPlainQuestionAndAnswer(question, answer)) return false;
        final turnId = answer.payloadJson?['agentTurnId'] as int?;
        final turns = await _readTurns();
        final groupTurns = turns.where((row) => row['group_id'] == groupId);
        if (groupTurns.any((row) =>
            turnId == null || unfinishedTurnStatuses.contains(row['status']))) {
          return false;
        }
        final events = await _readEvents();
        if (turnId != null) {
          final turn =
              groupTurns.where((row) => row['id'] == turnId).singleOrNull;
          final steps = await _readTurnSteps();
          final ownedEvents = events
              .where((row) => row['turn_id'] == turnId)
              .toList()
            ..sort((a, b) =>
                (a['sequence'] as int).compareTo(b['sequence'] as int));
          if (turn == null ||
              steps.any((row) => row['turn_id'] == turnId) ||
              !ownsPlainQuestionAndAnswer(
                turn: ChatTurn.fromMap(turn),
                events: ownedEvents.map(ChatEvent.fromMap).toList(),
                groupId: groupId,
                questionId: questionId,
                answer: answer,
              )) {
            return false;
          }
        }
        if (!canDelete()) return false;
        final ids = [questionId, answerId];
        await _commitDeletion({
          _messagesKey: _removal('id', ids),
          _messageAttachmentsKey: _removal('message_id', ids),
          if (turnId != null) ...{
            _turnsKey: _removal('id', [turnId]),
            _eventsKey: _removal('turn_id', [turnId]),
          },
          _sessionContextSnapshotsKey:
              _removal('group_id', [groupId], minTurnId: turnId),
          _idHighWaterKey: _keepIdHistory({
            _messagesKey: messages,
            if (turnId != null) _turnsKey: turns,
            if (turnId != null) _eventsKey: events,
          }),
        });
        return true;
      });

  static Iterable<int> _ownedIds(
          List<Map<String, dynamic>> rows, int groupId) =>
      rows
          .where((row) => row['group_id'] == groupId)
          .map((row) => row['id'])
          .whereType<int>();

  @override
  Future<int> insertTurn(ChatTurn turn) => _writes.run(() async {
        await _ensureGroupExists(turn.groupId);
        final turns = await _readTurns();
        final nextId =
            _nextId(turns.map((row) => row['id'] as int?), key: _turnsKey);
        turns.add({
          ...turn.toMap(),
          'id': nextId,
        });
        await _writeTurns(turns);
        return nextId;
      });

  @override
  Future<int> commitCompactionContinuation(
          int parentTurnId, ChatTurn continuation) =>
      _writes.run(() async {
        if ((await getGroupById(continuation.groupId))?.isLocal != true) {
          throw StateError('Compaction owner is unavailable');
        }
        final turns = await _readTurns();
        final index = turns.indexWhere((row) =>
            row['id'] == parentTurnId &&
            row['group_id'] == continuation.groupId &&
            row['status'] == ChatTurnStatus.running.name);
        if (index < 0) {
          throw StateError('Compaction parent is no longer running');
        }
        final nextId =
            _nextId(turns.map((row) => row['id'] as int?), key: _turnsKey);
        final parent = ChatTurn.fromMap(turns[index]);
        turns[index] = parent.completeForCompaction(DateTime.now()).toMap();
        turns.add({...continuation.toMap(), 'id': nextId});
        await _writeTurns(turns);
        return nextId;
      });

  @override
  Future<ChatTurn?> getTurn(int id) async {
    final turns = await _readTurns();
    final match = turns.where((turn) => turn['id'] == id);
    if (match.isEmpty) {
      return null;
    }
    return ChatTurn.fromMap(match.first);
  }

  @override
  Future<List<ChatTurn>> getTurnsByGroup(int groupId) async {
    final turns = await _readTurns();
    final filtered = turns.where((turn) => turn['group_id'] == groupId).toList()
      ..sort((a, b) {
        final createdComparison =
            (a['created_at'] as int).compareTo(b['created_at'] as int);
        if (createdComparison != 0) {
          return createdComparison;
        }
        return (a['id'] as int).compareTo(b['id'] as int);
      });
    return filtered.map(ChatTurn.fromMap).toList();
  }

  @override
  Future<void> updateTurn(ChatTurn turn) => _writes.run(() async {
        final turns = await _readTurns();
        final updated = turns.map((storedTurn) {
          if (storedTurn['id'] != turn.id) {
            return storedTurn;
          }
          return turn.toMap();
        }).toList();
        await _writeTurns(updated);
      });

  /// Applies a read-modify-write update to one turn inside the serialized write
  /// queue so concurrent mutations never lose updates or clobber fields.
  Future<void> updateTurnAtomically(
    int turnId,
    ChatTurn Function(ChatTurn current) transform,
  ) =>
      _writes.run(() async {
        final turns = await _readTurns();
        final index = turns.indexWhere((storedTurn) => storedTurn['id'] == turnId);
        if (index < 0) {
          throw StateError('Turn $turnId not found');
        }
        final current = ChatTurn.fromMap(turns[index]);
        turns[index] = transform(current).toMap();
        await _writeTurns(turns);
      });

  @override
  Future<int> insertTurnStep(ChatTurnStep step) => _writes.run(() async {
        final steps = await _readTurnSteps();
        final nextId = _nextId(steps.map((item) => item['id'] as int?));
        steps.add({
          ...step.toMap(),
          'id': nextId,
        });
        await _writeTurnSteps(steps);
        return nextId;
      });

  @override
  Future<ChatTurnStep?> getTurnStep(int id) async {
    final steps = await _readTurnSteps();
    final match = steps.where((step) => step['id'] == id);
    if (match.isEmpty) {
      return null;
    }
    return ChatTurnStep.fromMap(match.first);
  }

  @override
  Future<List<ChatTurnStep>> getTurnSteps(int turnId) async {
    final steps = await _readTurnSteps();
    final filtered = steps.where((step) => step['turn_id'] == turnId).toList()
      ..sort(
          (a, b) => (a['step_index'] as int).compareTo(b['step_index'] as int));
    return filtered.map(ChatTurnStep.fromMap).toList();
  }

  @override
  Future<void> updateTurnStep(ChatTurnStep step) => _writes.run(() async {
        final steps = await _readTurnSteps();
        final updated = steps.map((storedStep) {
          if (storedStep['id'] != step.id) {
            return storedStep;
          }
          return step.toMap();
        }).toList();
        await _writeTurnSteps(updated);
      });

  @override
  Future<int> insertOrReplaceArtifactRecord(ArtifactRecord record) =>
      _writes.run(() async {
        final artifacts = await _readArtifactRegistry();
        final existingIndex = artifacts.indexWhere(
          (item) =>
              item['group_id'] == record.groupId &&
              item['artifact_id'] == record.artifactId,
        );
        if (existingIndex != -1) {
          final existingId = artifacts[existingIndex]['id'] as int?;
          artifacts[existingIndex] = {
            ...record.toMap(),
            'id': existingId ??
                record.id ??
                _nextId(artifacts.map((e) => e['id'] as int?)),
          };
          await _writeArtifactRegistry(artifacts);
          return artifacts[existingIndex]['id'] as int;
        }

        final nextId = _nextId(artifacts.map((item) => item['id'] as int?));
        artifacts.add({
          ...record.toMap(),
          'id': nextId,
        });
        await _writeArtifactRegistry(artifacts);
        return nextId;
      });

  @override
  Future<ArtifactRecord?> getArtifactRecord({
    required int groupId,
    required String artifactId,
  }) async {
    final artifacts = await _readArtifactRegistry();
    final matches = artifacts.where(
      (item) =>
          item['group_id'] == groupId && item['artifact_id'] == artifactId,
    );
    if (matches.isEmpty) {
      return null;
    }
    return ArtifactRecord.fromMap(matches.first);
  }

  @override
  Future<ArtifactRecord?> getArtifactRecordByPath({
    required int groupId,
    required String sourcePath,
  }) async {
    final artifacts = await _readArtifactRegistry();
    final matches = artifacts.where(
      (item) =>
          item['group_id'] == groupId && item['source_path'] == sourcePath,
    );
    if (matches.isEmpty) {
      return null;
    }
    return ArtifactRecord.fromMap(matches.first);
  }

  @override
  Future<List<ArtifactRecord>> listArtifactRecordsForGroup(int groupId) async {
    final artifacts = await _readArtifactRegistry();
    final filtered =
        artifacts.where((item) => item['group_id'] == groupId).toList()
          ..sort((a, b) {
            final createdComparison =
                (a['created_at'] as int).compareTo(b['created_at'] as int);
            if (createdComparison != 0) {
              return createdComparison;
            }
            return (a['id'] as int).compareTo(b['id'] as int);
          });
    return filtered.map(ArtifactRecord.fromMap).toList(growable: false);
  }

  @override
  Future<void> updateArtifactRecord(ArtifactRecord record) =>
      _writes.run(() async {
        final artifacts = await _readArtifactRegistry();
        final updated = artifacts.map((storedArtifact) {
          if (storedArtifact['id'] != record.id) {
            return storedArtifact;
          }
          return record.toMap();
        }).toList();
        await _writeArtifactRegistry(updated);
      });

  @override
  Future<int> insertEvent(ChatEvent event) => _writes.run(() async {
        final events = await _readEvents();
        final nextId =
            _nextId(events.map((row) => row['id'] as int?), key: _eventsKey);
        events.add({
          ...event.toMap(),
          'id': nextId,
        });
        await _writeEvents(events);
        return nextId;
      });

  /// Allocates the next per-turn sequence and appends the event inside one
  /// serialized write transaction so concurrent repositories cannot collide.
  Future<ChatEvent> appendEventAtomically({
    required int turnId,
    required int groupId,
    required ChatEventType eventType,
    MessageRole? role,
    String? status,
    String? content,
    Map<String, dynamic>? payloadJson,
    DateTime? createdAt,
  }) =>
      _writes.run(() async {
        final events = await _readEvents();
        var maxSequence = 0;
        for (final row in events) {
          if (row['turn_id'] != turnId) continue;
          final sequence = row['sequence'];
          if (sequence is int && sequence > maxSequence) {
            maxSequence = sequence;
          }
        }
        final nextId =
            _nextId(events.map((row) => row['id'] as int?), key: _eventsKey);
        final event = ChatEvent(
          id: nextId,
          turnId: turnId,
          groupId: groupId,
          sequence: maxSequence + 1,
          eventType: eventType,
          role: role,
          status: status,
          content: content,
          payloadJson: payloadJson,
          createdAt: createdAt,
        );
        events.add(event.toMap());
        await _writeEvents(events);
        return event;
      });

  @override
  Future<int> getNextEventSequence(int turnId) async {
    final events = await _readEvents();
    var maxSequence = 0;
    for (final event in events) {
      if (event['turn_id'] != turnId) continue;
      final sequence = event['sequence'];
      if (sequence is int && sequence > maxSequence) {
        maxSequence = sequence;
      }
    }
    return maxSequence + 1;
  }

  @override
  Future<ChatEvent?> latestFinalAnswer(int groupId, int turnId) async {
    Map<String, dynamic>? latest;
    for (final row in await _readEvents()) {
      if (row['group_id'] != groupId ||
          row['turn_id'] != turnId ||
          row['event_type'] != ChatEventType.finalAnswer.name ||
          row['role'] != MessageRole.assistant.name) {
        continue;
      }
      if (latest == null) {
        latest = row;
      } else {
        final seqCmp =
            (row['sequence'] as int).compareTo(latest['sequence'] as int);
        if (seqCmp > 0 ||
            (seqCmp == 0 &&
                ((row['id'] as int?) ?? 0) > ((latest['id'] as int?) ?? 0))) {
          latest = row;
        }
      }
    }
    return latest == null ? null : ChatEvent.fromMap(latest);
  }

  @override
  Future<List<ChatEvent>> latestInteractionEvents(
      int groupId, int turnId) async {
    // Preferences holds a single array. Decode nested payloads only for the
    // current request and its possible outcomes, even in a long turn.
    final rows = (await _readEvents())
        .where((row) => row['group_id'] == groupId && row['turn_id'] == turnId);
    int? latest;
    for (final row in rows) {
      if (row['event_type'] == 'assistantToolConfirmation' ||
          row['event_type'] == 'assistantQuestionPrompt') {
        final sequence = row['sequence'] as int;
        if (latest == null || latest < sequence) latest = sequence;
      }
    }
    if (latest == null) return const [];
    const outcomes = {
      'toolExecutionStarted',
      'toolResult',
      'toolError',
      'userInteractionResult',
      'finalAnswer',
    };
    final start = latest;
    return rows
        .where((row) {
          final sequence = row['sequence'] as int;
          return sequence == start ||
              (sequence > start && outcomes.contains(row['event_type']));
        })
        .map(ChatEvent.fromMap)
        .toList()
      ..sort((a, b) => a.sequence.compareTo(b.sequence));
  }

  @override
  Future<List<ChatMessage>> interactionMessagesSince(
      int groupId, DateTime requestedAt) async {
    final start = requestedAt.millisecondsSinceEpoch;
    final rows = (await _readMessages())
        .where((row) =>
            row['group_id'] == groupId &&
            (row['timestamp'] as int) >= start &&
            (row['role'] == 'user' ||
                row['status'] == 'failed' ||
                row['status'] == 'interrupted' ||
                LocalChatHistory.interactionCardTypes
                    .contains(row['content_type']) ||
                (row['payload_json'] as String?)?.contains('"isFinalAnswer"') ==
                    true))
        .toList()
      ..sort(_compareTimelineRows);
    return [
      for (final row in rows)
        ChatMessage.fromMap({
          for (final column in LocalChatHistory.searchColumns)
            column: row[column],
        }),
    ];
  }

  @override
  Future<List<ChatEvent>> getEventsByTurn(int turnId) async {
    final events = await _readEvents();
    final filtered = events
        .where((event) => event['turn_id'] == turnId)
        .toList()
      ..sort((a, b) => (a['sequence'] as int).compareTo(b['sequence'] as int));
    return filtered.map(ChatEvent.fromMap).toList();
  }

  @override
  Future<List<ChatEvent>> getEventsByGroup(int groupId) =>
      _queryGroupEvents(groupId);

  @override
  Future<List<ChatEvent>> getEventsForTurns(int groupId, Set<int> turnIds) =>
      turnIds.isEmpty
          ? Future.value(const [])
          : _queryGroupEvents(groupId, turnIds);

  Future<List<ChatEvent>> _queryGroupEvents(int groupId,
      [Set<int>? ids]) async {
    // Preferences contains one array. Decode nested payloads only for rows
    // that belong to both the selected group and the requested turns.
    final events = await _readEvents();
    return events
        .where((row) =>
            row['group_id'] == groupId &&
            (ids == null || ids.contains(row['turn_id'])))
        .map(ChatEvent.fromMap)
        .toList()
      ..sort(TurnEventReader.compare);
  }

  @override
  Future<int> insertSessionContextSnapshot(SessionContextSnapshot snapshot) =>
      _writes.run(() async {
        final snapshots = await _readSessionContextSnapshots();
        final nextId = _nextId(snapshots.map((item) => item['id'] as int?));
        snapshots.add({
          ...snapshot.toMap(),
          'id': nextId,
        });
        await _writeSessionContextSnapshots(snapshots);
        return nextId;
      });

  static int _compareUpdatedDesc(
      Map<String, dynamic> left, Map<String, dynamic> right) {
    final updated =
        (right['updated_at'] as int).compareTo(left['updated_at'] as int);
    if (updated != 0) return updated;
    return ((right['id'] as int?) ?? 0).compareTo((left['id'] as int?) ?? 0);
  }

  @override
  Future<SessionContextSnapshot?> getLatestSessionContextSnapshotByGroup(
    int groupId,
  ) async {
    final snapshots = await _readSessionContextSnapshots();
    final matches = snapshots
        .where((snapshot) => snapshot['group_id'] == groupId)
        .toList()
      ..sort(_compareUpdatedDesc);
    if (matches.isEmpty) {
      return null;
    }
    return SessionContextSnapshot.fromMap(matches.first);
  }

  @override
  Future<void> updateSessionContextSnapshot(
    SessionContextSnapshot snapshot,
  ) =>
      _writes.run(() async {
        final snapshots = await _readSessionContextSnapshots();
        final updated = snapshots.map((storedSnapshot) {
          if (storedSnapshot['id'] != snapshot.id) {
            return storedSnapshot;
          }
          return snapshot.toMap();
        }).toList();
        await _writeSessionContextSnapshots(updated);
      });

  @override
  Future<int> insertSessionRuntimeConfig(SessionRuntimeConfig config) =>
      _writes.run(() async {
        final configs = await _readSessionRuntimeConfigs();
        final nextId = _nextId(configs.map((item) => item['id'] as int?));
        configs.removeWhere((item) => item['group_id'] == config.groupId);
        configs.add({
          ...config.toMap(),
          'id': nextId,
        });
        await _writeSessionRuntimeConfigs(configs);
        return nextId;
      });

  @override
  Future<SessionRuntimeConfig?> getSessionRuntimeConfigByGroup(
      int groupId) async {
    final configs = await _readSessionRuntimeConfigs();
    final matches = configs
        .where((item) => item['group_id'] == groupId)
        .toList()
      ..sort(_compareUpdatedDesc);
    if (matches.isEmpty) {
      return null;
    }
    return SessionRuntimeConfig.fromMap(matches.first);
  }

  @override
  Future<void> updateSessionRuntimeConfig(SessionRuntimeConfig config) =>
      _writes.run(() async {
        final configs = await _readSessionRuntimeConfigs();
        final updated = configs.map((storedConfig) {
          if (storedConfig['id'] != config.id) {
            return storedConfig;
          }
          return config.toMap();
        }).toList();
        await _writeSessionRuntimeConfigs(updated);
      });

  @override
  Future<int> insertSessionRuntimeMarker(SessionRuntimeMarker marker) =>
      _writes.run(() async {
        final markers = await _readSessionRuntimeMarkers();
        final nextId = _nextId(markers.map((item) => item['id'] as int?));
        markers.add({
          ...marker.toMap(),
          'id': nextId,
        });
        await _writeSessionRuntimeMarkers(markers);
        return nextId;
      });

  @override
  Future<SessionRuntimeMarker?> getLatestSessionRuntimeMarkerByGroup(
    int groupId,
  ) async {
    final markers = await _readSessionRuntimeMarkers();
    final matches = markers
        .where((marker) => marker['group_id'] == groupId)
        .toList()
      ..sort(_compareUpdatedDesc);
    if (matches.isEmpty) {
      return null;
    }
    return SessionRuntimeMarker.fromMap(matches.first);
  }

  @override
  Future<void> updateSessionRuntimeMarker(SessionRuntimeMarker marker) =>
      _writes.run(() async {
        final markers = await _readSessionRuntimeMarkers();
        final updated = markers.map((storedMarker) {
          if (storedMarker['id'] != marker.id) {
            return storedMarker;
          }
          return marker.toMap();
        }).toList();
        await _writeSessionRuntimeMarkers(updated);
      });

  @override
  Future<int> insertMessage(ChatMessage message, int groupId) =>
      _writes.run(() async {
        await _ensureGroupExists(groupId);
        final messages = await _readMessages();
        // Older stores could leave attachments behind after deleting a row.
        _legacyAttachmentMessageId ??= _nextId((await _readMessageAttachments())
                .map((row) => row['message_id'] as int?)) -
            1;
        final nextId = _nextId([
          ...messages.map((row) => row['id'] as int?),
          _legacyAttachmentMessageId,
        ], key: _messagesKey);
        final storedMessage = {
          ...message.copyWith(id: nextId).toMap(),
          'group_id': groupId,
        };
        messages.add(storedMessage);
        await _writeMessages(messages);
        await _updateGroupLastMessageTime(groupId);
        return nextId;
      });

  @override
  Future<void> insertMessageAttachments(
    int messageId,
    List<ChatAttachment> attachments,
  ) =>
      _writes.run(() async {
        final stored = await _readMessageAttachments();
        stored
            .removeWhere((attachment) => attachment['message_id'] == messageId);
        stored.addAll(
          attachments.map(
            (attachment) => attachment.toDatabaseMap(messageId: messageId),
          ),
        );
        await _writeMessageAttachments(stored);
      });

  @override
  Future<List<ChatAttachment>> getMessageAttachments(int messageId) async {
    final stored = await _readMessageAttachments();
    return stored
        .where((attachment) => attachment['message_id'] == messageId)
        .map(ChatAttachment.fromDatabaseMap)
        .toList(growable: false);
  }

  @override
  Future<List<Map<String, dynamic>>> historyAttachmentRows(
          Set<int> ids) async =>
      (await _readMessageAttachments())
          .where((row) => ids.contains(row['message_id']))
          .toList();

  @override
  Future<List<Map<String, dynamic>>> conversationAttachmentRows(
      int groupId) async {
    final owners = {
      for (final row in await _groupMessages(groupId))
        if (row['role'] == MessageRole.user.name ||
            row['role'] == MessageRole.assistant.name &&
                row['content_type'] == MessageContentType.toolResult.wireName)
          row['id']: row,
    };
    return [
      for (final attachment in await _readMessageAttachments())
        if (attachment['status'] == ChatAttachmentStatus.ready.name)
          if (owners[attachment['message_id']] case final owner?)
            {
              ...attachment,
              'owner_role': owner['role'],
              'owner_timestamp': owner['timestamp'],
            },
    ];
  }

  @override
  Future<Set<int>> groupsWithToolResults({
    required Set<String> toolNames,
    bool successOnly = true,
  }) async {
    if (toolNames.isEmpty) return const {};
    final localGroups = {
      for (final row in await _readGroups())
        if (ChatGroup.fromMap(row).isLocal && row['id'] is int) row['id'] as int
    };
    if (localGroups.isEmpty) return const {};
    final matches = <int>{};
    for (final row in _messagesSnapshot()) {
      final groupId = row['group_id'] as int?;
      if (groupId == null ||
          matches.contains(groupId) ||
          !localGroups.contains(groupId)) {
        continue;
      }
      if (row['role'] != MessageRole.assistant.name ||
          row['content_type'] != MessageContentType.toolResult.wireName) {
        continue;
      }
      final rawPayload = row['payload_json'];
      if (rawPayload is! String || rawPayload.isEmpty) continue;
      try {
        final decoded = jsonDecode(rawPayload);
        if (decoded is! Map<String, dynamic>) continue;
        final toolName = decoded['toolName'];
        if (toolName is! String || !toolNames.contains(toolName)) continue;
        if (successOnly &&
            decoded['status'] != ToolExecutionStatus.success.name) {
          continue;
        }
        matches.add(groupId);
      } catch (_) {
        continue;
      }
    }
    return matches;
  }

  @override
  Stream<Map<String, dynamic>> searchBodyCandidates(
    Set<int> groupIds,
    String query,
  ) async* {
    if (groupIds.isEmpty) return;
    final specialFold = LocalChatHistory.hasSpecialUnicodeFold(query);
    final normalized = LocalChatHistory.normalizeSearchText(query);
    final candidates = <Map<String, dynamic>>[];
    for (final row in _messagesSnapshot()) {
      final groupId = row['group_id'] as int?;
      if (groupId == null || !groupIds.contains(groupId)) continue;
      if (row['content_type'] != 'plainText') continue;
      final role = row['role'];
      if (role != MessageRole.user.name &&
          role != MessageRole.assistant.name) {
        continue;
      }
      final text = row['text'];
      if (text is! String) continue;
      if (!specialFold &&
          !LocalChatHistory.normalizeSearchText(text).contains(normalized)) {
        continue;
      }
      candidates.add(row);
    }
    candidates.sort((a, b) => _compareTimelineRows(b, a));
    for (final row in candidates) {
      yield row;
    }
  }

  @override
  Stream<Map<String, dynamic>> historyToolResults(
    int groupId, {
    required Set<String> toolNames,
    Set<String> payloadValues = const {},
    bool includeOpeningMessage = false,
  }) async* {
    if (toolNames.isEmpty) return;
    final names = LocalChatHistory.historyPayloadTokens(toolNames).toList();
    final values =
        LocalChatHistory.historyPayloadTokens(payloadValues).toList();
    final candidates = (await _groupMessages(groupId)).where((row) {
      if (includeOpeningMessage && row['role'] == MessageRole.user.name) {
        return true;
      }
      final payload = row['payload_json'];
      return row['role'] == MessageRole.assistant.name &&
          row['content_type'] == MessageContentType.toolResult.wireName &&
          payload is String &&
          names.any(payload.contains) &&
          (values.isEmpty || values.any(payload.contains));
    }).toList()
      ..sort(_compareTimelineRows);
    int? openingMessage;
    for (final row in candidates) {
      if (row['role'] == MessageRole.user.name) {
        openingMessage = row['id'] as int;
      } else {
        yield {
          for (final key in LocalChatHistory.searchColumns) key: row[key],
          'text': '',
          if (includeOpeningMessage) 'opening_message_id': openingMessage,
        };
      }
    }
  }

  @override
  Future<HistoryWindow?> historyWindow(
    int groupId, {
    required int aroundMessageId,
    int limit = 20,
  }) async {
    final rows = await _timelineRows(groupId);
    final index = rows.indexWhere((row) => row['id'] == aroundMessageId);
    if (index < 0) return null;
    final anchor = ChatMessage.fromMap(rows[index]);
    return assembleHistoryWindow(
      anchor: anchor,
      limit: limit,
      older: (before) => _adjacentRows(rows, before, forward: false),
      newer: _adjacentRows(rows, anchor, forward: true),
    );
  }

  @override
  Stream<Map<String, dynamic>> historyRows({
    int? groupId,
    ChatMessage? before,
  }) async* {
    yield* _adjacentRows(await _timelineRows(groupId), before, forward: false);
  }

  @override
  Stream<Map<String, dynamic>> newerHistoryRows(
      int groupId, ChatMessage after) async* {
    yield* _adjacentRows(await _timelineRows(groupId), after, forward: true);
  }

  Future<List<Map<String, dynamic>>> _timelineRows(int? groupId) async {
    final rows = groupId == null
        ? (await _readMessages())
            .where((row) => row['content_type'] == 'plainText')
            .toList()
        : await _groupMessages(groupId);
    rows.sort(_compareTimelineRows);
    return rows;
  }

  static int _compareTimelineRows(
      Map<String, dynamic> a, Map<String, dynamic> b) {
    final time = (a['timestamp'] as int).compareTo(b['timestamp'] as int);
    return time != 0 ? time : (a['id'] as int).compareTo(b['id'] as int);
  }

  Stream<Map<String, dynamic>> _adjacentRows(
    List<Map<String, dynamic>> rows,
    ChatMessage? boundary, {
    required bool forward,
  }) async* {
    final time = boundary?.timestamp.millisecondsSinceEpoch;
    for (final row in forward ? rows : rows.reversed) {
      if (time != null) {
        final timestamp = row['timestamp'] as int;
        final order = timestamp == time
            ? (row['id'] as int).compareTo(boundary!.id!)
            : timestamp.compareTo(time);
        if (forward ? order <= 0 : order >= 0) continue;
      }
      yield row;
    }
  }

  @override
  Future<List<HistoryTurn>> completedTextTurns(
    int groupId, {
    required int currentTurnId,
    required int beforeMessageId,
    required int limit,
    int? beforeTurnId,
  }) async {
    // The preferences arrays are append-only in ID order. Decode nested
    // payloads only for opening markers of the requested turns.
    final turns = await _readTurns();
    final cursor = beforeTurnId ?? currentTurnId;
    if (!turns.any((t) => t['group_id'] == groupId && t['id'] == cursor)) {
      return const [];
    }
    final ordered = beforeTurnId == null ? turns : turns.reversed;
    final selected = ordered
        .where((turn) {
          if (turn['group_id'] != groupId || turn['status'] != 'completed') {
            return false;
          }
          final id = turn['id'] as int;
          return id < currentTurnId &&
              id < cursor &&
              (turn['user_input'] as String).trim().isNotEmpty &&
              (turn['final_response_text'] as String?)?.trim().isNotEmpty ==
                  true;
        })
        .take(limit)
        .toList(growable: false);
    if (selected.isEmpty) return const [];
    final markers = {
      for (final row in selected) row['id']: <Map<String, dynamic>>[],
    };
    for (final event in await _readEvents()) {
      final inputs = markers[event['turn_id']];
      if (inputs == null ||
          inputs.length >= 3 ||
          event['group_id'] != groupId ||
          event['payload_json'] == null) {
        continue;
      }
      if (event['event_type'] == 'userMessage' ||
          event['event_type'] == 'turnStatus') {
        inputs.add(event);
      }
    }
    return [
      for (final row in selected)
        if (LocalChatHistory.readHistoryTurn(
          row,
          markers[row['id']]!,
          beforeMessageId,
        )
            case final turn?)
          turn,
    ];
  }

  @override
  Future<List<ChatEvent>> recentWebFetchEvents(
    int groupId, {
    required Set<int> turnIds,
    required DateTime from,
    required DateTime through,
    required int limit,
  }) async {
    if (turnIds.isEmpty) return const [];
    return _writes.run(() async {
      final completed = {
        for (final turn in await _readTurns())
          if (turn['group_id'] == groupId &&
              turn['status'] == ChatTurnStatus.completed.name &&
              turnIds.contains(turn['id']))
            turn['id'],
      };
      if (completed.isEmpty) return const <ChatEvent>[];
      final fromMs = from.millisecondsSinceEpoch;
      final throughMs = through.millisecondsSinceEpoch;
      final candidates = (await _readEvents()).where((event) {
        final payload = event['payload_json'];
        final time = event['created_at'] as int;
        return event['group_id'] == groupId &&
            completed.contains(event['turn_id']) &&
            event['event_type'] == ChatEventType.toolResult.name &&
            time >= fromMs &&
            time <= throughMs &&
            payload is String &&
            payload.length <= LocalChatHistory.webFetchPayloadLimit &&
            payload.contains(LocalChatHistory.webFetchNameToken) &&
            payload.contains(LocalChatHistory.webFetchSuccessToken);
      }).toList()
        ..sort((a, b) {
          final recent =
              (b['created_at'] as int).compareTo(a['created_at'] as int);
          return recent != 0
              ? recent
              : (b['id'] as int).compareTo(a['id'] as int);
        });
      return candidates
          .take(limit)
          .map(ChatEvent.fromMap)
          .toList(growable: false);
    });
  }

  @override
  Future<List<ChatEvent>> recentCrossGroupWebFetchEvents({
    required int excludeGroupId,
    required DateTime from,
    required DateTime through,
    required int limit,
  }) async {
    if (limit <= 0) return const [];
    return _writes.run(() async {
      final localGroups = {
        for (final row in await _readGroups())
          if (ChatGroup.fromMap(row).isLocal &&
              row['id'] is int &&
              row['id'] != excludeGroupId)
            row['id'] as int,
      };
      if (localGroups.isEmpty) return const <ChatEvent>[];
      final completedTurns = <int, int>{};
      for (final turn in await _readTurns()) {
        final gid = turn['group_id'] as int?;
        final tid = turn['id'] as int?;
        if (gid != null &&
            tid != null &&
            localGroups.contains(gid) &&
            turn['status'] == ChatTurnStatus.completed.name) {
          completedTurns[tid] = gid;
        }
      }
      if (completedTurns.isEmpty) return const <ChatEvent>[];
      final fromMs = from.millisecondsSinceEpoch;
      final throughMs = through.millisecondsSinceEpoch;
      final candidates = (await _readEvents()).where((event) {
        final payload = event['payload_json'];
        final time = event['created_at'] as int;
        final tid = event['turn_id'] as int?;
        return tid != null &&
            completedTurns[tid] == event['group_id'] &&
            event['event_type'] == ChatEventType.toolResult.name &&
            time >= fromMs &&
            time <= throughMs &&
            payload is String &&
            payload.length <= LocalChatHistory.webFetchPayloadLimit &&
            payload.contains(LocalChatHistory.webFetchNameToken) &&
            payload.contains(LocalChatHistory.webFetchSuccessToken);
      }).toList()
        ..sort((a, b) {
          final recent =
              (b['created_at'] as int).compareTo(a['created_at'] as int);
          return recent != 0
              ? recent
              : (b['id'] as int).compareTo(a['id'] as int);
        });
      return candidates
          .take(limit)
          .map(ChatEvent.fromMap)
          .toList(growable: false);
    });
  }

  @override
  Stream<ChatMessage> messagesForSearch(int groupId,
      {int? beforeMessageId}) async* {
    // Preferences stores all message rows in one JSON array. Decode it once,
    // without expanding references or the separate attachment store.
    final rows = await _groupMessages(groupId);
    if (beforeMessageId != null) {
      rows.removeWhere((row) => (row['id'] as int) >= beforeMessageId);
    }
    rows.sort((a, b) {
      final time = (b['timestamp'] as int).compareTo(a['timestamp'] as int);
      return time != 0 ? time : (b['id'] as int).compareTo(a['id'] as int);
    });
    for (final row in rows) {
      final message = LocalChatHistory.searchBody(row);
      if (message != null) yield message;
    }
  }

  @override
  Future<List<ChatMessage>> getMessagesByGroup(int groupId) async {
    final rows = await _groupMessages(groupId);
    rows.sort(_compareTimelineRows);
    final page = rows.length <= 20 ? rows : rows.sublist(rows.length - 20);
    return _hydrateMessageRows(page);
  }

  Future<List<ChatMessage>> _hydrateMessageRows(
    List<Map<String, dynamic>> rows,
  ) async {
    if (rows.isEmpty) return const <ChatMessage>[];
    final baseMessages = rows.map(ChatMessage.fromMap).toList(growable: false);
    final ids = baseMessages.map((m) => m.id).whereType<int>().toSet();
    final attachmentsByMessageId = <int, List<ChatAttachment>>{};
    if (ids.isNotEmpty) {
      final stored = await _readMessageAttachments();
      final matching = stored
          .where((row) => ids.contains(row['message_id']))
          .toList()
        ..sort((a, b) {
          final created =
              ((a['created_at'] as int?) ?? 0).compareTo((b['created_at'] as int?) ?? 0);
          if (created != 0) return created;
          return ((a['id'] as int?) ?? 0).compareTo((b['id'] as int?) ?? 0);
        });
      for (final row in matching) {
        final messageId = row['message_id'] as int;
        (attachmentsByMessageId[messageId] ??= <ChatAttachment>[])
            .add(ChatAttachment.fromDatabaseMap(row));
      }
    }
    final decoded = <ChatMessage>[];
    for (final message in baseMessages) {
      final attachments =
          attachmentsByMessageId[message.id] ?? const <ChatAttachment>[];
      final nextReferenceJson = <String, dynamic>{
        ...?message.referenceJson,
        if (attachments.isNotEmpty)
          'attachments':
              attachments.map((attachment) => attachment.toJson()).toList(),
      };
      decoded.add(
        message.copyWith(
          attachments: attachments,
          referenceJson: nextReferenceJson.isEmpty ? null : nextReferenceJson,
        ),
      );
    }
    return decoded;
  }

  @override
  Future<List<ChatMessage>> getMessagesByGroupWithPagination({
    required int groupId,
    required int limit,
    required int offset,
  }) async {
    final rows = await _groupMessages(groupId);
    rows.sort(_compareTimelineRows);
    final end = rows.length - offset;
    if (end <= 0 || limit <= 0) {
      return [];
    }
    final start = (end - limit).clamp(0, rows.length);
    return _hydrateMessageRows(rows.sublist(start, end));
  }

  @override
  Future<int> getGroupMessageCount(int groupId) async {
    final messages = await _groupMessages(groupId);
    return messages.length;
  }

  @override
  Future<void> deleteGroupMessages(int groupId) => _writes.run(() async {
        final messages = await _readMessages();
        final ids = _ownedIds(messages, groupId);
        await _deleteMessageRows(messages, ids);
      });

  @override
  Future<void> updateMessage(int id, String newText) => _writes.run(() async {
        await _updateMessageRecord(id, {'text': newText});
      });

  @override
  Future<void> updateMessageReasoning(int id, String? reasoningContent) =>
      _writes.run(() async {
        await _updateMessageRecord(id, {'reasoning_content': reasoningContent});
      });

  @override
  Future<bool> testDatabaseConnection() async => true;

  @override
  Future<void> updateMessageStatus(int id, MessageStatus status) =>
      _writes.run(() async {
        await _updateMessageRecord(
            id, {'status': status.toString().split('.').last});
      });

  @override
  Future<void> updateStructuredMessage(
    int id, {
    required String text,
    required MessageStatus status,
    required MessageContentType contentType,
    String? payloadJson,
  }) =>
      _writes.run(() async {
        await _updateMessageRecord(id, {
          'text': text,
          'status': status.toString().split('.').last,
          'content_type': contentType.wireName,
          'payload_json': payloadJson,
        });
      });

  @override
  Future<void> deleteMessage(int id) => _writes.run(() async {
        final messages = await _readMessages();
        await _deleteMessageRows(messages, [id]);
      });

  Future<void> _deleteMessageRows(
          List<Map<String, dynamic>> messages, Iterable<int> ids) =>
      _commitDeletion({
        _messagesKey: _removal('id', ids),
        _messageAttachmentsKey: _removal('message_id', ids),
        _idHighWaterKey: _keepIdHistory({_messagesKey: messages}),
      });

  Future<void> _updateMessageRecord(int id, Map<String, dynamic> patch) async {
    final messages = await _readMessages();
    final updated = messages.map((message) {
      if (message['id'] != id) {
        return message;
      }
      return {
        ...message,
        ...patch,
      };
    }).toList();
    await _writeMessages(updated);
  }

  Future<List<Map<String, dynamic>>> _groupMessages(int groupId) async {
    return List<Map<String, dynamic>>.of(_groupMessagesView(groupId));
  }

  List<Map<String, dynamic>> _messagesSnapshot() {
    final raw = _readRawString(_messagesKey);
    final deletionRaw = _readRawString(_deletionKey);
    if (_cachedMessages != null &&
        raw == _cachedMessagesRaw &&
        deletionRaw == _cachedMessagesDeletion) {
      return _cachedMessages!;
    }
    final list = _decodeList(_readString(_messagesKey));
    _cachedMessagesRaw = raw;
    _cachedMessagesDeletion = deletionRaw;
    _cachedMessages = list;
    _cachedMessagesByGroup = null;
    return list;
  }

  List<Map<String, dynamic>> _groupMessagesView(int groupId) {
    final messages = _messagesSnapshot();
    var byGroup = _cachedMessagesByGroup;
    if (byGroup == null) {
      byGroup = <int, List<Map<String, dynamic>>>{};
      for (final row in messages) {
        final id = row['group_id'] as int?;
        if (id != null) {
          (byGroup[id] ??= <Map<String, dynamic>>[]).add(row);
        }
      }
      _cachedMessagesByGroup = byGroup;
    }
    return byGroup[groupId] ?? const [];
  }

  Future<List<Map<String, dynamic>>> _readGroups() async {
    return _readList(_groupsKey);
  }

  Future<void> _ensureGroupExists(int groupId) async {
    if (!(await _readGroups()).any((row) => row['id'] == groupId)) {
      throw StateError('Chat group no longer exists');
    }
  }

  Future<List<Map<String, dynamic>>> _readMessages() async {
    return List<Map<String, dynamic>>.of(_messagesSnapshot());
  }

  Future<List<Map<String, dynamic>>> _readTurns() async {
    return _readList(_turnsKey);
  }

  Future<List<Map<String, dynamic>>> _readTurnSteps() async {
    return _readList(_turnStepsKey);
  }

  Future<List<Map<String, dynamic>>> _readEvents() async {
    return _readList(_eventsKey);
  }

  Future<List<Map<String, dynamic>>> _readList(String key) async =>
      _decodeList(_readString(key));

  List<Map<String, dynamic>> _decodeList(String? raw) {
    if (raw == null || raw.isEmpty) {
      return [];
    }

    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        return [];
      }
      return decoded
          .whereType<Map>()
          .map((item) => item.cast<String, dynamic>())
          .toList();
    } catch (e, stackTrace) {
      Logger.e(_tag, '读取本地存储失败', e);
      Logger.e(_tag, '堆栈跟踪', stackTrace);
      return [];
    }
  }

  Future<void> _writeGroups(List<Map<String, dynamic>> groups) async {
    await _writeString(_groupsKey, jsonEncode(groups));
  }

  Future<void> _writeMessages(List<Map<String, dynamic>> messages) async {
    await _writeString(_messagesKey, jsonEncode(messages));
  }

  Future<List<Map<String, dynamic>>> _readMessageAttachments() async {
    return _readList(_messageAttachmentsKey);
  }

  Future<void> _writeMessageAttachments(
    List<Map<String, dynamic>> attachments,
  ) async {
    await _writeString(
      _messageAttachmentsKey,
      jsonEncode(attachments),
    );
  }

  Future<List<Map<String, dynamic>>> _readSessionContextSnapshots() async {
    final raw = _readString(_sessionContextSnapshotsKey);
    if (raw == null || raw.isEmpty) {
      return [];
    }
    final decoded = jsonDecode(raw);
    if (decoded is! List) {
      Logger.w(_tag, 'Invalid stored session context snapshots payload');
      return [];
    }
    return decoded
        .whereType<Map>()
        .map((item) => item.cast<String, dynamic>())
        .toList();
  }

  Future<List<Map<String, dynamic>>> _readSessionRuntimeConfigs() async {
    final raw = _readString(_sessionRuntimeConfigsKey);
    if (raw == null || raw.isEmpty) {
      return <Map<String, dynamic>>[];
    }
    final decoded = jsonDecode(raw);
    if (decoded is! List) {
      Logger.w(_tag, 'Invalid stored session runtime configs payload');
      return <Map<String, dynamic>>[];
    }
    return decoded.whereType<Map>().map((item) {
      return Map<String, dynamic>.from(item);
    }).toList(growable: false);
  }

  Future<List<Map<String, dynamic>>> _readSessionRuntimeMarkers() async {
    final raw = _readString(_sessionRuntimeMarkersKey);
    if (raw == null || raw.isEmpty) {
      return [];
    }
    final decoded = jsonDecode(raw);
    if (decoded is! List) {
      Logger.w(_tag, 'Invalid stored session runtime markers payload');
      return [];
    }
    return decoded
        .whereType<Map>()
        .map((item) => item.cast<String, dynamic>())
        .toList();
  }

  Future<List<Map<String, dynamic>>> _readArtifactRegistry() async {
    final raw = _readString(_artifactRegistryKey);
    if (raw == null || raw.isEmpty) {
      return [];
    }
    final decoded = jsonDecode(raw);
    if (decoded is! List) {
      Logger.w(_tag, 'Invalid stored artifact registry payload');
      return [];
    }
    return decoded
        .whereType<Map>()
        .map((item) => item.cast<String, dynamic>())
        .toList();
  }

  Future<void> _writeSessionContextSnapshots(
    List<Map<String, dynamic>> snapshots,
  ) async {
    await _writeString(
      _sessionContextSnapshotsKey,
      jsonEncode(snapshots),
    );
  }

  Future<void> _writeSessionRuntimeConfigs(
    List<Map<String, dynamic>> configs,
  ) async {
    await _writeString(
      _sessionRuntimeConfigsKey,
      jsonEncode(configs),
    );
  }

  Future<void> _writeSessionRuntimeMarkers(
    List<Map<String, dynamic>> markers,
  ) async {
    await _writeString(
      _sessionRuntimeMarkersKey,
      jsonEncode(markers),
    );
  }

  Future<void> _writeArtifactRegistry(
    List<Map<String, dynamic>> artifacts,
  ) async {
    await _writeString(
      _artifactRegistryKey,
      jsonEncode(artifacts),
    );
  }

  Future<void> _writeTurns(List<Map<String, dynamic>> turns) async {
    await _writeString(_turnsKey, jsonEncode(turns));
  }

  Future<void> _writeTurnSteps(List<Map<String, dynamic>> turnSteps) async {
    await _writeString(_turnStepsKey, jsonEncode(turnSteps));
  }

  Future<void> _writeEvents(List<Map<String, dynamic>> events) async {
    await _writeString(_eventsKey, jsonEncode(events));
  }

  Map<String, int> _idHistory() {
    final raw = _readString(_idHighWaterKey);
    return raw == null ? {} : (jsonDecode(raw) as Map).cast<String, int>();
  }

  Map<String, int> _keepIdHistory(
      Map<String, List<Map<String, dynamic>>> collections) {
    final history = _idHistory();
    for (final collection in collections.entries) {
      history[collection.key] = _nextId(
            collection.value.map((row) => row['id'] as int?),
            key: collection.key,
          ) -
          1;
    }
    return history;
  }

  int _nextId(Iterable<int?> ids, {String? key}) {
    var high = key == null ? 0 : _idHistory()[key] ?? 0;
    for (final id in ids.whereType<int>()) {
      if (id > high) high = id;
    }
    return high + 1;
  }
}

/// Consistent read snapshot used by Web assistant task persistence.
class WebAssistantStorageSnapshot {
  WebAssistantStorageSnapshot({
    required this.groups,
    required this.runtimeConfigs,
    required this.turns,
    required this.turnSteps,
    required this.assistantState,
    required this.nextGroupId,
    required this.nextRuntimeConfigId,
  });

  final List<Map<String, dynamic>> groups;
  final List<Map<String, dynamic>> runtimeConfigs;
  final List<Map<String, dynamic>> turns;
  final List<Map<String, dynamic>> turnSteps;
  final Map<String, dynamic> assistantState;
  final int Function(
    List<Map<String, dynamic>> groups,
    List<Map<String, dynamic>> configs,
  ) nextGroupId;
  final int Function(List<Map<String, dynamic>> configs) nextRuntimeConfigId;
}

/// Staged in-memory transaction committed atomically by [WebChatStorage].
class WebAssistantStorageTransaction {
  WebAssistantStorageTransaction._(this._snapshot)
      : groups = List<Map<String, dynamic>>.of(_snapshot.groups),
        runtimeConfigs =
            List<Map<String, dynamic>>.of(_snapshot.runtimeConfigs),
        turns = _snapshot.turns,
        turnSteps = _snapshot.turnSteps,
        assistantState = {
          'homeGroupId': _snapshot.assistantState['homeGroupId'],
          'nextTaskId': _snapshot.assistantState['nextTaskId'],
          'nextRequestId': _snapshot.assistantState['nextRequestId'],
          'tasks': [
            for (final task
                in (_snapshot.assistantState['tasks'] as List).cast<Map>())
              Map<String, dynamic>.from(task),
          ],
          'requests': [
            for (final req
                in (_snapshot.assistantState['requests'] as List).cast<Map>())
              Map<String, dynamic>.from(req),
          ],
        };

  final WebAssistantStorageSnapshot _snapshot;
  final List<Map<String, dynamic>> groups;
  final List<Map<String, dynamic>> runtimeConfigs;
  final List<Map<String, dynamic>> turns;
  final List<Map<String, dynamic>> turnSteps;
  final Map<String, dynamic> assistantState;

  bool _dirtyGroups = false;
  bool _dirtyConfigs = false;
  bool _dirtyAssistant = false;

  int allocateGroupId() => _snapshot.nextGroupId(groups, runtimeConfigs);

  int allocateRuntimeConfigId() =>
      _snapshot.nextRuntimeConfigId(runtimeConfigs);

  void markGroupsDirty() => _dirtyGroups = true;
  void markConfigsDirty() => _dirtyConfigs = true;
  void markAssistantDirty() => _dirtyAssistant = true;
}
