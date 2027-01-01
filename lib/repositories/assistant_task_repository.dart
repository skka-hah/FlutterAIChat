import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../database/database_helper.dart';
import '../models/agent/chat_turn_step.dart';
import '../models/assistant_task.dart';
import '../models/chat/chat_attachment.dart';
import '../models/chat_group.dart';
import '../models/chat_turn.dart';
import '../models/session/session_runtime_config.dart';
import '../storage/web_chat_storage.dart';

/// Stores the assistant home, its delegated tasks, and individual handoffs.
abstract class AssistantTaskRepository {
  factory AssistantTaskRepository(DatabaseHelper database) =
      _SqliteAssistantTaskRepository;

  factory AssistantTaskRepository.web(WebChatStorage storage) =
      _WebAssistantTaskRepository;

  /// Finds the persisted home without opening or selecting a conversation.
  Future<ChatGroup?> findHome();

  /// Opens or creates the current installation's single assistant conversation.
  Future<ChatGroup> openHome();

  /// Lists available tasks by the recency of their latest accepted requests.
  Future<List<AssistantTask>> listTasks(int assistantGroupId, {int limit = 20});

  /// Lists all live execution chats owned by this assistant.
  Future<Set<int>> listExecutionGroupIds(int assistantGroupId);

  /// Resolves a task only within the supplied assistant conversation.
  Future<AssistantTask?> getTask({
    required int assistantGroupId,
    required int taskId,
  });

  /// Records one delegation before its caller hands it to the execution queue.
  Future<({AssistantTask task, int requestId, bool created})> enqueue({
    required int assistantGroupId,
    required int sourceTurnId,
    required String callId,
    required String prompt,
    List<ChatAttachment> attachments = const <ChatAttachment>[],
    String? title,
    int? taskId,
    SessionRuntimeConfig? newTaskRuntime,
    required bool Function() isActive,
  });

  /// Records a manual retry request for an existing task using its latest prompt.
  Future<({AssistantTask task, int requestId})> enqueueRetry({
    required int assistantGroupId,
    required int taskId,
  });

  /// Binds a queued handoff to a durable turn owned by its execution chat.
  Future<void> markDispatched(int requestId, {required int turnId});

  /// Records a handoff that stopped before a durable turn was bound to it.
  Future<void> markInterrupted(int requestId);

  /// Closes handoffs left by an earlier process without resubmitting them.
  Future<void> markAbandonedRequestsInterrupted();
}

const _delegateToolName = 'delegate_assistant_task';
const _continueToolName = 'continue_assistant_task';

({int stepId, String? taskTitle}) _validateEnqueueArguments({
  required int sourceTurnId,
  required String callId,
  required String prompt,
  required String? title,
  required int? taskId,
}) {
  final stepId = int.tryParse(callId.split(':').last);
  if (stepId == null || stepId <= 0 || callId != '$sourceTurnId:$stepId') {
    throw ArgumentError('Invalid assistant request identity');
  }
  final taskTitle = title?.trim();
  if (prompt.trim().isEmpty ||
      (taskId == null && (taskTitle ?? '').isEmpty)) {
    throw ArgumentError('A delegation requires a task title and prompt');
  }
  return (stepId: stepId, taskTitle: taskTitle);
}

void _requireActive(bool Function() isActive) {
  if (!isActive()) throw StateError('The assistant request has stopped');
}

String? _encodeAttachments(List<ChatAttachment> attachments) {
  if (attachments.isEmpty) return null;
  return jsonEncode(attachments.map((item) => item.toJson()).toList());
}

List<ChatAttachment> _decodeAttachments(Object? raw) {
  if (raw == null) return const <ChatAttachment>[];
  try {
    final decoded = raw is String ? jsonDecode(raw) : raw;
    if (decoded is! List) return const <ChatAttachment>[];
    return decoded
        .whereType<Map>()
        .map((item) => ChatAttachment.fromJson(Map<String, dynamic>.from(item)))
        .toList(growable: false);
  } catch (_) {
    return const <ChatAttachment>[];
  }
}

class _SqliteAssistantTaskRepository implements AssistantTaskRepository {
  _SqliteAssistantTaskRepository(this._database);

  static const _requests = 'assistant_task_requests';
  static const _selectTasks = '''
    SELECT task.id, task.assistant_group_id, task.group_id, task.title,
      request.id AS request_id, request.prompt, request.attachments_json,
      request.state, request.turn_id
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

  @override
  Future<ChatGroup?> findHome() async => _findHome(await _database.database);

  @override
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

  @override
  Future<List<AssistantTask>> listTasks(int assistantGroupId,
      {int limit = 20}) async {
    if (limit <= 0) return const [];
    final db = await _database.database;
    final rows = await db.rawQuery('''
      $_selectTasks ORDER BY request.id DESC LIMIT ?
    ''', [assistantGroupId, limit]);
    return rows.map(_readTask).toList(growable: false);
  }

  @override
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

  @override
  Future<AssistantTask?> getTask({
    required int assistantGroupId,
    required int taskId,
  }) async =>
      _getTask(await _database.database, assistantGroupId, taskId);

  @override
  Future<({AssistantTask task, int requestId, bool created})> enqueue({
    required int assistantGroupId,
    required int sourceTurnId,
    required String callId,
    required String prompt,
    List<ChatAttachment> attachments = const <ChatAttachment>[],
    String? title,
    int? taskId,
    SessionRuntimeConfig? newTaskRuntime,
    required bool Function() isActive,
  }) async {
    final (:stepId, :taskTitle) = _validateEnqueueArguments(
      sourceTurnId: sourceTurnId,
      callId: callId,
      prompt: prompt,
      title: title,
      taskId: taskId,
    );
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
        'attachments_json': _encodeAttachments(attachments),
        'state': AssistantTaskRequestState.queued.name,
      });
      final task = await _getTask(tx, assistantGroupId, targetTaskId);
      _requireActive(isActive);
      return (task: task!, requestId: requestId, created: true);
    });
  }

  @override
  Future<({AssistantTask task, int requestId})> enqueueRetry({
    required int assistantGroupId,
    required int taskId,
  }) async {
    final db = await _database.database;
    return db.transaction((tx) async {
      final target = await _getTask(tx, assistantGroupId, taskId);
      if (target == null) {
        throw StateError('The delegated task is unavailable');
      }
      if (target.requestState == AssistantTaskRequestState.queued) {
        throw StateError('The assistant request is already queued');
      }
      if (target.latestPrompt.trim().isEmpty) {
        throw StateError('The delegated task prompt is unavailable');
      }
      final requestId = await tx.insert(_requests, {
        'task_id': target.id,
        'source_turn_id': null,
        'source_step_id': null,
        'prompt': target.latestPrompt,
        'attachments_json': _encodeAttachments(target.latestAttachments),
        'state': AssistantTaskRequestState.queued.name,
      });
      final updated = await _getTask(tx, assistantGroupId, target.id);
      return (task: updated!, requestId: requestId);
    });
  }

  @override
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

  @override
  Future<void> markInterrupted(int requestId) async {
    final db = await _database.database;
    await db.update(
      _requests,
      {'state': AssistantTaskRequestState.interrupted.name},
      where: 'id = ? AND state = ?',
      whereArgs: [requestId, AssistantTaskRequestState.queued.name],
    );
  }

  @override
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

  AssistantTask _readTask(Map<String, Object?> row) => AssistantTask(
        id: row['id'] as int,
        assistantGroupId: row['assistant_group_id'] as int,
        groupId: row['group_id'] as int,
        title: row['title'] as String,
        requestState:
            AssistantTaskRequestState.values.byName(row['state'] as String),
        latestRequestId: row['request_id'] as int,
        latestPrompt: row['prompt'] as String,
        latestAttachments: _decodeAttachments(row['attachments_json']),
        latestTurnId: row['turn_id'] as int?,
      );
}

class _WebAssistantTaskRepository implements AssistantTaskRepository {
  _WebAssistantTaskRepository(this._storage);

  final WebChatStorage _storage;

  @override
  Future<ChatGroup?> findHome() => _storage.readAssistantSnapshot(
        (snapshot) async => _findHome(snapshot.groups, snapshot.assistantState),
      );

  @override
  Future<ChatGroup> openHome() => _storage.runAssistantTransaction((tx) async {
        final existing = _findHome(tx.groups, tx.assistantState);
        if (existing != null) return existing;
        final groupId = tx.allocateGroupId();
        final group = ChatGroup(title: '个人助手').copyWith(id: groupId);
        tx.groups.add(group.toMap());
        tx.assistantState['homeGroupId'] = groupId;
        tx.markGroupsDirty();
        tx.markAssistantDirty();
        return group;
      });

  @override
  Future<List<AssistantTask>> listTasks(
    int assistantGroupId, {
    int limit = 20,
  }) async {
    if (limit <= 0) return const [];
    return _storage.readAssistantSnapshot((snapshot) async {
      final tasks = _selectTasks(
        snapshot.groups,
        snapshot.assistantState,
        assistantGroupId,
      );
      if (tasks.isEmpty) return const [];
      tasks.sort((a, b) => b.latestRequestId.compareTo(a.latestRequestId));
      return tasks.take(limit).toList(growable: false);
    });
  }

  @override
  Future<Set<int>> listExecutionGroupIds(int assistantGroupId) =>
      _storage.readAssistantSnapshot((snapshot) async {
        final groupsById = _groupsById(snapshot.groups);
        final owner = _localHome(groupsById, snapshot.assistantState,
            assistantGroupId: assistantGroupId);
        if (owner == null) return const {};
        final tasks = (snapshot.assistantState['tasks'] as List)
            .cast<Map<String, dynamic>>();
        final result = <int>{};
        for (final task in tasks) {
          if (task['assistant_group_id'] != assistantGroupId) continue;
          final workerId = task['group_id'] as int?;
          if (workerId == null) continue;
          final worker = groupsById[workerId];
          if (worker != null && worker.isLocal) {
            result.add(workerId);
          }
        }
        return result;
      });

  @override
  Future<AssistantTask?> getTask({
    required int assistantGroupId,
    required int taskId,
  }) =>
      _storage.readAssistantSnapshot(
        (snapshot) async => _getTask(
          snapshot.groups,
          snapshot.assistantState,
          assistantGroupId,
          taskId,
        ),
      );

  @override
  Future<({AssistantTask task, int requestId, bool created})> enqueue({
    required int assistantGroupId,
    required int sourceTurnId,
    required String callId,
    required String prompt,
    List<ChatAttachment> attachments = const <ChatAttachment>[],
    String? title,
    int? taskId,
    SessionRuntimeConfig? newTaskRuntime,
    required bool Function() isActive,
  }) async {
    final (:stepId, :taskTitle) = _validateEnqueueArguments(
      sourceTurnId: sourceTurnId,
      callId: callId,
      prompt: prompt,
      title: title,
      taskId: taskId,
    );
    return _storage.runAssistantTransaction((tx) async {
      final groupsById = _groupsById(tx.groups);
      final owner = _localHome(
        groupsById,
        tx.assistantState,
        assistantGroupId: assistantGroupId,
      );
      if (owner == null) {
        throw StateError('The assistant request has no owner');
      }
      final origin = tx.turns
          .where((row) =>
              row['id'] == sourceTurnId && row['group_id'] == assistantGroupId)
          .singleOrNull;
      final expectedTool =
          taskId == null ? _delegateToolName : _continueToolName;
      final step = tx.turnSteps
          .where((row) =>
              row['id'] == stepId &&
              row['turn_id'] == sourceTurnId &&
              row['tool_name'] == expectedTool)
          .singleOrNull;
      if (origin == null || step == null) {
        throw StateError('The assistant request has no owner');
      }

      final requests =
          (tx.assistantState['requests'] as List).cast<Map<String, dynamic>>();
      final existing = requests
          .where((row) =>
              row['source_step_id'] == stepId &&
              row['source_turn_id'] == sourceTurnId)
          .singleOrNull;
      if (existing != null) {
        final task = _getTask(
          tx.groups,
          tx.assistantState,
          assistantGroupId,
          existing['task_id'] as int,
        );
        if (task == null) {
          throw StateError('The delegated task is unavailable');
        }
        if (existing['prompt'] != prompt ||
            (taskId != null && taskId != task.id) ||
            (taskId == null && taskTitle != task.title)) {
          throw StateError('This assistant request was already saved');
        }
        return (task: task, requestId: existing['id'] as int, created: false);
      }

      if (origin['status'] != ChatTurnStatus.running.name ||
          step['status'] != ChatTurnStepStatus.running.name) {
        throw StateError('The assistant request has stopped');
      }

      final tasks =
          (tx.assistantState['tasks'] as List).cast<Map<String, dynamic>>();
      final int targetTaskId;
      if (taskId == null) {
        _requireActive(isActive);
        final groupId = tx.allocateGroupId();
        final workerGroup = ChatGroup(title: taskTitle!).copyWith(id: groupId);
        tx.groups.add(workerGroup.toMap());
        tx.markGroupsDirty();
        if (newTaskRuntime != null) {
          final configId = tx.allocateRuntimeConfigId();
          tx.runtimeConfigs.removeWhere((row) => row['group_id'] == groupId);
          tx.runtimeConfigs.add({
            ...newTaskRuntime.copyWith(groupId: groupId).toMap(),
            'id': configId,
          });
          tx.markConfigsDirty();
        }
        targetTaskId = tx.assistantState['nextTaskId'] as int;
        tx.assistantState['nextTaskId'] = targetTaskId + 1;
        tasks.add({
          'id': targetTaskId,
          'assistant_group_id': assistantGroupId,
          'group_id': groupId,
          'title': taskTitle,
        });
      } else {
        final target =
            _getTask(tx.groups, tx.assistantState, assistantGroupId, taskId);
        if (target == null) {
          throw StateError('The delegated task is unavailable');
        }
        targetTaskId = target.id;
      }

      _requireActive(isActive);
      final requestId = tx.assistantState['nextRequestId'] as int;
      tx.assistantState['nextRequestId'] = requestId + 1;
      requests.add({
        'id': requestId,
        'task_id': targetTaskId,
        'source_turn_id': sourceTurnId,
        'source_step_id': stepId,
        'turn_id': null,
        'prompt': prompt,
        if (attachments.isNotEmpty)
          'attachments': attachments.map((item) => item.toJson()).toList(),
        'state': AssistantTaskRequestState.queued.name,
      });
      final task = _getTask(
        tx.groups,
        tx.assistantState,
        assistantGroupId,
        targetTaskId,
      );
      _requireActive(isActive);
      tx.markAssistantDirty();
      return (task: task!, requestId: requestId, created: true);
    });
  }

  @override
  Future<({AssistantTask task, int requestId})> enqueueRetry({
    required int assistantGroupId,
    required int taskId,
  }) =>
      _storage.runAssistantTransaction((tx) async {
        final target = _getTask(
          tx.groups,
          tx.assistantState,
          assistantGroupId,
          taskId,
        );
        if (target == null) {
          throw StateError('The delegated task is unavailable');
        }
        if (target.requestState == AssistantTaskRequestState.queued) {
          throw StateError('The assistant request is already queued');
        }
        if (target.latestPrompt.trim().isEmpty) {
          throw StateError('The delegated task prompt is unavailable');
        }
        final requests = (tx.assistantState['requests'] as List)
            .cast<Map<String, dynamic>>();
        final requestId = tx.assistantState['nextRequestId'] as int;
        tx.assistantState['nextRequestId'] = requestId + 1;
        requests.add({
          'id': requestId,
          'task_id': target.id,
          'source_turn_id': null,
          'source_step_id': null,
          'turn_id': null,
          'prompt': target.latestPrompt,
          if (target.latestAttachments.isNotEmpty)
            'attachments':
                target.latestAttachments.map((item) => item.toJson()).toList(),
          'state': AssistantTaskRequestState.queued.name,
        });
        final updated = _getTask(
          tx.groups,
          tx.assistantState,
          assistantGroupId,
          target.id,
        );
        tx.markAssistantDirty();
        return (task: updated!, requestId: requestId);
      });

  @override
  Future<void> markDispatched(int requestId, {required int turnId}) =>
      _storage.runAssistantTransaction((tx) async {
        final requests = (tx.assistantState['requests'] as List)
            .cast<Map<String, dynamic>>();
        final tasks =
            (tx.assistantState['tasks'] as List).cast<Map<String, dynamic>>();
        final request =
            requests.where((row) => row['id'] == requestId).singleOrNull;
        if (request == null) {
          throw StateError('The dispatched turn is unavailable');
        }
        final task =
            tasks.where((row) => row['id'] == request['task_id']).singleOrNull;
        final workerId = task?['group_id'] as int?;
        if (workerId == null) {
          throw StateError('The dispatched turn is unavailable');
        }
        final worker = _groupsById(tx.groups)[workerId];
        final turn = tx.turns
            .where((row) => row['id'] == turnId && row['group_id'] == workerId)
            .singleOrNull;
        if (worker == null || !worker.isLocal || turn == null) {
          throw StateError('The dispatched turn is unavailable');
        }
        if (request['turn_id'] == turnId &&
            request['state'] == AssistantTaskRequestState.dispatched.name) {
          return;
        }
        if (request['state'] != AssistantTaskRequestState.queued.name) {
          throw StateError('The assistant request has already settled');
        }
        request['state'] = AssistantTaskRequestState.dispatched.name;
        request['turn_id'] = turnId;
        tx.markAssistantDirty();
      });

  @override
  Future<void> markInterrupted(int requestId) =>
      _storage.runAssistantTransaction((tx) async {
        final requests = (tx.assistantState['requests'] as List)
            .cast<Map<String, dynamic>>();
        for (final request in requests) {
          if (request['id'] == requestId &&
              request['state'] == AssistantTaskRequestState.queued.name) {
            request['state'] = AssistantTaskRequestState.interrupted.name;
            tx.markAssistantDirty();
          }
        }
      });

  @override
  Future<void> markAbandonedRequestsInterrupted() =>
      _storage.runAssistantTransaction((tx) async {
        final requests = (tx.assistantState['requests'] as List)
            .cast<Map<String, dynamic>>();
        for (final request in requests) {
          if (request['state'] == AssistantTaskRequestState.queued.name) {
            request['state'] = AssistantTaskRequestState.interrupted.name;
            tx.markAssistantDirty();
          }
        }
      });

  static Map<int, ChatGroup> _groupsById(List<Map<String, dynamic>> rows) {
    final map = <int, ChatGroup>{};
    for (final row in rows) {
      final group = ChatGroup.fromMap(row);
      if (group.id != null) map[group.id!] = group;
    }
    return map;
  }

  static ChatGroup? _findHome(
    List<Map<String, dynamic>> groups,
    Map<String, dynamic> state,
  ) {
    final homeId = state['homeGroupId'] as int?;
    if (homeId == null) return null;
    final group = _groupsById(groups)[homeId];
    if (group == null) return null;
    if (!group.isLocal) throw StateError('The assistant home is unavailable');
    return group;
  }

  static ChatGroup? _localHome(
    Map<int, ChatGroup> groupsById,
    Map<String, dynamic> state, {
    required int assistantGroupId,
  }) {
    if (state['homeGroupId'] != assistantGroupId) return null;
    final owner = groupsById[assistantGroupId];
    if (owner == null || !owner.isLocal) return null;
    return owner;
  }

  static List<AssistantTask> _selectTasks(
    List<Map<String, dynamic>> groups,
    Map<String, dynamic> state,
    int assistantGroupId, {
    int? taskId,
  }) {
    final groupsById = _groupsById(groups);
    if (_localHome(groupsById, state, assistantGroupId: assistantGroupId) ==
        null) {
      return const [];
    }
    final tasks = (state['tasks'] as List).cast<Map<String, dynamic>>();
    final requests = (state['requests'] as List).cast<Map<String, dynamic>>();
    final latestByTask = <int, Map<String, dynamic>>{};
    for (final request in requests) {
      final tid = request['task_id'] as int;
      final current = latestByTask[tid];
      if (current == null ||
          (request['id'] as int) > (current['id'] as int)) {
        latestByTask[tid] = request;
      }
    }
    final result = <AssistantTask>[];
    for (final task in tasks) {
      final tid = task['id'] as int;
      if (taskId != null && tid != taskId) continue;
      if (task['assistant_group_id'] != assistantGroupId) continue;
      final workerId = task['group_id'] as int?;
      if (workerId == null) continue;
      final worker = groupsById[workerId];
      if (worker == null || !worker.isLocal) continue;
      final latest = latestByTask[tid];
      if (latest == null) continue;
      result.add(AssistantTask(
        id: tid,
        assistantGroupId: assistantGroupId,
        groupId: workerId,
        title: task['title'] as String,
        requestState: AssistantTaskRequestState.values
            .byName(latest['state'] as String),
        latestRequestId: latest['id'] as int,
        latestPrompt: latest['prompt'] as String,
        latestAttachments: _decodeAttachments(latest['attachments']),
        latestTurnId: latest['turn_id'] as int?,
      ));
    }
    return result;
  }

  static AssistantTask? _getTask(
    List<Map<String, dynamic>> groups,
    Map<String, dynamic> state,
    int assistantGroupId,
    int taskId,
  ) {
    final matches = _selectTasks(
      groups,
      state,
      assistantGroupId,
      taskId: taskId,
    );
    return matches.isEmpty ? null : matches.single;
  }
}
