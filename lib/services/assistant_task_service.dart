import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/assistant_task.dart';
import '../models/chat/chat_attachment.dart';
import '../models/chat_event.dart';
import '../models/chat_group.dart';
import '../models/chat_message.dart';
import '../models/chat_turn.dart';
import '../models/session/session_runtime_config.dart';
import '../models/tool/tool_result.dart';
import '../repositories/assistant_task_repository.dart';
import '../repositories/chat_event_repository.dart';
import '../repositories/chat_turn_repository.dart';
import '../utils/logger.dart';
import 'agent_run_manager.dart';
import 'session_runtime_marker_service.dart';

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
  const AssistantTaskView({
    required this.task,
    required this.status,
    this.resultPreview,
  });

  final AssistantTask task;
  final AssistantTaskViewStatus status;

  /// Concise single-line preview of the completed output or failure hint.
  final String? resultPreview;

  bool get canCancel => switch (status) {
        AssistantTaskViewStatus.queued ||
        AssistantTaskViewStatus.running ||
        AssistantTaskViewStatus.awaitingUser =>
          true,
        AssistantTaskViewStatus.completed ||
        AssistantTaskViewStatus.failed ||
        AssistantTaskViewStatus.interrupted =>
          false,
      };

  bool get canRetry =>
      status == AssistantTaskViewStatus.interrupted ||
      status == AssistantTaskViewStatus.failed;
}

/// Durable readback snapshot for one delegated assistant task.
class AssistantTaskResult {
  const AssistantTaskResult({
    required this.taskId,
    required this.title,
    required this.status,
    this.resultText,
    this.truncated = false,
    this.sources = const [],
    this.errorReason,
  });

  final int taskId;
  final String title;
  final AssistantTaskViewStatus status;
  final String? resultText;
  final bool truncated;
  final List<String> sources;
  final String? errorReason;
}

/// Hands a saved request to the normal local send queue for its exact owner.
typedef AssistantTaskDispatch = Future<void> Function({
  required int groupId,
  required int requestId,
  required String prompt,
  List<ChatAttachment> attachments,
});

/// Notifies UI state owners when a suspended worker turn is cancelled directly.
typedef AssistantSuspendedTurnCancelledCallback = void Function({
  required int groupId,
  required int turnId,
  ChatMessage? updatedCard,
});

/// Notifies queue owners when a queued assistant request is cancelled.
typedef AssistantQueuedRequestCancelledCallback = void Function({
  required int groupId,
  required int requestId,
});

/// Owns the assistant catalog and hands accepted work off to local chat.
class AssistantTaskService extends ChangeNotifier {
  /// Maximum number of Unicode scalars returned in a task result excerpt.
  static const maxResultRunes = 4000;

  /// Maximum number of Unicode scalars shown in a task view preview.
  static const maxPreviewRunes = 140;

  static const _maxSourceCount = 8;
  static const _maxSourceTitleRunes = 160;
  static const _maxErrorReasonRunes = 300;

  AssistantTaskService({
    required AssistantTaskRepository repository,
    required ChatTurnRepository turns,
    ChatEventRepository? events,
    required AgentRunManager runs,
    required AssistantTaskDispatch dispatch,
    AssistantSuspendedTurnCancelledCallback? onSuspendedTurnCancelled,
    AssistantQueuedRequestCancelledCallback? onQueuedRequestCancelled,
  })  : _repository = repository,
        _turns = turns,
        _events = events,
        _runs = runs,
        _dispatch = dispatch {
    if (onSuspendedTurnCancelled != null) {
      _suspendedCancelCallbacks.add(onSuspendedTurnCancelled);
    }
    if (onQueuedRequestCancelled != null) {
      _queuedCancelCallbacks.add(onQueuedRequestCancelled);
    }
  }

  final AssistantTaskRepository _repository;
  final ChatTurnRepository _turns;
  final ChatEventRepository? _events;
  final AgentRunManager _runs;
  final AssistantTaskDispatch _dispatch;
  final _workerGroupIds = <int>{};
  final _retryingTaskIds = <int>{};
  final _cancelledRequestIds = <int>{};
  final _suspendedCancelCallbacks =
      <AssistantSuspendedTurnCancelledCallback>[];
  final _queuedCancelCallbacks = <AssistantQueuedRequestCancelledCallback>[];
  int? _homeId;

  int? get homeGroupId => _homeId;

  bool isWorkerGroup(int groupId) => _workerGroupIds.contains(groupId);

  /// Whether [requestId] was explicitly cancelled before dispatch completed.
  bool isRequestCancelled(int requestId) =>
      _cancelledRequestIds.contains(requestId);

  /// Attaches runtime UI/queue cleanup hooks for direct task cancellations.
  VoidCallback registerCancellationHooks({
    AssistantSuspendedTurnCancelledCallback? onSuspendedTurnCancelled,
    AssistantQueuedRequestCancelledCallback? onQueuedRequestCancelled,
  }) {
    if (onSuspendedTurnCancelled != null) {
      _suspendedCancelCallbacks.add(onSuspendedTurnCancelled);
    }
    if (onQueuedRequestCancelled != null) {
      _queuedCancelCallbacks.add(onQueuedRequestCancelled);
    }
    return () {
      if (onSuspendedTurnCancelled != null) {
        _suspendedCancelCallbacks.remove(onSuspendedTurnCancelled);
      }
      if (onQueuedRequestCancelled != null) {
        _queuedCancelCallbacks.remove(onQueuedRequestCancelled);
      }
    };
  }

  /// Updates cached home/worker bindings after a conversation is deleted.
  void onGroupDeleted(int groupId) {
    var changed = false;
    if (_homeId == groupId) {
      _homeId = null;
      _workerGroupIds.clear();
      changed = true;
    } else if (_workerGroupIds.remove(groupId)) {
      changed = true;
    }
    if (changed) notifyListeners();
  }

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
    bool includeAttachments = true,
    String? title,
    int? taskId,
    SessionRuntimeConfig? newTaskRuntime,
  }) async {
    if (assistantGroupId != _homeId || !ownsExecution()) {
      throw StateError('Assistant request owner is unavailable');
    }
    final sourceAttachments = includeAttachments
        ? await _loadSourceTurnAttachments(
            assistantGroupId: assistantGroupId,
            sourceTurnId: sourceTurnId,
          )
        : const <ChatAttachment>[];
    final accepted = await _repository.enqueue(
      assistantGroupId: assistantGroupId,
      sourceTurnId: sourceTurnId,
      callId: callId,
      prompt: prompt,
      attachments: sourceAttachments,
      title: title,
      taskId: taskId,
      isActive: ownsExecution,
      newTaskRuntime: newTaskRuntime,
    );
    final task = accepted.task;
    _workerGroupIds.add(task.groupId);
    if (accepted.created) {
      if (ownsExecution()) {
        final forwarded = _cloneForWorkerDispatch(
          task.latestAttachments,
          requestId: accepted.requestId,
        );
        unawaited(
          _handOff(
            task.groupId,
            accepted.requestId,
            prompt,
            attachments: forwarded,
          ),
        );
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

  /// Cancels an active or queued delegated task owned by the assistant home.
  Future<bool> cancelTask(int taskId) async {
    final homeId = _homeId;
    if (homeId == null) return false;
    final task =
        await _repository.getTask(assistantGroupId: homeId, taskId: taskId);
    if (task == null) return false;

    var changed = false;
    final active = _runs.mainTurnForGroup(task.groupId);
    if (active != null) {
      if (active.phase == AgentRunPhase.suspended) {
        final suspendedTurnId = active.turnId;
        if (suspendedTurnId != null) {
          final settled = await _cancelSuspendedWorkerTurn(
            groupId: task.groupId,
            turnId: suspendedTurnId,
          );
          final released = _runs.releaseSuspendedTurn(
            groupId: task.groupId,
            turnId: suspendedTurnId,
          );
          if (settled || released) {
            changed = true;
          }
        }
      } else if (_runs.cancel(active.runId)) {
        changed = true;
      }
    }

    if (task.requestState == AssistantTaskRequestState.queued) {
      _cancelledRequestIds.add(task.latestRequestId);
      await _repository.markInterrupted(task.latestRequestId);
      for (final callback in List.of(_queuedCancelCallbacks)) {
        callback(groupId: task.groupId, requestId: task.latestRequestId);
      }
      changed = true;
    } else if (!changed &&
        active == null &&
        task.requestState == AssistantTaskRequestState.dispatched) {
      final latest = await _resolveLatestTurn(task);
      if (latest != null &&
          latest.turn.id != null &&
          await _cancelSuspendedWorkerTurn(
            groupId: task.groupId,
            turnId: latest.turn.id!,
          )) {
        changed = true;
      }
    }

    if (changed) notifyListeners();
    return changed;
  }

  Future<bool> _cancelSuspendedWorkerTurn({
    required int groupId,
    required int turnId,
  }) async {
    final turn = await _turns.getTurn(turnId);
    if (turn == null ||
        turn.groupId != groupId ||
        (turn.status != ChatTurnStatus.awaitingUserInteraction &&
            turn.status != ChatTurnStatus.awaitingToolConfirmation)) {
      return false;
    }
    final updatedCard = await _turns.cancelSuspendedInteractionTurn(
      turnId,
      eventRepository: _events,
    );
    for (final callback in List.of(_suspendedCancelCallbacks)) {
      callback(
        groupId: groupId,
        turnId: turnId,
        updatedCard: updatedCard,
      );
    }
    return true;
  }

  /// Explicitly retries an interrupted or failed delegated task by user action.
  /// Never call during startup recovery.
  Future<bool> retryTask(int taskId) async {
    final homeId = _homeId;
    if (homeId == null || !_retryingTaskIds.add(taskId)) return false;
    try {
      final task =
          await _repository.getTask(assistantGroupId: homeId, taskId: taskId);
      if (task == null) return false;
      if (_runs.mainTurnForGroup(task.groupId) != null) return false;
      final resolved = await _resolveTaskState(task);
      if (resolved.status != AssistantTaskViewStatus.interrupted &&
          resolved.status != AssistantTaskViewStatus.failed) {
        return false;
      }
      final ({AssistantTask task, int requestId}) retried;
      try {
        retried = await _repository.enqueueRetry(
          assistantGroupId: homeId,
          taskId: taskId,
        );
      } on StateError {
        return false;
      }
      _workerGroupIds.add(retried.task.groupId);
      final forwarded = _cloneForWorkerDispatch(
        retried.task.latestAttachments,
        requestId: retried.requestId,
      );
      unawaited(
        _handOff(
          retried.task.groupId,
          retried.requestId,
          retried.task.latestPrompt,
          attachments: forwarded,
        ),
      );
      notifyListeners();
      return true;
    } finally {
      _retryingTaskIds.remove(taskId);
    }
  }

  /// Reads the durable status and bounded output of a task owned by this home.
  Future<AssistantTaskResult?> readResult(int taskId) async {
    final homeId = _homeId;
    if (homeId == null) return null;
    final task =
        await _repository.getTask(assistantGroupId: homeId, taskId: taskId);
    if (task == null) return null;

    final resolved = await _resolveTaskState(task);
    final eventsRepo = _events;
    final events = eventsRepo != null && resolved.turnIds.isNotEmpty
        ? await eventsRepo.listEventsForTurns(
            task.groupId,
            resolved.turnIds.toSet(),
          )
        : const <ChatEvent>[];

    String? resultText;
    var truncated = false;
    String? errorReason;
    if (resolved.status == AssistantTaskViewStatus.completed) {
      final raw = _extractCompletedText(
        task.groupId,
        resolved.latestTurn,
        events,
      );
      if (raw != null) {
        final bounded = _boundRunes(raw, maxResultRunes);
        resultText = bounded.text;
        truncated = bounded.truncated;
      }
    } else {
      final rawReason = _extractErrorReason(
        task,
        resolved.status,
        resolved.latestTurn,
        events,
      );
      if (rawReason != null) {
        errorReason = _boundRunes(rawReason, _maxErrorReasonRunes).text;
      }
    }

    return AssistantTaskResult(
      taskId: task.id,
      title: task.title,
      status: resolved.status,
      resultText: resultText,
      truncated: truncated,
      sources: _extractSourceTitles(task.groupId, events),
      errorReason: errorReason,
    );
  }

  Future<void> _handOff(
    int groupId,
    int requestId,
    String prompt, {
    List<ChatAttachment> attachments = const <ChatAttachment>[],
  }) async {
    if (_cancelledRequestIds.contains(requestId)) return;
    try {
      await _dispatch(
        groupId: groupId,
        requestId: requestId,
        prompt: prompt,
        attachments: attachments,
      );
    } catch (_) {
      if (_cancelledRequestIds.contains(requestId)) return;
      Logger.w('AssistantTask', 'task.dispatch_failed');
      try {
        await markInterrupted(requestId);
      } catch (_) {
        Logger.w('AssistantTask', 'task.receipt_update_failed');
      }
    }
  }

  Future<List<ChatAttachment>> _loadSourceTurnAttachments({
    required int assistantGroupId,
    required int sourceTurnId,
  }) async {
    final turn = await _turns.getTurn(sourceTurnId);
    if (turn == null || turn.groupId != assistantGroupId) {
      return const <ChatAttachment>[];
    }
    final runtimeContext = turn
        .providerStateJson?[SessionRuntimeMarkerService.runtimeContextKey];
    if (runtimeContext is! Map) return const <ChatAttachment>[];
    final raw = runtimeContext['user_attachments'];
    if (raw is! List) return const <ChatAttachment>[];
    final attachments = <ChatAttachment>[];
    for (final item in raw) {
      if (item is! Map) continue;
      try {
        final parsed = ChatAttachment.fromJson(Map<String, dynamic>.from(item));
        if (parsed.status != ChatAttachmentStatus.failed) {
          attachments.add(parsed);
        }
      } catch (_) {
        // Ignore malformed legacy attachment records.
      }
    }
    return attachments;
  }

  List<ChatAttachment> _cloneForWorkerDispatch(
    List<ChatAttachment> attachments, {
    required int requestId,
  }) {
    if (attachments.isEmpty) return const <ChatAttachment>[];
    return [
      for (final (index, item) in attachments.indexed)
        item.copyWith(
          localId: 'assistant_req_${requestId}_${index}_${item.localId}',
        ),
    ];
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
    final resolved = await _resolveTaskState(task);
    final preview = await _buildResultPreview(
      task,
      resolved.status,
      resolved.latestTurn,
    );
    return AssistantTaskView(
      task: task,
      status: resolved.status,
      resultPreview: preview,
    );
  }

  Future<String?> _buildResultPreview(
    AssistantTask task,
    AssistantTaskViewStatus status,
    ChatTurn? latestTurn,
  ) async {
    final eventsRepo = _events;
    switch (status) {
      case AssistantTaskViewStatus.completed:
        var text = _nonEmptyTrimmed(latestTurn?.finalResponseText);
        if (text == null && eventsRepo != null && latestTurn?.id != null) {
          final events = await eventsRepo.listEventsForTurns(
            task.groupId,
            {latestTurn!.id!},
          );
          text = _extractCompletedText(task.groupId, latestTurn, events);
        }
        return text == null ? null : _formatPreview(text);
      case AssistantTaskViewStatus.failed:
        var hint = _nonEmptyTrimmed(latestTurn?.errorMessage) ??
            (latestTurn?.status == ChatTurnStatus.maxIterationsReached
                ? 'max_iterations_reached'
                : null);
        if (hint == null && eventsRepo != null && latestTurn?.id != null) {
          final events = await eventsRepo.listEventsForTurns(
            task.groupId,
            {latestTurn!.id!},
          );
          hint = _extractFailureEventText(task.groupId, events);
        }
        return hint == null ? null : _formatPreview(hint);
      case AssistantTaskViewStatus.interrupted:
        final hint = _nonEmptyTrimmed(latestTurn?.stopReason) ??
            _nonEmptyTrimmed(latestTurn?.errorMessage);
        return hint == null ? null : _formatPreview(hint);
      case AssistantTaskViewStatus.queued:
      case AssistantTaskViewStatus.running:
      case AssistantTaskViewStatus.awaitingUser:
        return null;
    }
  }

  Future<
      ({
        AssistantTaskViewStatus status,
        ChatTurn? latestTurn,
        List<int> turnIds,
      })> _resolveTaskState(AssistantTask task) async {
    final active = _runs.mainTurnForGroup(task.groupId);
    switch (task.requestState) {
      case AssistantTaskRequestState.queued:
        return (
          status: active?.phase == AgentRunPhase.suspended
              ? AssistantTaskViewStatus.awaitingUser
              : AssistantTaskViewStatus.queued,
          latestTurn: null,
          turnIds: const <int>[],
        );
      case AssistantTaskRequestState.interrupted:
        return (
          status: AssistantTaskViewStatus.interrupted,
          latestTurn: null,
          turnIds: const <int>[],
        );
      case AssistantTaskRequestState.dispatched:
        final latest = await _resolveLatestTurn(task);
        if (latest == null) {
          return (
            status: AssistantTaskViewStatus.interrupted,
            latestTurn: null,
            turnIds: const <int>[],
          );
        }
        final status =
            latest.turn.stopReason == ChatTurn.compactionContinuationReason
                ? AssistantTaskViewStatus.running
                : switch (latest.turn.status) {
                    ChatTurnStatus.running => AssistantTaskViewStatus.running,
                    ChatTurnStatus.awaitingToolConfirmation ||
                    ChatTurnStatus.awaitingUserInteraction =>
                      AssistantTaskViewStatus.awaitingUser,
                    ChatTurnStatus.completed =>
                      AssistantTaskViewStatus.completed,
                    ChatTurnStatus.failed ||
                    ChatTurnStatus.maxIterationsReached =>
                      AssistantTaskViewStatus.failed,
                    ChatTurnStatus.cancelled =>
                      AssistantTaskViewStatus.interrupted,
                  };
        return (status: status, latestTurn: latest.turn, turnIds: latest.ids);
    }
  }

  Future<({ChatTurn turn, List<int> ids})?> _resolveLatestTurn(
    AssistantTask task,
  ) async {
    final rootId = task.latestTurnId;
    if (rootId == null) return null;
    final root = await _turns.getTurn(rootId);
    if (root == null || root.groupId != task.groupId) return null;
    ChatTurn turn = root;
    var ids = <int>[rootId];
    if (turn.stopReason == ChatTurn.compactionContinuationReason) {
      final candidates = await _turns.getTurnsByGroup(task.groupId);
      for (final candidate in candidates.reversed) {
        final candidateId = candidate.id;
        if (candidateId == null || candidateId <= rootId) continue;
        final chain = (await _turns.taskTurnIds(candidate)).toList(
          growable: false,
        );
        if (chain.contains(rootId)) {
          turn = candidate;
          ids = chain;
          break;
        }
      }
    }
    return (turn: turn, ids: ids);
  }

  static String? _extractCompletedText(
    int groupId,
    ChatTurn? latestTurn,
    List<ChatEvent> events,
  ) {
    final direct = _nonEmptyTrimmed(latestTurn?.finalResponseText);
    if (direct != null) return direct;
    final latestTurnId = latestTurn?.id;
    for (final event in events.reversed) {
      if (event.groupId != groupId ||
          event.eventType != ChatEventType.finalAnswer ||
          event.role != MessageRole.assistant ||
          event.isFailedAnswer) {
        continue;
      }
      if (latestTurnId != null && event.turnId != latestTurnId) continue;
      final content = _nonEmptyTrimmed(event.content);
      if (content != null) return content;
    }
    for (final event in events.reversed) {
      if (event.groupId != groupId ||
          event.eventType != ChatEventType.finalAnswer ||
          event.role != MessageRole.assistant ||
          event.isFailedAnswer) {
        continue;
      }
      final content = _nonEmptyTrimmed(event.content);
      if (content != null) return content;
    }
    return null;
  }

  static String? _extractErrorReason(
    AssistantTask task,
    AssistantTaskViewStatus status,
    ChatTurn? latestTurn,
    List<ChatEvent> events,
  ) {
    switch (status) {
      case AssistantTaskViewStatus.failed:
        return _nonEmptyTrimmed(latestTurn?.errorMessage) ??
            (latestTurn?.status == ChatTurnStatus.maxIterationsReached
                ? 'max_iterations_reached'
                : null) ??
            _extractFailureEventText(task.groupId, events) ??
            'task_failed';
      case AssistantTaskViewStatus.interrupted:
        if (task.requestState == AssistantTaskRequestState.interrupted) {
          return 'handoff_interrupted';
        }
        return _nonEmptyTrimmed(latestTurn?.stopReason) ??
            _nonEmptyTrimmed(latestTurn?.errorMessage) ??
            'task_interrupted';
      case AssistantTaskViewStatus.queued:
      case AssistantTaskViewStatus.running:
      case AssistantTaskViewStatus.awaitingUser:
      case AssistantTaskViewStatus.completed:
        return null;
    }
  }

  static String? _extractFailureEventText(int groupId, List<ChatEvent> events) {
    for (final event in events.reversed) {
      if (event.groupId != groupId) continue;
      if (event.isFailedAnswer) {
        final content = _nonEmptyTrimmed(event.content);
        if (content != null) return content;
      }
      if (event.eventType == ChatEventType.error) {
        final content = _nonEmptyTrimmed(event.content);
        if (content != null) return content;
      }
    }
    return null;
  }

  static List<String> _extractSourceTitles(
    int groupId,
    List<ChatEvent> events,
  ) {
    if (events.isEmpty) return const [];
    final titles = <String>[];
    final seen = <String>{};
    for (final event in events) {
      if (event.groupId != groupId ||
          event.eventType != ChatEventType.toolResult) {
        continue;
      }
      final payload = event.payloadJson;
      if (payload == null ||
          payload['status'] != ToolExecutionStatus.success.name) {
        continue;
      }
      final data = payload['data'];
      if (data is! Map) continue;
      final toolName = payload['toolName'];
      String? rawTitle;
      if (toolName == 'create_application' ||
          toolName == 'create_visualization') {
        rawTitle = _nonEmptyTrimmed(data['title']) ??
            _nonEmptyTrimmed(data['artifactId']);
      } else if (toolName == 'fetch_webpage') {
        rawTitle = _nonEmptyTrimmed(data['title']);
        if (rawTitle == null) {
          final rawUrl = _nonEmptyTrimmed(data['finalUrl']) ??
              _nonEmptyTrimmed(data['url']);
          final uri = rawUrl == null ? null : Uri.tryParse(rawUrl);
          if (uri != null && uri.host.isNotEmpty) {
            rawTitle = uri.host;
          }
        }
      }
      if (rawTitle == null) continue;
      final clean = _collapseWhitespace(rawTitle);
      if (clean.isEmpty) continue;
      final bounded = _boundRunes(clean, _maxSourceTitleRunes).text;
      if (seen.add(bounded)) {
        titles.add(bounded);
        if (titles.length >= _maxSourceCount) break;
      }
    }
    return List<String>.unmodifiable(titles);
  }

  static String? _nonEmptyTrimmed(Object? value) {
    if (value is! String) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  static String _collapseWhitespace(String value) =>
      value.replaceAll(RegExp(r'\s+'), ' ').trim();

  static String _formatPreview(String raw) {
    final singleLine = _collapseWhitespace(raw);
    final runes = singleLine.runes.take(maxPreviewRunes + 1).toList(
          growable: false,
        );
    if (runes.length <= maxPreviewRunes) return singleLine;
    return '${String.fromCharCodes(runes.take(maxPreviewRunes - 1))}…';
  }

  static ({String text, bool truncated}) _boundRunes(String raw, int limit) {
    final trimmed = raw.trim();
    final runes = trimmed.runes.take(limit + 1).toList(growable: false);
    if (runes.length <= limit) {
      return (text: trimmed, truncated: false);
    }
    return (
      text: String.fromCharCodes(runes.take(limit)),
      truncated: true,
    );
  }
}
