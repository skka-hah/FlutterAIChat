import 'package:sqflite/sqflite.dart';

import '../database/database_helper.dart';
import '../models/agent/chat_turn_step.dart';
import '../models/assistant_task.dart';
import '../models/chat_group.dart';
import '../models/chat_turn.dart';
import '../models/session/session_runtime_config.dart';

/// Stores the assistant home, its delegated tasks, and individual handoffs.
class AssistantTaskRepository {
  AssistantTaskRepository(this._database);

  static const _delegateToolName = 'delegate_assistant_task';
  static const _continueToolName = 'continue_assistant_task';
  static const _requests = 'assistant_task_requests';
  static const _selectTasks = '''
    SELECT task.id, task.assistant_group_id, task.group_id, task.title,
      request.id AS request_id, request.prompt, request.state, request.turn_id
    FROM assistant_tasks task
    JOIN assistant_home home ON home.group_id = task.assistant_group_id
    JOIN chat_groups owner ON owner.id = home.group_id
    JOIN chat_groups worker ON worker.id = task.group_id
    JOIN assistant_task_requests request ON request.id = (
      SELECT MAX(id) FROM assistant_task_requests WHERE task_id = task.id
    )
    WHERE owner.backend_id = '$localAgentBackendId'
      AND owner.backend_session_id IS NULL
      AND worker.backend_id = '$localAgentBackendId'
      AND worker.backend_session_id IS NULL
      AND task.assistant_group_id = ?
  ''';

  final DatabaseHelper _database;

  /// Finds the persisted home without opening or selecting a conversation.
  Future<ChatGroup?> findHome() async => _findHome(await _database.database);

  /// Opens or creates the current installation's single assistant conversation.
  Future<ChatGroup> openHome() async {
    final db = await _database.database;
    return db.transaction((tx) async {
      final existing = await _findHome(tx);
      if (existing != null) return existing;
      final group = ChatGroup(title: '个人助手');
      final groupId = await tx.insert('chat_groups', group.toMap());
      await tx.insert('assistant_home', {'id': 1, 'group_id': groupId});
      return group.copyWith(id: groupId);
    });
  }

  /// Lists available tasks by the recency of their latest accepted requests.
  Future<List<AssistantTask>> listTasks(int assistantGroupId,
      {int limit = 20}) async {
    if (limit <= 0) return const [];
    final db = await _database.database;
    final rows = await db.rawQuery('''
      $_selectTasks ORDER BY request.id DESC LIMIT ?
    ''', [assistantGroupId, limit]);
    return rows.map(_readTask).toList(growable: false);
  }

  /// Lists all live execution chats owned by this assistant.
  Future<Set<int>> listExecutionGroupIds(int assistantGroupId) async {
    final db = await _database.database;
    final rows = await db.rawQuery('''
      SELECT worker.id FROM assistant_tasks task
      JOIN assistant_home home ON home.group_id = task.assistant_group_id
      JOIN chat_groups owner ON owner.id = home.group_id
      JOIN chat_groups worker ON worker.id = task.group_id
      WHERE task.assistant_group_id = ?
        AND owner.backend_id = ? AND owner.backend_session_id IS NULL
        AND worker.backend_id = ? AND worker.backend_session_id IS NULL
    ''', [assistantGroupId, localAgentBackendId, localAgentBackendId]);
    return {for (final row in rows) row['id'] as int};
  }

  /// Resolves a task only within the supplied assistant conversation.
  Future<AssistantTask?> getTask({
    required int assistantGroupId,
    required int taskId,
  }) async =>
      _getTask(await _database.database, assistantGroupId, taskId);

  /// Records one delegation before its caller hands it to the execution queue.
  Future<({AssistantTask task, int requestId, bool created})> enqueue({
    required int assistantGroupId,
    required int sourceTurnId,
    required String callId,
    required String prompt,
    String? title,
    int? taskId,
    SessionRuntimeConfig? newTaskRuntime,
    required bool Function() isActive,
  }) async {
    final stepId = int.tryParse(callId.split(':').last);
    if (stepId == null || stepId <= 0 || callId != '$sourceTurnId:$stepId') {
      throw ArgumentError('Invalid assistant request identity');
    }
    final taskTitle = title?.trim();
    if (prompt.trim().isEmpty ||
        (taskId == null && (taskTitle ?? '').isEmpty)) {
      throw ArgumentError('A delegation requires a task title and prompt');
    }
    final db = await _database.database;
    return db.transaction((tx) async {
      final source = await tx.rawQuery('''
        SELECT origin.status AS turn_status, step.status AS step_status
        FROM chat_turn_steps step
        JOIN chat_turns origin ON origin.id = step.turn_id
        JOIN assistant_home home ON home.group_id = origin.group_id
        JOIN chat_groups owner ON owner.id = home.group_id
        WHERE step.id = ? AND origin.id = ? AND owner.id = ?
          AND step.tool_name = ? AND owner.backend_id = ?
          AND owner.backend_session_id IS NULL
      ''', [
        stepId,
        sourceTurnId,
        assistantGroupId,
        taskId == null ? _delegateToolName : _continueToolName,
        localAgentBackendId
      ]);
      if (source.isEmpty) {
        throw StateError('The assistant request has no owner');
      }

      final existing = await tx.query(
        _requests,
        columns: ['id', 'task_id', 'prompt'],
        where: 'source_step_id = ? AND source_turn_id = ?',
        whereArgs: [stepId, sourceTurnId],
      );
      if (existing.isNotEmpty) {
        final saved = existing.single;
        final task =
            await _getTask(tx, assistantGroupId, saved['task_id'] as int);
        if (task == null) throw StateError('The delegated task is unavailable');
        if (saved['prompt'] != prompt ||
            (taskId != null && taskId != task.id) ||
            (taskId == null && taskTitle != task.title)) {
          throw StateError('This assistant request was already saved');
        }
        return (task: task, requestId: saved['id'] as int, created: false);
      }

      final binding = source.single;
      if (binding['turn_status'] != ChatTurnStatus.running.name ||
          binding['step_status'] != ChatTurnStepStatus.running.name) {
        throw StateError('The assistant request has stopped');
      }

      final int targetTaskId;
      if (taskId == null) {
        _requireActive(isActive);
        final group = ChatGroup(title: taskTitle!);
        final groupId = await tx.insert('chat_groups', group.toMap());
        if (newTaskRuntime != null) {
          final runtime = newTaskRuntime.copyWith(groupId: groupId).toMap()
            ..remove('id');
          await tx.insert('session_runtime_configs', runtime);
        }
        targetTaskId = await tx.insert('assistant_tasks', {
          'assistant_group_id': assistantGroupId,
          'group_id': groupId,
          'title': taskTitle,
        });
      } else {
        final target = await _getTask(tx, assistantGroupId, taskId);
        if (target == null) {
          throw StateError('The delegated task is unavailable');
        }
        targetTaskId = target.id;
      }

      _requireActive(isActive);
      final requestId = await tx.insert(_requests, {
        'task_id': targetTaskId,
        'source_turn_id': sourceTurnId,
        'source_step_id': stepId,
        'prompt': prompt,
        'state': AssistantTaskRequestState.queued.name,
      });
      final task = await _getTask(tx, assistantGroupId, targetTaskId);
      _requireActive(isActive);
      return (task: task!, requestId: requestId, created: true);
    });
  }

  /// Binds a queued handoff to a durable turn owned by its execution chat.
  Future<void> markDispatched(int requestId, {required int turnId}) async {
    final db = await _database.database;
    await db.transaction((tx) async {
      final rows = await tx.rawQuery('''
        SELECT request.state, request.turn_id
        FROM assistant_task_requests request
        JOIN assistant_tasks task ON task.id = request.task_id
        JOIN chat_turns turn ON turn.group_id = task.group_id
        JOIN chat_groups worker ON worker.id = turn.group_id
        WHERE request.id = ? AND turn.id = ? AND worker.backend_id = ?
          AND worker.backend_session_id IS NULL
      ''', [requestId, turnId, localAgentBackendId]);
      if (rows.isEmpty) throw StateError('The dispatched turn is unavailable');
      final request = rows.single;
      if (request['turn_id'] == turnId &&
          request['state'] == AssistantTaskRequestState.dispatched.name) {
        return;
      }
      if (request['state'] != AssistantTaskRequestState.queued.name) {
        throw StateError('The assistant request has already settled');
      }
      await tx.update(
        _requests,
        {'state': AssistantTaskRequestState.dispatched.name, 'turn_id': turnId},
        where: 'id = ?',
        whereArgs: [requestId],
      );
    });
  }

  /// Records a handoff that stopped before a durable turn was bound to it.
  Future<void> markInterrupted(int requestId) async {
    final db = await _database.database;
    await db.update(
      _requests,
      {'state': AssistantTaskRequestState.interrupted.name},
      where: 'id = ? AND state = ?',
      whereArgs: [requestId, AssistantTaskRequestState.queued.name],
    );
  }

  /// Closes handoffs left by an earlier process without resubmitting them.
  Future<void> markAbandonedRequestsInterrupted() async {
    final db = await _database.database;
    await db.update(
      _requests,
      {'state': AssistantTaskRequestState.interrupted.name},
      where: 'state = ?',
      whereArgs: [AssistantTaskRequestState.queued.name],
    );
  }

  Future<ChatGroup?> _findHome(DatabaseExecutor db) async {
    final rows = await db.rawQuery('''
      SELECT owner.* FROM assistant_home home
      JOIN chat_groups owner ON owner.id = home.group_id
      WHERE home.id = 1
    ''');
    if (rows.isEmpty) return null;
    final group = ChatGroup.fromMap(rows.single);
    if (!group.isLocal) throw StateError('The assistant home is unavailable');
    return group;
  }

  Future<AssistantTask?> _getTask(
      DatabaseExecutor db, int assistantGroupId, int taskId) async {
    final rows = await db.rawQuery('''
      $_selectTasks AND task.id = ?
    ''', [assistantGroupId, taskId]);
    return rows.isEmpty ? null : _readTask(rows.single);
  }

  void _requireActive(bool Function() isActive) {
    if (!isActive()) throw StateError('The assistant request has stopped');
  }

  AssistantTask _readTask(Map<String, Object?> row) => AssistantTask(
        id: row['id'] as int,
        assistantGroupId: row['assistant_group_id'] as int,
        groupId: row['group_id'] as int,
        title: row['title'] as String,
        requestState:
            AssistantTaskRequestState.values.byName(row['state'] as String),
        latestRequestId: row['request_id'] as int,
        latestPrompt: row['prompt'] as String,
        latestTurnId: row['turn_id'] as int?,
      );
}
