import 'package:flutter/foundation.dart';

import '../models/chat/send_message_request.dart';
import '../models/session/session_runtime_config.dart';

/// Configuration captured when a follow-up is submitted.
typedef FollowUpRuntime = ({SessionRuntimeConfig? runtime, String? prompt});

/// Runtime delivery evidence. A claimed request cannot be withdrawn or replayed.
enum FollowUpStage {
  waiting,
  queued,
  adding,
  sending,
  included,
  sent,
  cancelled,
  failed,
  recovered,
}

/// One submission, including the acknowledgement shown by its own composer.
class PendingFollowUpRequest {
  PendingFollowUpRequest._(
      this.groupId, SendMessageRequest request, this.runtime,
      {this.isPrimary = false})
      : _request = request,
        _stage = request.dispatchMode == SendMessageDispatchMode.steer
            ? FollowUpStage.waiting
            : FollowUpStage.queued;

  /// Null only until a new conversation is saved.
  final int? groupId;

  /// A new turn's initial input, before the scheduler can start it.
  final bool isPrimary;

  SendMessageRequest _request;

  /// Original content, including attachments and the latest delivery choice.
  SendMessageRequest get request => _request;

  /// Model and prompt to use if this becomes a new turn.
  final FollowUpRuntime? runtime;

  FollowUpStage _stage;

  /// Changes only through the owning queue.
  FollowUpStage get stage => _stage;

  /// Withdrawals must happen before the planner or send coordinator claims it.
  bool get canWithdraw =>
      stage == FollowUpStage.waiting || stage == FollowUpStage.queued;

  /// Only pending next-turn input can be redirected to this turn.
  bool get canPromote =>
      stage == FollowUpStage.queued && request.assistantRequestId == null;
}

/// In-memory pending input and receipts. Only the owning execution writes
/// accepted requests to the transcript, never the composer or this queue.
class FollowUpDispatchQueue extends ChangeNotifier {
  final _entries = <PendingFollowUpRequest>[];

  /// Ordered entries for one conversation, including undismissed receipts.
  List<PendingFollowUpRequest> entriesForGroup(int? groupId) => _entries
      .where((entry) => entry.groupId == groupId)
      .toList(growable: false);

  /// Whether there is any input still waiting to be claimed.
  bool get isEmpty => !_entries.any((entry) => entry.canWithdraw);

  /// Number still waiting for a planner boundary or a new turn.
  int pendingCountForGroup(int? groupId) =>
      entriesForGroup(groupId).where((entry) => entry.canWithdraw).length;

  /// Inspect current-turn input without claiming it or affecting queued turns.
  bool hasWaitingSteer(int groupId) => _entries.any((entry) =>
      entry.groupId == groupId && entry.stage == FollowUpStage.waiting);

  /// Retain the exact submission until its owning turn claims or cancels it.
  void enqueue({
    required int? groupId,
    required SendMessageRequest request,
    FollowUpRuntime? runtime,
  }) {
    _entries.add(PendingFollowUpRequest._(groupId, request, runtime));
    notifyListeners();
  }

  /// Preserve the initial submission while its run waits for an execution slot.
  PendingFollowUpRequest trackPrimarySend(
      int? groupId, SendMessageRequest request) {
    final entry =
        PendingFollowUpRequest._(groupId, request, null, isPrimary: true)
          .._stage = FollowUpStage.sending;
    _entries.add(entry);
    notifyListeners();
    return entry;
  }

  /// Hand off all draft inputs in a single destination checkpoint. Only live
  /// additions may be claimed. Recovered and withdrawn inputs stay inert.
  PendingFollowUpRequest promoteDraft({
    required int groupId,
    required FollowUpDispatchQueue destination,
    required PendingFollowUpRequest primary,
  }) {
    late final PendingFollowUpRequest promoted;
    for (final entry in entriesForGroup(null)) {
      final binding = entry.runtime;
      final copy = PendingFollowUpRequest._(
        groupId,
        entry.request,
        binding == null
            ? null
            : (
                runtime: binding.runtime?.copyWith(groupId: groupId),
                prompt: binding.prompt,
              ),
        isPrimary: entry.isPrimary,
      ).._stage = entry.stage;
      if (identical(entry, primary)) promoted = copy;
      destination._entries.add(copy);
    }
    destination.notifyListeners();
    _entries.removeWhere((entry) => entry.groupId == null);
    notifyListeners();
    return promoted;
  }

  /// Restored input is editable only. Never claim or submit it automatically.
  void recover(int? groupId, SendMessageRequest request,
      {bool isPrimary = false}) {
    _entries.add(
        PendingFollowUpRequest._(groupId, request, null, isPrimary: isPrimary)
          .._stage = FollowUpStage.recovered);
    notifyListeners();
  }

  /// Cancel a specific pending input without stopping the active answer.
  void withdraw(PendingFollowUpRequest entry) {
    if (!entry.canWithdraw || !_entries.contains(entry)) return;
    entry._stage = FollowUpStage.cancelled;
    notifyListeners();
  }

  /// Redirect one unclaimed item in place. Keep its identity for withdrawal,
  /// its place in the queue, and its captured settings for a late delivery.
  bool promote(PendingFollowUpRequest entry) {
    if (!entry.canPromote || !_entries.contains(entry)) return false;
    final request = entry.request;
    entry._request = SendMessageRequest(
      text: request.text,
      attachments: request.attachments,
      allowUnsupportedImageInputAttempt:
          request.allowUnsupportedImageInputAttempt,
      dispatchMode: SendMessageDispatchMode.steer,
      additionalStartMessages: request.additionalStartMessages,
    );
    entry._stage = FollowUpStage.waiting;
    notifyListeners();
    return true;
  }

  /// Drop a receipt without touching input that is still being delivered.
  void dismiss(PendingFollowUpRequest entry) {
    if (entry.canWithdraw ||
        entry.stage == FollowUpStage.adding ||
        entry.stage == FollowUpStage.sending) {
      return;
    }
    if (_entries.remove(entry)) notifyListeners();
  }

  /// Claim all current-turn additions once at the next planner boundary.
  List<PendingFollowUpRequest> takeSteerForPlanner(int groupId) {
    final batch = entriesForGroup(groupId)
        .where((entry) => entry.stage == FollowUpStage.waiting)
        .toList(growable: false);
    _setStage(batch, FollowUpStage.adding);
    return batch;
  }

  /// Mark delivery only after a transcript append or the next turn starts.
  void acknowledge(Iterable<PendingFollowUpRequest> batch) {
    if (batch.isEmpty) return;
    for (final entry in batch) {
      entry._stage = switch (entry.stage) {
        FollowUpStage.adding => FollowUpStage.included,
        FollowUpStage.sending => FollowUpStage.sent,
        _ => entry.stage,
      };
    }
    _entries.removeWhere(
        (entry) => entry.isPrimary && entry.stage == FollowUpStage.sent);
    notifyListeners();
  }

  /// Only unacknowledged claims can fail. Already written input stays accepted.
  void reject(Iterable<PendingFollowUpRequest> batch,
      {bool cancelled = false}) {
    _setStage(
      batch.where((entry) =>
          entry.stage == FollowUpStage.adding ||
          entry.stage == FollowUpStage.sending),
      cancelled ? FollowUpStage.cancelled : FollowUpStage.failed,
    );
  }

  /// Abandon unsent input when its owning session cannot continue.
  void endPending(int? groupId, {required bool cancelled}) {
    _setStage(entriesForGroup(groupId).where((entry) => entry.canWithdraw),
        cancelled ? FollowUpStage.cancelled : FollowUpStage.failed);
  }

  /// Freeze all late steers as next-turn inputs, even across model changes.
  /// Batch only adjacent requests submitted with the same configuration.
  List<PendingFollowUpRequest> takeNextTurn(int groupId) {
    final pending = entriesForGroup(groupId)
        .where((entry) => entry.canWithdraw)
        .toList(growable: false);
    for (final entry in pending) {
      entry._stage = FollowUpStage.queued;
    }
    final batch = pending
        .takeWhile((entry) => entry.runtime == pending.first.runtime)
        .toList(growable: false);
    _setStage(batch, FollowUpStage.sending);
    return batch;
  }

  void _setStage(Iterable<PendingFollowUpRequest> batch, FollowUpStage stage) {
    var changed = false;
    for (final entry in batch) {
      entry._stage = stage;
      changed = true;
    }
    if (changed) notifyListeners();
  }
}
