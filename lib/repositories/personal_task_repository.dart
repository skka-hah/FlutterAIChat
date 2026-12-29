import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../database/database_helper.dart';
import '../models/chat_event.dart';
import '../models/chat_group.dart';
import '../models/chat_message.dart';
import '../models/chat_turn.dart';
import '../models/llm/api_protocol_resolver.dart';
import '../models/personal_task.dart';
import '../models/session/turn_model_binding.dart';
import '../services/session_runtime_marker_service.dart';

/// Persists approved task plans and their one-time execution outcomes.
class PersonalTaskRepository {
  PersonalTaskRepository(this._database);

  static const _table = 'personal_tasks';
  static const _matchingState = 'id = ? AND revision = ? AND status = ?';
  static const _failureCodes = {
    'work_interrupted',
    'model_unavailable',
    'execution_failed',
    'execution_timeout',
  };

  final DatabaseHelper _database;

  /// Saves the confirmed plan before it is passed to the platform scheduler.
  Future<PersonalTask> plan({
    required String title,
    required String prompt,
    required TurnModelBinding model,
    required DateTime runAt,
    required DateTime expiresAt,
    String? requestId,
    bool Function()? canCreate,
  }) async {
    if (title.trim().isEmpty || prompt.trim().isEmpty) {
      throw ArgumentError('A task requires a title and prompt');
    }
    if (expiresAt.millisecondsSinceEpoch <= runAt.millisecondsSinceEpoch) {
      throw ArgumentError('A task must expire after its scheduled start');
    }
    final db = await _database.database;
    final row = {
      'revision': 1,
      'title': title,
      'prompt': prompt,
      'model_json': jsonEncode(model.toJson()),
      'run_at': runAt.millisecondsSinceEpoch,
      'expires_at': expiresAt.millisecondsSinceEpoch,
      'status': PersonalTaskStatus.planned.name,
    };
    if (requestId == null) {
      final id = await db.insert(_table, row);
      return _readTask({...row, 'id': id});
    }
    return db.transaction((tx) async {
      final existing = await tx.query(_table,
          where: 'request_key = ?', whereArgs: [requestId], limit: 1);
      if (existing.isNotEmpty) {
        final saved = existing.single;
        if (['title', 'prompt', 'model_json', 'run_at', 'expires_at']
            .any((key) => saved[key] != row[key])) {
          throw StateError('The approved task has already been saved');
        }
        return _readTask(saved);
      }
      if (canCreate?.call() == false) {
        throw StateError('The approving execution is no longer active');
      }
      final id = await tx.insert(_table, {...row, 'request_key': requestId});
      return _readTask({...row, 'id': id});
    });
  }

  /// Returns the saved tasks after expiring any elapsed unclaimed plans.
  Future<List<PersonalTask>> list({DateTime? now}) async {
    final timestamp = (now ?? DateTime.now()).millisecondsSinceEpoch;
    final db = await _database.database;
    return db.transaction((tx) async {
      await tx.update(
        _table,
        {'status': PersonalTaskStatus.expired.name},
        where: 'status = ? AND expires_at <= ?',
        whereArgs: [PersonalTaskStatus.planned.name, timestamp],
      );
      return _readStatuses(tx, timestamp);
    });
  }

  /// Read current states without writing to the scheduler register.
  Future<List<PersonalTask>> readStatuses({DateTime? now}) async =>
      _readStatuses(await _database.database,
          (now ?? DateTime.now()).millisecondsSinceEpoch);

  Future<List<PersonalTask>> _readStatuses(
      DatabaseExecutor database, int now) async {
    final rows = await database.query(_table, orderBy: 'run_at ASC, id ASC');
    return rows
        .map((row) => _readTask(
              row['status'] == PersonalTaskStatus.planned.name &&
                      (row['expires_at'] as int) <= now
                  ? {...row, 'status': PersonalTaskStatus.expired.name}
                  : row,
            ))
        .toList(growable: false);
  }

  /// Reads one task without advancing its state.
  Future<PersonalTask?> get(int id) async =>
      _find(await _database.database, id);

  /// Returns only the identities of unacknowledged, unexpired plans.
  /// The caller must recheck each revision before handing it to the host.
  Future<List<(int, int)>> pendingSchedules() async {
    final db = await _database.database;
    final rows = await db.query(
      _table,
      columns: ['id', 'revision'],
      where: 'status = ? AND enqueued_at IS NULL AND expires_at > ?',
      whereArgs: [
        PersonalTaskStatus.planned.name,
        DateTime.now().millisecondsSinceEpoch,
      ],
      orderBy: 'run_at ASC, id ASC',
    );
    return [
      for (final row in rows)
        if (row case {'id': final int id, 'revision': final int revision})
          (id, revision),
    ];
  }

  /// Records acceptance of the matching plan idempotently.
  Future<void> markEnqueued(int id, int revision, DateTime now) async {
    final db = await _database.database;
    await db.update(
      _table,
      {'enqueued_at': now.millisecondsSinceEpoch},
      where: 'id = ? AND revision = ? AND enqueued_at IS NULL '
          'AND status NOT IN (?, ?) AND expires_at > ?',
      whereArgs: [
        id,
        revision,
        PersonalTaskStatus.cancelled.name,
        PersonalTaskStatus.expired.name,
        now.millisecondsSinceEpoch,
      ],
    );
  }

  /// Claims an eligible revision once, expiring a late unclaimed wakeup.
  Future<PersonalTask?> claim(int id, int revision, DateTime now) async {
    final db = await _database.database;
    final timestamp = now.millisecondsSinceEpoch;
    final matchingPlan = [id, revision, PersonalTaskStatus.planned.name];
    return db.transaction((tx) async {
      final count = await tx.update(
        _table,
        {'status': PersonalTaskStatus.running.name},
        where: '$_matchingState AND run_at <= ? AND expires_at > ?',
        whereArgs: [...matchingPlan, timestamp, timestamp],
      );
      if (count == 1) return _find(tx, id);
      await tx.update(
        _table,
        {'status': PersonalTaskStatus.expired.name},
        where: '$_matchingState AND expires_at <= ?',
        whereArgs: [...matchingPlan, timestamp],
      );
      return null;
    });
  }

  /// Cancels an unclaimed plan without affecting a running attempt.
  Future<bool> cancel(int id, int revision) => _transition(
        id,
        revision,
        from: PersonalTaskStatus.planned,
        to: PersonalTaskStatus.cancelled,
      );

  /// Settles a running attempt with an application-defined failure code.
  Future<bool> fail(int id, int revision, String code) => _transition(
        id,
        revision,
        from: PersonalTaskStatus.running,
        to: PersonalTaskStatus.failed,
        failureCode: _failureCodes.contains(code) ? code : 'execution_failed',
      );

  /// Publishes a completed attempt as a regular local conversation atomically.
  Future<bool> complete(
    int id,
    int revision, {
    required ChatTurn turn,
    required List<ChatEvent> events,
  }) async {
    final db = await _database.database;
    return db.transaction((tx) async {
      final task = await _find(tx, id);
      if (task == null ||
          task.revision != revision ||
          task.status != PersonalTaskStatus.running) {
        return false;
      }

      final input = events
          .where(
            (event) =>
                event.userMessageKind == ChatEventUserMessageKind.start &&
                event.eventType == ChatEventType.userMessage,
          )
          .singleOrNull;
      final answer = events
          .where(
            (event) => event.eventType == ChatEventType.finalAnswer,
          )
          .singleOrNull;
      final text = turn.finalResponseText;
      if (turn.status != ChatTurnStatus.completed ||
          turn.userInput != task.prompt ||
          input == null ||
          input.content != task.prompt ||
          answer == null ||
          answer.isFailedAnswer ||
          answer.sequence <= input.sequence ||
          text == null ||
          text.trim().isEmpty ||
          answer.content != text ||
          events.any((event) =>
              event.groupId != turn.groupId || event.turnId != turn.id)) {
        return false;
      }

      final groupId = await tx.insert(
        'chat_groups',
        ChatGroup(
          title: task.title,
          createdAt: turn.createdAt,
          lastMessageAt: answer.createdAt,
        ).toMap(),
      );
      final turnId = await _database.insertTurn(
        ChatTurn(
          groupId: groupId,
          status: turn.status,
          userInput: task.prompt,
          goalSummary: turn.goalSummary,
          iterationCount: turn.iterationCount,
          toolCallCount: turn.toolCallCount,
          providerStyle: task.model.style.toChatTurnProviderStyle(),
          modelName: task.model.modelId,
          providerStateJson: {
            ...?turn.providerStateJson,
            SessionRuntimeMarkerService.runtimeContextKey: {
              TurnModelBinding.key: {'primary': task.model.toJson()},
            },
          },
          finalResponseText: text,
          stopReason: turn.stopReason,
          createdAt: turn.createdAt,
          updatedAt: turn.updatedAt,
          completedAt: turn.completedAt,
        ),
        transaction: tx,
      );
      final messageId = await tx.insert('messages', {
        ...ChatMessage(
          text: task.prompt,
          role: MessageRole.user,
          timestamp: input.createdAt,
          status: MessageStatus.completed,
        ).toMap(),
        'group_id': groupId,
      });
      await tx.insert('messages', {
        ...ChatMessage(
          text: text,
          role: MessageRole.assistant,
          timestamp: answer.createdAt,
          status: MessageStatus.completed,
          payloadJson: {
            'agentTurnId': turnId,
            'isFinalAnswer': true,
            'logicalId': 'final:$turnId',
          },
        ).toMap(),
        'group_id': groupId,
      });
      final batch = tx.batch();
      for (final event in events) {
        final payload = {...?event.payloadJson};
        if (event == input) payload['messageId'] = messageId;
        if (event == answer) payload['logicalId'] = 'final:$turnId';
        if (payload['logicalId'] == 'finalReasoning:${event.turnId}') {
          payload['logicalId'] = 'finalReasoning:$turnId';
        }
        batch.insert(
          'chat_events',
          ChatEvent(
            turnId: turnId,
            groupId: groupId,
            sequence: event.sequence,
            eventType: event.eventType,
            role: event.role,
            status: event.status,
            content: event.content,
            payloadJson: payload.isEmpty ? null : payload,
            createdAt: event.createdAt,
          ).toMap(),
        );
      }
      await batch.commit(noResult: true);

      await tx.update(
        _table,
        {
          'status': PersonalTaskStatus.completed.name,
          'result_group_id': groupId,
        },
        where: 'id = ?',
        whereArgs: [id],
      );
      return true;
    });
  }

  Future<bool> _transition(
    int id,
    int revision, {
    required PersonalTaskStatus from,
    required PersonalTaskStatus to,
    String? failureCode,
  }) async {
    final db = await _database.database;
    final count = await db.update(
      _table,
      {'status': to.name, 'failure_code': failureCode},
      where: _matchingState,
      whereArgs: [id, revision, from.name],
    );
    return count == 1;
  }

  Future<PersonalTask?> _find(DatabaseExecutor db, int id) async {
    final rows = await db.query(_table, where: 'id = ?', whereArgs: [id]);
    return rows.isEmpty ? null : _readTask(rows.single);
  }

  PersonalTask _readTask(Map<String, Object?> row) {
    final model =
        TurnModelBinding.fromJson(jsonDecode(row['model_json'] as String));
    if (model == null) {
      throw const FormatException('Invalid personal task model');
    }
    final enqueuedAt = row['enqueued_at'] as int?;
    return PersonalTask(
      id: row['id'] as int,
      revision: row['revision'] as int,
      title: row['title'] as String,
      prompt: row['prompt'] as String,
      model: model,
      runAt: DateTime.fromMillisecondsSinceEpoch(row['run_at'] as int),
      expiresAt: DateTime.fromMillisecondsSinceEpoch(row['expires_at'] as int),
      status: PersonalTaskStatus.values.byName(row['status'] as String),
      enqueuedAt: enqueuedAt == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(enqueuedAt),
      resultGroupId: row['result_group_id'] as int?,
      failureCode: row['failure_code'] as String?,
    );
  }
}
