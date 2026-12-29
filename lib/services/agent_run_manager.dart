import 'dart:async';
import 'dart:collection';
import 'dart:math';

import '../utils/diagnostics/diagnostic_event.dart';
import '../utils/logger.dart';

/// In-process phase of a single execution attempt.
enum AgentRunPhase {
  queued,
  running,
  waitingForChildren,
  cancelling,
  suspended,
  finished,
}

/// A suspension keeps the main turn reserved while releasing its execution slot.
enum AgentRunOutcome { completed, suspended, cancelled }

/// Executes one attempt and returns after its event processing has settled.
typedef AgentRunExecutor = Future<AgentRunOutcome> Function(AgentRun run);

/// Cancellation for a single planner request. A steer can abandon an
/// unfinished response without releasing this group's run or stopping tools.
class PlannerRequest {
  PlannerRequest._();

  final _cancellation = Completer<void>();
  bool _streamFinished = false;

  /// Completes on either an explicit stop or a steer before the stream ends.
  Future<void> get cancellationRequested => _cancellation.future;
  bool get isCancellationRequested => _cancellation.isCompleted;

  /// Once the provider has finished, preserve the complete decision and let
  /// the harness handle a late steer at its normal transcript boundary.
  void finishStream() => _streamFinished = true;

  /// Called only for new current-turn input while this request is active.
  void interrupt() {
    if (!_streamFinished) _cancel();
  }

  void _cancel() {
    if (!isCancellationRequested) _cancellation.complete();
  }
}

/// Identity and cooperative cancellation signal for one execution attempt.
class AgentRun {
  final int runId;
  final int groupId;
  final bool _detached;
  final AgentRun? _diagnosticParent;
  final _elapsed = Stopwatch()..start();
  AgentRunExecutor? _executor;
  AgentRun? _previousSuspension;
  final _completion = Completer<AgentRunOutcome>();
  final _cancellation = Completer<void>();
  final _children = <AgentRun>{};
  Completer<void>? _reacquire;
  PlannerRequest? _plannerRequest;
  int? _turnId;
  AgentRunPhase _phase = AgentRunPhase.queued;

  AgentRun._(this.runId, this.groupId, this._turnId, this._executor,
      {bool detached = false, AgentRun? diagnosticParent})
      : _diagnosticParent = diagnosticParent,
        _detached = detached;

  T _inScope<T>(T Function() body) {
    final owner = _diagnosticParent ?? this;
    return DiagnosticScope.attempt(
        owner.groupId, runId, () => owner.turnId, body);
  }

  void _trace(String event, {bool failed = false}) {
    _inScope(() => Logger.trace('AgentRunManager', event,
            level: failed ? LogLevel.error : LogLevel.info,
            data: {
              'groupId': _diagnosticParent?.groupId ?? groupId,
              'turnId': _diagnosticParent?.turnId ?? turnId,
              'runId': runId,
              'elapsedMs': _elapsed.elapsedMilliseconds,
            }));
  }

  /// Persisted turn identity, assigned after a fresh request creates its turn.
  int? get turnId => _turnId;
  AgentRunPhase get phase => _phase;

  /// Resolves when the execution settles, or throws if the executor fails.
  Future<AgentRunOutcome> get done => _completion.future;

  /// Completes only when this attempt receives a cancellation request.
  Future<void> get cancellationRequested => _cancellation.future;
  bool get isCancellationRequested => _cancellation.isCompleted;

  /// The request in progress, if this execution is currently planning.
  PlannerRequest? get plannerRequest => _plannerRequest;

  /// Each planner round gets a fresh, independently cancellable stream.
  PlannerRequest beginPlannerRequest() {
    if (_plannerRequest != null || _phase != AgentRunPhase.running) {
      throw StateError('Cannot begin another planner request for run $runId');
    }
    return _plannerRequest = PlannerRequest._();
  }

  /// Detach before persisting a decision or executing any tools.
  void endPlannerRequest() => _plannerRequest = null;

  /// Binds the persisted turn created by this attempt. Cancellation can arrive
  /// while that write is in flight, so the executor can still bind it for cleanup.
  void bindTurn(int turnId) {
    if (_turnId != null ||
        (_phase != AgentRunPhase.running &&
            _phase != AgentRunPhase.cancelling)) {
      throw StateError('Cannot bind turn $turnId to run $runId in $_phase');
    }
    _turnId = turnId;
  }

  /// Moves the execution to the continuation created by context compaction.
  void bindContinuation({required int previousTurnId, required int turnId}) {
    if (_turnId != previousTurnId ||
        (_phase != AgentRunPhase.running &&
            _phase != AgentRunPhase.cancelling)) {
      throw StateError('Cannot replace turn $previousTurnId for run $runId');
    }
    _turnId = turnId;
  }
}

/// Reserves main turns by group and schedules their execution in FIFO order.
class AgentRunManager {
  AgentRunManager({this.maxConcurrentRuns = 2}) {
    if (maxConcurrentRuns < 1) {
      throw ArgumentError.value(
          maxConcurrentRuns, 'maxConcurrentRuns', 'Must be positive');
    }
  }

  final int maxConcurrentRuns;
  final _runs = <int, AgentRun>{};
  final _mainTurns = <int, AgentRun>{};
  final _ready = Queue<AgentRun>();
  final _slotOwners = <AgentRun>{};
  int _nextRunId = 0;
  // -1 is reserved for the unsent chat draft. Persisted groups are positive.
  int _nextDetachedGroupId = -1;

  /// Returns the reserved main turn, including waits for children or interaction.
  AgentRun? mainTurnForGroup(int groupId) => _mainTurns[groupId];

  /// Reserves a persisted checkpoint after application startup.
  void restoreSuspendedTurn({required int groupId, required int turnId}) {
    _mainTurns.putIfAbsent(groupId, () {
      final run = AgentRun._(++_nextRunId, groupId, turnId, null);
      run._phase = AgentRunPhase.suspended;
      run._completion.complete(AgentRunOutcome.suspended);
      return run;
    });
  }

  /// Reserves the group synchronously. An occupied group returns null so the
  /// caller can dispatch the input to the existing turn's Steer/Queue flow.
  AgentRun? start({required int groupId, required AgentRunExecutor execute}) {
    if (_mainTurns.containsKey(groupId)) {
      return null;
    }
    return _enqueue(groupId, null, execute);
  }

  /// Schedules an in-process task on the same execution quota as chat turns.
  /// Detached runs have no saved chat owner and cannot suspend for interaction.
  AgentRun startDetached({required AgentRunExecutor execute}) {
    return _enqueue(--_nextDetachedGroupId, null, execute, detached: true);
  }

  /// Runs one batch of detached children while the main turn keeps its reservation.
  /// The parent executor must await this at a boundary between planner requests.
  /// The optional [timeLimit] includes queued time. On expiry, unstarted work
  /// is discarded and admitted children are cancelled and allowed to settle.
  /// Unless stopped, the parent rejoins the FIFO queue before continuing.
  Future<void> runChildren({
    required AgentRun parent,
    required List<AgentRunExecutor> children,
    required int maxConcurrentChildren,
    Duration? timeLimit,
  }) async {
    if (maxConcurrentChildren < 1) {
      throw ArgumentError.value(
          maxConcurrentChildren, 'maxConcurrentChildren', 'Must be positive');
    }
    if (!identical(_mainTurns[parent.groupId], parent) ||
        parent.phase != AgentRunPhase.running ||
        parent.plannerRequest != null) {
      throw StateError('Run ${parent.runId} cannot delegate at this boundary');
    }
    if (children.isEmpty || (timeLimit != null && timeLimit <= Duration.zero)) {
      return;
    }

    final pending = Queue<AgentRunExecutor>.of(children);
    final workerCount =
        min(pending.length, min(maxConcurrentChildren, maxConcurrentRuns));
    parent._phase = AgentRunPhase.waitingForChildren;
    _releaseSlot(parent);
    var expired = false;
    final deadline = timeLimit == null
        ? null
        : Timer(timeLimit, () {
            expired = true;
            _cancelChildren(parent);
          });
    (Object, StackTrace)? failure;

    Future<void> runNextChildren() async {
      while (
          !expired && !parent.isCancellationRequested && pending.isNotEmpty) {
        final child = _enqueue(
            --_nextDetachedGroupId, null, pending.removeFirst(),
            detached: true, diagnosticParent: parent);
        parent._children.add(child);
        try {
          await child.done;
        } catch (error, stackTrace) {
          if (!expired && !parent.isCancellationRequested) {
            failure ??= (error, stackTrace);
          }
        } finally {
          parent._children.remove(child);
        }
      }
    }

    try {
      await Future.wait(List.generate(workerCount, (_) => runNextChildren()));
    } finally {
      deadline?.cancel();
    }
    if (!parent.isCancellationRequested) {
      final reacquire = Completer<void>();
      parent._reacquire = reacquire;
      _ready.addLast(parent);
      scheduleMicrotask(_drain);
      await reacquire.future;
    }
    if (failure case (final error, final stackTrace)
        when !parent.isCancellationRequested) {
      Error.throwWithStackTrace(error, stackTrace);
    }
  }

  /// Schedules a new attempt for the matching suspended turn.
  /// The caller validates the persisted interaction before calling this method.
  AgentRun? resume({
    required int groupId,
    required int turnId,
    required AgentRunExecutor execute,
  }) {
    final previous = _mainTurns[groupId];
    if (previous != null &&
        (previous.phase != AgentRunPhase.suspended ||
            previous.turnId != turnId)) {
      return null;
    }
    return _enqueue(groupId, turnId, execute).._previousSuspension = previous;
  }

  /// Releases a suspended reservation after the caller persists a terminal turn.
  bool releaseSuspendedTurn({required int groupId, required int turnId}) {
    final run = _mainTurns[groupId];
    if (run?.phase != AgentRunPhase.suspended || run?.turnId != turnId) {
      return false;
    }
    _mainTurns.remove(groupId);
    return true;
  }

  /// Cancels by attempt ID. Running attempts keep their slot until cleanup
  /// settles. A waiting parent cancels its children and skips reacquiring a
  /// slot. Cancelling a queued resume restores the suspended reservation.
  bool cancel(int runId) {
    final run = _runs[runId];
    if (run == null || run.isCancellationRequested) {
      return false;
    }

    run._cancellation.complete();
    run.plannerRequest?._cancel();
    _cancelChildren(run);
    final wasReady = _ready.remove(run);
    if (wasReady && run._executor != null) {
      final previous = run._previousSuspension;
      run._previousSuspension = null;
      run._executor = null;
      _finish(run, AgentRunOutcome.cancelled);
      run._trace('run.cancelled');
      // A queued resume has not consumed the persisted checkpoint yet.
      if (previous != null) {
        _mainTurns[run.groupId] = previous;
      }
      run._completion.complete(AgentRunOutcome.cancelled);
    } else {
      run._phase = AgentRunPhase.cancelling;
      if (wasReady) {
        run._reacquire!.complete();
        run._reacquire = null;
      }
    }
    return true;
  }

  void _cancelChildren(AgentRun parent) {
    for (final child in parent._children) {
      cancel(child.runId);
    }
  }

  AgentRun _enqueue(int groupId, int? turnId, AgentRunExecutor execute,
      {bool detached = false, AgentRun? diagnosticParent}) {
    final run = AgentRun._(++_nextRunId, groupId, turnId, execute,
        detached: detached, diagnosticParent: diagnosticParent);
    _runs[run.runId] = run;
    if (!detached) _mainTurns[groupId] = run;
    _ready.addLast(run);
    run._trace('run.queued');
    scheduleMicrotask(_drain);
    return run;
  }

  void _drain() {
    while (_slotOwners.length < maxConcurrentRuns && _ready.isNotEmpty) {
      final run = _ready.removeFirst();
      run._phase = AgentRunPhase.running;
      _slotOwners.add(run);
      final reacquire = run._reacquire;
      if (reacquire != null) {
        run._reacquire = null;
        reacquire.complete();
        continue;
      }
      run._previousSuspension = null;
      final execute = run._executor!;
      run._executor = null;
      unawaited(_execute(run, execute));
    }
  }

  Future<void> _execute(AgentRun run, AgentRunExecutor execute) async {
    try {
      run._trace('run.started');
      final result = await run._inScope(() => execute(run));
      final outcome =
          run.isCancellationRequested ? AgentRunOutcome.cancelled : result;
      if (outcome == AgentRunOutcome.suspended &&
          (run.turnId == null || run._detached)) {
        throw StateError('Run ${run.runId} suspended without a persisted turn');
      }
      _finish(run, outcome);
      run._trace('run.${outcome.name}');
      run._completion.complete(outcome);
    } catch (error, stackTrace) {
      _finish(run, AgentRunOutcome.completed);
      run._trace('run.failed', failed: true);
      run._completion.completeError(error, stackTrace);
    } finally {
      _releaseSlot(run);
    }
  }

  void _releaseSlot(AgentRun run) {
    if (_slotOwners.remove(run)) scheduleMicrotask(_drain);
  }

  void _finish(AgentRun run, AgentRunOutcome outcome) {
    _runs.remove(run.runId);
    if (outcome == AgentRunOutcome.suspended) {
      run._phase = AgentRunPhase.suspended;
    } else {
      run._phase = AgentRunPhase.finished;
      if (!run._detached) _mainTurns.remove(run.groupId);
    }
  }
}
