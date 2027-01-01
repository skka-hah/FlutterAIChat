import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../database/database_helper.dart';
import '../models/chat_event.dart';
import '../models/chat_group.dart';
import '../models/chat_message.dart';
import '../models/chat_turn.dart';
import '../models/llm/api_protocol_resolver.dart';
import '../models/personal_task.dart';
import '../models/session/session_runtime_config.dart';
import '../models/session/turn_model_binding.dart';
import '../services/session_runtime_marker_service.dart';

/// Latest durable task results and the last turn examined by the query.
typedef PersonalTaskResultBatch = ({
  List<({int groupId, int turnId})> results,
  int throughTurnId,
});

/// Persists task plans and their one-time execution outcomes.
class PersonalTaskRepository {
  PersonalTaskRepository(this._database);

  static const _table = 'personal_tasks';
  static const _defaultExecutionWindow = Duration(minutes: 30);
  static const _matchingState = 'id = ? AND revision = ? AND status = ?';
  static const _joinChatOrigin = '''
    LEFT JOIN chat_turns origin ON origin.id = CAST(task.request_key AS INTEGER)
    LEFT JOIN chat_turn_steps source ON source.id = CAST(
      substr(task.request_key, instr(task.request_key, ':') + 1) AS INTEGER)
      AND source.turn_id = origin.id AND source.tool_name = 'create_personal_task'
      AND (task.request_key = origin.id || ':' || source.id
        OR task.request_key LIKE origin.id || ':' || source.id || ':catchup:%')
    LEFT JOIN chat_groups owner ON owner.id = origin.group_id
      AND source.id IS NOT NULL AND owner.backend_id = '$localAgentBackendId'
      AND owner.backend_session_id IS NULL
  ''';
  static const _selectTask = '''
    SELECT task.*, owner.id AS origin_group_id FROM personal_tasks task
    $_joinChatOrigin
  ''';
  static const _failureCodes = {
    'work_interrupted',
    'model_unavailable',
    'session_unavailable',
    'execution_failed',
    'execution_timeout',
    'window_missed',
  };

  final DatabaseHelper _database;

  /// Saves the plan before it is passed to the platform scheduler.
  Future<PersonalTask> plan({
    required String title,
    required String prompt,
    TurnModelBinding? model,
    required DateTime runAt,
    required DateTime expiresAt,
    PersonalTaskRecurrence recurrence = PersonalTaskRecurrence.once,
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
      'model_json': jsonEncode(model?.toJson()),
      'run_at': runAt.millisecondsSinceEpoch,
      'expires_at': expiresAt.millisecondsSinceEpoch,
      'status': PersonalTaskStatus.planned.name,
      'recurrence': recurrence.wireValue,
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
        if ([
          'title',
          'prompt',
          'model_json',
          'run_at',
          'expires_at',
          'recurrence',
        ].any((key) => saved[key] != row[key])) {
          throw StateError('A plan for this tool step has already been saved');
        }
        return (await _find(tx, saved['id'] as int)) ?? _readTask(saved);
      }
      if (canCreate?.call() == false) {
        throw StateError('The scheduling execution is no longer active');
      }
      final id = await tx.insert(_table, {...row, 'request_key': requestId});
      return (await _find(tx, id)) ??
          _readTask({...row, 'id': id, 'request_key': requestId});
    });
  }

  /// Returns the `<turnId>:<stepId>` chat-origin prefix for [taskId], or null
  /// when the task was not created from a live local conversation step.
  Future<String?> chatOriginPrefixForTask(int taskId) async {
    final db = await _database.database;
    final rows = await db.rawQuery('''
      SELECT origin.id AS turn_id, source.id AS step_id
      FROM personal_tasks task
      $_joinChatOrigin
      WHERE task.id = ? AND owner.id IS NOT NULL
      LIMIT 1
    ''', [taskId]);
    if (rows.isEmpty) return null;
    return '${rows.single['turn_id']}:${rows.single['step_id']}';
  }

  /// Advances any elapsed unclaimed recurring tasks to their next future
  /// occurrence without firing missed catch-up runs.
  Future<void> advanceExpiredRecurring({DateTime? now}) async {
    final cutoff = now ?? DateTime.now();
    final db = await _database.database;
    await db.transaction((tx) async {
      await _advanceExpiredRecurringInTx(tx, cutoff);
    });
  }

  /// Returns the saved tasks after expiring elapsed one-shot plans and
  /// advancing elapsed recurring plans to their next future occurrence.
  Future<List<PersonalTask>> list({DateTime? now}) async {
    final cutoff = now ?? DateTime.now();
    final timestamp = cutoff.millisecondsSinceEpoch;
    final db = await _database.database;
    return db.transaction((tx) async {
      await _advanceExpiredRecurringInTx(tx, cutoff);
      await tx.update(
        _table,
        {'status': PersonalTaskStatus.expired.name},
        where: 'status = ? AND recurrence = ? AND expires_at <= ?',
        whereArgs: [
          PersonalTaskStatus.planned.name,
          PersonalTaskRecurrence.once.wireValue,
          timestamp,
        ],
      );
      return _readStatuses(tx, timestamp);
    });
  }

  Future<void> _advanceExpiredRecurringInTx(
    Transaction tx,
    DateTime cutoff,
  ) async {
    final rows = await tx.rawQuery(
      '$_selectTask WHERE task.status = ? AND task.recurrence != ? '
      'AND task.expires_at <= ?',
      [
        PersonalTaskStatus.planned.name,
        PersonalTaskRecurrence.once.wireValue,
        cutoff.millisecondsSinceEpoch,
      ],
    );
    for (final row in rows) {
      final task = _readTask(row);
      if (task.fromChat && task.originGroupId == null) {
        await tx.update(
          _table,
          {
            'status': PersonalTaskStatus.failed.name,
            'failure_code': 'session_unavailable',
          },
          where: _matchingState,
          whereArgs: [task.id, task.revision, PersonalTaskStatus.planned.name],
        );
        continue;
      }
      await _advanceRecurringRow(
        tx,
        task,
        now: cutoff,
        expectedStatus: PersonalTaskStatus.planned,
        failureCode: 'window_missed',
      );
    }
  }

  /// Read current states without writing to the scheduler register.
  Future<List<PersonalTask>> readStatuses({DateTime? now}) async =>
      _readStatuses(await _database.database,
          (now ?? DateTime.now()).millisecondsSinceEpoch);

  Future<List<PersonalTask>> _readStatuses(
      DatabaseExecutor database, int now) async {
    final rows = await database.rawQuery(
      '$_selectTask ORDER BY task.run_at ASC, task.id ASC',
    );
    return rows.map((row) => _readTask(row, now: now)).toList(growable: false);
  }

  /// Reads up to 50 completed chat tasks missed by the running app.
  Future<PersonalTaskResultBatch> recentChatResults({
    required int? afterTurnId,
    required DateTime initialCutoff,
  }) async {
    final database = await _database.database;
    return database.transaction((tx) async {
      final throughTurnId = Sqflite.firstIntValue(
              await tx.rawQuery('SELECT MAX(id) FROM chat_turns')) ??
          0;
      final rows = await tx.rawQuery('''
        SELECT result.id AS turn_id, owner.id AS group_id
        FROM personal_tasks task
        $_joinChatOrigin
        JOIN chat_turns result ON result.id = task.result_turn_id
          AND result.group_id = owner.id
        WHERE (task.status = ? OR task.recurrence != ?)
          AND result.status = ? AND result.id > ?
          ${afterTurnId == null ? 'AND result.completed_at >= ?' : ''}
        ORDER BY result.id DESC
        LIMIT 50
      ''', [
        PersonalTaskStatus.completed.name,
        PersonalTaskRecurrence.once.wireValue,
        ChatTurnStatus.completed.name,
        afterTurnId ?? 0,
        if (afterTurnId == null) initialCutoff.millisecondsSinceEpoch,
      ]);
      return (
        results: [
          for (final row in rows)
            (groupId: row['group_id'] as int, turnId: row['turn_id'] as int),
        ],
        throughTurnId: throughTurnId,
      );
    });
  }

  /// Reads one task without advancing its state.
  Future<PersonalTask?> get(int id) async =>
      _find(await _database.database, id);

  /// Reads a task only through the local conversation step that created it.
  Future<PersonalTask?> getForChat({
    required int groupId,
    required int taskId,
    required int turnId,
    required int stepId,
  }) async {
    final row = await _findChatRow(
        await _database.database, groupId, taskId, turnId, stepId);
    if (row == null) return null;
    return _readTask(row, now: DateTime.now().millisecondsSinceEpoch);
  }

  /// Replaces the plan only if its current revision is still unclaimed.
  Future<PersonalTask> reviseForChat({
    required int groupId,
    required int taskId,
    required int turnId,
    required int stepId,
    required int revision,
    required String title,
    required String prompt,
    required DateTime runAt,
    required DateTime expiresAt,
    PersonalTaskRecurrence? recurrence,
    required bool Function() canEdit,
  }) async {
    final db = await _database.database;
    return db.transaction((tx) async {
      final row = await _findChatRow(tx, groupId, taskId, turnId, stepId);
      if (row == null || row['revision'] != revision) {
        throw PersonalTaskEditFailure.stale;
      }
      final now = DateTime.now().millisecondsSinceEpoch;
      final current = _readTask(row, now: now);
      if (!current.canEdit || !canEdit()) throw PersonalTaskEditFailure.stale;

      final start = runAt.millisecondsSinceEpoch;
      final sameStart = row['run_at'] == start;
      if (sameStart && current.status == PersonalTaskStatus.expired) {
        throw PersonalTaskEditFailure.expired;
      }
      if (!sameStart && start <= now) throw PersonalTaskEditFailure.invalidTime;

      final nextRecurrence = recurrence ?? current.recurrence;
      final values = {
        'title': title,
        'prompt': prompt,
        'run_at': start,
        'expires_at':
            sameStart ? row['expires_at'] : expiresAt.millisecondsSinceEpoch,
        'recurrence': nextRecurrence.wireValue,
      };
      if (values.entries.every((entry) => row[entry.key] == entry.value)) {
        return current;
      }
      final replacement = {
        ...values,
        'revision': revision + 1,
        'status': PersonalTaskStatus.planned.name,
        'enqueued_at': null,
        'failure_code': null,
      };
      await tx.update(
        _table,
        replacement,
        where: _matchingState,
        whereArgs: [taskId, revision, row['status']],
      );
      return _readTask({...row, ...replacement});
    });
  }

  /// Loads the source conversation's selected model at execution time.
  Future<SessionRuntimeConfig?> loadOriginRuntime(int groupId) =>
      _database.getSessionRuntimeConfigByGroup(groupId);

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

  /// Returns already-enqueued plans whose execution window is currently open.
  /// Re-asserting them with `ExistingWorkPolicy.KEEP` recovers jobs silently
  /// dropped by OEM battery managers without duplicating active runs.
  Future<List<(int, int)>> dueEnqueuedSchedules({DateTime? now}) async {
    final timestamp = (now ?? DateTime.now()).millisecondsSinceEpoch;
    final db = await _database.database;
    final rows = await db.query(
      _table,
      columns: ['id', 'revision'],
      where: 'status = ? AND enqueued_at IS NOT NULL '
          'AND run_at <= ? AND expires_at > ?',
      whereArgs: [PersonalTaskStatus.planned.name, timestamp, timestamp],
      orderBy: 'run_at ASC, id ASC',
    );
    return [
      for (final row in rows)
        if (row case {'id': final int id, 'revision': final int revision})
          (id, revision),
    ];
  }

  /// Whether any planned recurring or unexpired one-shot schedule needs
  /// periodic watchdog monitoring.
  Future<bool> hasActiveSchedules({DateTime? now}) async {
    final timestamp = (now ?? DateTime.now()).millisecondsSinceEpoch;
    final db = await _database.database;
    final rows = await db.query(
      _table,
      columns: ['id'],
      where: 'status = ? AND (recurrence != ? OR expires_at > ?)',
      whereArgs: [
        PersonalTaskStatus.planned.name,
        PersonalTaskRecurrence.once.wireValue,
        timestamp,
      ],
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  /// Clears a prior missed/failed notice on an active planned revision once the
  /// user triggers an explicit catch-up run.
  Future<void> clearFailureNotice(int id, int revision) async {
    final db = await _database.database;
    await db.update(
      _table,
      {'failure_code': null},
      where: '$_matchingState AND failure_code IS NOT NULL',
      whereArgs: [id, revision, PersonalTaskStatus.planned.name],
    );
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

  /// Claims an eligible revision once, expiring a late unclaimed one-shot
  /// wakeup or advancing a missed recurring plan to its next future occurrence.
  Future<PersonalTask?> claim(int id, int revision, DateTime now) async {
    final db = await _database.database;
    final timestamp = now.millisecondsSinceEpoch;
    final matchingPlan = [id, revision, PersonalTaskStatus.planned.name];
    return db.transaction((tx) async {
      final existing = await _find(tx, id);
      if (existing == null ||
          existing.revision != revision ||
          existing.status != PersonalTaskStatus.planned) {
        return null;
      }
      if (existing.expiresAt.millisecondsSinceEpoch <= timestamp) {
        if (existing.recurrence.isRecurring) {
          if (existing.fromChat && existing.originGroupId == null) {
            await tx.update(
              _table,
              {
                'status': PersonalTaskStatus.failed.name,
                'failure_code': 'session_unavailable',
              },
              where: _matchingState,
              whereArgs: matchingPlan,
            );
          } else {
            await _advanceRecurringRow(
              tx,
              existing,
              now: now,
              expectedStatus: PersonalTaskStatus.planned,
              failureCode: 'window_missed',
            );
          }
        } else {
          await tx.update(
            _table,
            {'status': PersonalTaskStatus.expired.name},
            where: '$_matchingState AND expires_at <= ?',
            whereArgs: [...matchingPlan, timestamp],
          );
        }
        return null;
      }
      if (existing.runAt.isAfter(now)) {
        return null;
      }
      final groupId = existing.originGroupId;
      if (existing.fromChat && groupId == null) {
        await tx.update(
          _table,
          {
            'status': PersonalTaskStatus.failed.name,
            'failure_code': 'session_unavailable'
          },
          where: _matchingState,
          whereArgs: matchingPlan,
        );
        return null;
      }
      if (groupId != null && await _isOriginBusy(tx, groupId)) return null;
      await tx.update(
        _table,
        {'status': PersonalTaskStatus.running.name},
        where: _matchingState,
        whereArgs: matchingPlan,
      );
      return _find(tx, id);
    });
  }

  Future<bool> _isOriginBusy(DatabaseExecutor db, int groupId) async {
    final turns = await db.query('chat_turns',
        columns: ['id'],
        where: 'group_id = ? AND status IN (?, ?, ?)',
        whereArgs: [
          groupId,
          ChatTurnStatus.running.name,
          ChatTurnStatus.awaitingToolConfirmation.name,
          ChatTurnStatus.awaitingUserInteraction.name
        ],
        limit: 1);
    if (turns.isNotEmpty) return true;
    final tasks = await db.rawQuery('''
      SELECT id FROM ($_selectTask)
      WHERE origin_group_id = ? AND status = ? LIMIT 1
    ''', [groupId, PersonalTaskStatus.running.name]);
    return tasks.isNotEmpty;
  }

  /// Cancels an unclaimed plan without affecting a running attempt.
  Future<bool> cancel(int id, int revision) => _transition(
        id,
        revision,
        from: PersonalTaskStatus.planned,
        to: PersonalTaskStatus.cancelled,
      );

  /// Settles a running attempt with an application-defined failure code.
  ///
  /// For recurring tasks, transient failures advance to the next future
  /// occurrence atomically so future runs continue without re-running the
  /// failed revision. Permanent `session_unavailable` stops recurrence.
  Future<bool> fail(
    int id,
    int revision,
    String code, {
    DateTime? now,
  }) async {
    final normalizedCode =
        _failureCodes.contains(code) ? code : 'execution_failed';
    final db = await _database.database;
    return db.transaction((tx) async {
      final task = await _find(tx, id);
      if (task == null ||
          task.revision != revision ||
          task.status != PersonalTaskStatus.running) {
        return false;
      }
      if (task.recurrence.isRecurring &&
          normalizedCode != 'session_unavailable' &&
          !(task.fromChat && task.originGroupId == null)) {
        return _advanceRecurringRow(
          tx,
          task,
          now: now ?? DateTime.now(),
          expectedStatus: PersonalTaskStatus.running,
          failureCode: normalizedCode,
        );
      }
      final count = await tx.update(
        _table,
        {'status': PersonalTaskStatus.failed.name, 'failure_code': normalizedCode},
        where: _matchingState,
        whereArgs: [id, revision, PersonalTaskStatus.running.name],
      );
      return count == 1;
    });
  }

  /// Publishes the completed turn to its local conversation atomically.
  ///
  /// For recurring tasks, also advances the row to the next future planned
  /// revision inside the same transaction so the finished revision can never
  /// be replayed.
  Future<bool> complete(
    int id,
    int revision, {
    required ChatTurn turn,
    required List<ChatEvent> events,
    TurnModelBinding? model,
    bool Function()? canPublish,
    DateTime? now,
  }) async {
    final db = await _database.database;
    return db.transaction((tx) async {
      final task = await _find(tx, id);
      if (task == null ||
          task.revision != revision ||
          task.status != PersonalTaskStatus.running ||
          (task.fromChat && task.originGroupId == null)) {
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
      final modelBinding = model ?? task.model;
      if (turn.status != ChatTurnStatus.completed ||
          turn.userInput != task.prompt ||
          modelBinding == null ||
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

      final origin = task.originGroupId;
      var publishedAt = answer.createdAt;
      if (origin != null) {
        final latest = await tx.query('messages',
            columns: ['timestamp'],
            where: 'group_id = ?',
            whereArgs: [origin],
            orderBy: 'timestamp DESC, id DESC',
            limit: 1);
        final latestTimestamp = latest.firstOrNull?['timestamp'] as int?;
        publishedAt = DateTime.now();
        if (latestTimestamp != null &&
            latestTimestamp > publishedAt.millisecondsSinceEpoch) {
          publishedAt = DateTime.fromMillisecondsSinceEpoch(latestTimestamp);
        }
      }
      if (canPublish?.call() == false) return false;
      final groupId = origin ??
          await tx.insert(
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
          providerStyle: modelBinding.style.toChatTurnProviderStyle(),
          modelName: modelBinding.modelId,
          providerStateJson: {
            ...?turn.providerStateJson,
            SessionRuntimeMarkerService.runtimeContextKey: {
              TurnModelBinding.key: {'primary': modelBinding.toJson()},
            },
          },
          finalResponseText: text,
          stopReason: turn.stopReason,
          createdAt: origin == null ? turn.createdAt : publishedAt,
          updatedAt: origin == null ? turn.updatedAt : publishedAt,
          completedAt: origin == null ? turn.completedAt : publishedAt,
        ),
        transaction: tx,
      );
      final messageId = await _database.insertMessage(
        ChatMessage(
          text: task.prompt,
          role: MessageRole.user,
          timestamp: origin == null ? input.createdAt : publishedAt,
          status: MessageStatus.completed,
          payloadJson: origin == null
              ? null
              : {
                  'agentTurnId': turnId,
                  'personalTaskId': task.id,
                  'personalTaskTitle': task.title,
                },
        ),
        groupId,
        transaction: tx,
        updateGroupTimestamp: false,
      );
      await _database.insertMessage(
        ChatMessage(
          text: text,
          role: MessageRole.assistant,
          timestamp: publishedAt,
          status: MessageStatus.completed,
          payloadJson: {
            'agentTurnId': turnId,
            'isFinalAnswer': true,
            'logicalId': 'final:$turnId',
          },
        ),
        groupId,
        transaction: tx,
        updateGroupTimestamp: false,
      );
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
            createdAt: origin == null ? event.createdAt : publishedAt,
          ).toMap(),
        );
      }
      await batch.commit(noResult: true);

      if (origin != null) {
        await tx.update(
            'chat_groups',
            {
              'last_message_at': publishedAt.millisecondsSinceEpoch,
            },
            where: 'id = ?',
            whereArgs: [groupId]);
      }

      if (task.recurrence.isRecurring) {
        final nextRunAt =
            task.recurrence.nextRunAt(task.runAt, now ?? DateTime.now());
        if (nextRunAt != null) {
          final window = _executionWindowFor(task);
          await tx.update(
            _table,
            {
              'revision': task.revision + 1,
              'run_at': nextRunAt.millisecondsSinceEpoch,
              'expires_at': nextRunAt.add(window).millisecondsSinceEpoch,
              'status': PersonalTaskStatus.planned.name,
              'enqueued_at': null,
              'failure_code': null,
              'result_group_id': origin == null ? groupId : null,
              'result_turn_id': turnId,
            },
            where: _matchingState,
            whereArgs: [id, revision, PersonalTaskStatus.running.name],
          );
          return true;
        }
      }

      await tx.update(
        _table,
        {
          'status': PersonalTaskStatus.completed.name,
          'failure_code': null,
          'result_group_id': origin == null ? groupId : null,
          'result_turn_id': turnId,
        },
        where: _matchingState,
        whereArgs: [id, revision, PersonalTaskStatus.running.name],
      );
      return true;
    });
  }

  Future<bool> _advanceRecurringRow(
    Transaction tx,
    PersonalTask task, {
    required DateTime now,
    required PersonalTaskStatus expectedStatus,
    String? failureCode,
  }) async {
    final nextRunAt = task.recurrence.nextRunAt(task.runAt, now);
    if (nextRunAt == null) return false;
    final window = _executionWindowFor(task);
    final count = await tx.update(
      _table,
      {
        'revision': task.revision + 1,
        'run_at': nextRunAt.millisecondsSinceEpoch,
        'expires_at': nextRunAt.add(window).millisecondsSinceEpoch,
        'status': PersonalTaskStatus.planned.name,
        'enqueued_at': null,
        'failure_code': failureCode,
      },
      where: _matchingState,
      whereArgs: [task.id, task.revision, expectedStatus.name],
    );
    return count == 1;
  }

  Duration _executionWindowFor(PersonalTask task) {
    final duration = task.expiresAt.difference(task.runAt);
    return duration > Duration.zero ? duration : _defaultExecutionWindow;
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
    final rows = await db.rawQuery('$_selectTask WHERE task.id = ?', [id]);
    return rows.isEmpty ? null : _readTask(rows.single);
  }

  Future<Map<String, Object?>?> _findChatRow(DatabaseExecutor db, int groupId,
      int taskId, int turnId, int stepId) async {
    final rows = await db.rawQuery('''
      SELECT task.*, chat.id AS origin_group_id FROM personal_tasks task
      JOIN chat_turn_steps step ON step.id = ? AND step.turn_id = ?
      JOIN chat_turns turn ON turn.id = step.turn_id
      JOIN chat_groups chat ON chat.id = turn.group_id
      WHERE task.id = ? AND task.request_key = ?
        AND step.tool_name = 'create_personal_task'
        AND chat.id = ? AND chat.backend_id = ? AND chat.backend_session_id IS NULL
    ''', [
      stepId,
      turnId,
      taskId,
      '$turnId:$stepId',
      groupId,
      localAgentBackendId
    ]);
    return rows.singleOrNull;
  }

  PersonalTask _readTask(Map<String, Object?> row, {int? now}) {
    final rawModel = jsonDecode(row['model_json'] as String);
    final model = TurnModelBinding.fromJson(rawModel);
    if (rawModel != null && model == null) {
      throw const FormatException('Invalid personal task model');
    }
    final enqueuedAt = row['enqueued_at'] as int?;
    final recurrence = PersonalTaskRecurrence.fromStorage(row['recurrence']);
    var status = PersonalTaskStatus.values.byName(row['status'] as String);
    if (now != null &&
        status == PersonalTaskStatus.planned &&
        (row['expires_at'] as int) <= now) {
      status = PersonalTaskStatus.expired;
    }
    return PersonalTask(
      id: row['id'] as int,
      revision: row['revision'] as int,
      title: row['title'] as String,
      prompt: row['prompt'] as String,
      model: model,
      runAt: DateTime.fromMillisecondsSinceEpoch(row['run_at'] as int),
      expiresAt: DateTime.fromMillisecondsSinceEpoch(row['expires_at'] as int),
      status: status,
      recurrence: recurrence,
      enqueuedAt: enqueuedAt == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(enqueuedAt),
      resultGroupId: row['result_group_id'] as int?,
      resultTurnId: row['result_turn_id'] as int?,
      originGroupId: row['origin_group_id'] as int?,
      fromChat: row['request_key'] != null,
      failureCode: row['failure_code'] as String?,
    );
  }
}
