import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/assistant_task.dart';
import '../models/chat_group.dart';
import '../models/chat_turn.dart';
import '../models/session/session_runtime_config.dart';
import '../repositories/assistant_task_repository.dart';
import '../repositories/chat_turn_repository.dart';
import '../utils/logger.dart';
import 'agent_run_manager.dart';

/// Status shown in the assistant, based on the accepted request and its turn.
enum AssistantTaskViewStatus {
  queued,
  running,
  awaitingUser,
  completed,
  failed,
  interrupted,
}

/// A durable task with the current status of its most recent request.
class AssistantTaskView {
  const AssistantTaskView({required this.task, required this.status});

  final AssistantTask task;
  final AssistantTaskViewStatus status;
}

/// Hands a saved request to the normal local send queue for its exact owner.
typedef AssistantTaskDispatch = Future<void> Function({
  required int groupId,
  required int requestId,
  required String prompt,
});

/// Owns the assistant catalog and hands accepted work off to local chat.
class AssistantTaskService extends ChangeNotifier {
  AssistantTaskService({
    required AssistantTaskRepository repository,
    required ChatTurnRepository turns,
    required AgentRunManager runs,
    required AssistantTaskDispatch dispatch,
  })  : _repository = repository,
        _turns = turns,
        _runs = runs,
        _dispatch = dispatch;

  final AssistantTaskRepository _repository;
  final ChatTurnRepository _turns;
  final AgentRunManager _runs;
  final AssistantTaskDispatch _dispatch;
  final _workerGroupIds = <int>{};
  int? _homeId;

  int? get homeGroupId => _homeId;

  bool isWorkerGroup(int groupId) => _workerGroupIds.contains(groupId);

  /// Recover receipt state without submitting any interrupted request again.
  Future<void> restore() async {
    await _repository.markAbandonedRequestsInterrupted();
    final id = (await _repository.findHome())?.id;
    _homeId = id;
    if (id != null) {
      _workerGroupIds.addAll(await _repository.listExecutionGroupIds(id));
    }
  }

  /// Opens or creates the single assistant conversation.
  Future<ChatGroup> openHome() async {
    final group = await _repository.openHome();
    if (_homeId != group.id) {
      _homeId = group.id;
      notifyListeners();
    }
    return group;
  }

  /// Commits a source-scoped receipt before the worker may execute.
  Future<({int taskId, String title, bool queued})> delegate({
    required int assistantGroupId,
    required int sourceTurnId,
    required String callId,
    required String prompt,
    required bool Function() ownsExecution,
    String? title,
    int? taskId,
    SessionRuntimeConfig? newTaskRuntime,
  }) async {
    if (assistantGroupId != _homeId || !ownsExecution()) {
      throw StateError('Assistant request owner is unavailable');
    }
    final accepted = await _repository.enqueue(
      assistantGroupId: assistantGroupId,
      sourceTurnId: sourceTurnId,
      callId: callId,
      prompt: prompt,
      title: title,
      taskId: taskId,
      isActive: ownsExecution,
      newTaskRuntime: newTaskRuntime,
    );
    final task = accepted.task;
    _workerGroupIds.add(task.groupId);
    if (accepted.created) {
      if (ownsExecution()) {
        unawaited(_handOff(task.groupId, accepted.requestId, prompt));
      } else {
        await markInterrupted(accepted.requestId);
      }
      notifyListeners();
    }
    return (
      taskId: task.id,
      title: task.title,
      queued: task.requestState == AssistantTaskRequestState.queued,
    );
  }

  Future<void> _handOff(int groupId, int requestId, String prompt) async {
    try {
      await _dispatch(groupId: groupId, requestId: requestId, prompt: prompt);
    } catch (_) {
      Logger.w('AssistantTask', 'task.dispatch_failed');
      try {
        await markInterrupted(requestId);
      } catch (_) {
        Logger.w('AssistantTask', 'task.receipt_update_failed');
      }
    }
  }

  /// Binds the request only after its target turn exists.
  Future<void> markDispatched(int requestId, int turnId) async {
    await _repository.markDispatched(requestId, turnId: turnId);
    notifyListeners();
  }

  /// Records an accepted input that never started a worker turn.
  Future<void> markInterrupted(int requestId) async {
    await _repository.markInterrupted(requestId);
    notifyListeners();
  }

  /// Refreshes task views when an independently executing turn changes phase.
  void reportGroupChange(int groupId) {
    if (isWorkerGroup(groupId)) notifyListeners();
  }

  Future<List<AssistantTaskView>> list({int limit = 20}) async {
    final homeId = _homeId;
    if (homeId == null) return const [];
    final tasks = await _repository.listTasks(homeId, limit: limit);
    return Future.wait(tasks.map(_view));
  }

  Future<AssistantTaskView?> find(int taskId) async {
    final homeId = _homeId;
    if (homeId == null) return null;
    final task =
        await _repository.getTask(assistantGroupId: homeId, taskId: taskId);
    return task == null ? null : _view(task);
  }

  Future<AssistantTaskView> _view(AssistantTask task) async {
    final active = _runs.mainTurnForGroup(task.groupId);
    final status = switch (task.requestState) {
      AssistantTaskRequestState.queued =>
        active?.phase == AgentRunPhase.suspended
            ? AssistantTaskViewStatus.awaitingUser
            : AssistantTaskViewStatus.queued,
      AssistantTaskRequestState.interrupted =>
        AssistantTaskViewStatus.interrupted,
      AssistantTaskRequestState.dispatched => await _readTurnStatus(task),
    };
    return AssistantTaskView(task: task, status: status);
  }

  Future<AssistantTaskViewStatus> _readTurnStatus(AssistantTask task) async {
    final rootId = task.latestTurnId;
    if (rootId == null) return AssistantTaskViewStatus.interrupted;
    final root = await _turns.getTurn(rootId);
    if (root == null || root.groupId != task.groupId) {
      return AssistantTaskViewStatus.interrupted;
    }
    ChatTurn turn = root;
    if (turn.stopReason == ChatTurn.compactionContinuationReason) {
      final candidates = await _turns.getTurnsByGroup(task.groupId);
      for (final candidate in candidates.reversed) {
        if (candidate.id! > rootId &&
            (await _turns.taskTurnIds(candidate)).contains(rootId)) {
          turn = candidate;
          break;
        }
      }
    }
    if (turn.stopReason == ChatTurn.compactionContinuationReason) {
      return AssistantTaskViewStatus.running;
    }
    return switch (turn.status) {
      ChatTurnStatus.running => AssistantTaskViewStatus.running,
      ChatTurnStatus.awaitingToolConfirmation ||
      ChatTurnStatus.awaitingUserInteraction =>
        AssistantTaskViewStatus.awaitingUser,
      ChatTurnStatus.completed => AssistantTaskViewStatus.completed,
      ChatTurnStatus.failed ||
      ChatTurnStatus.maxIterationsReached =>
        AssistantTaskViewStatus.failed,
      ChatTurnStatus.cancelled => AssistantTaskViewStatus.interrupted,
    };
  }
}
