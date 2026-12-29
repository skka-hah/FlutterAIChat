import 'session/turn_model_binding.dart';

/// Lifecycle of a one-time Personal Agent execution.
enum PersonalTaskStatus {
  planned,
  running,
  completed,
  failed,
  cancelled,
  expired
}

/// The request and execution window explicitly approved for a scheduled task.
class PersonalTask {
  const PersonalTask({
    required this.id,
    required this.revision,
    required this.title,
    required this.prompt,
    required this.model,
    required this.runAt,
    required this.expiresAt,
    required this.status,
    this.enqueuedAt,
    this.resultGroupId,
    this.failureCode,
  });

  /// Stable task ID used by the scheduler and task list.
  final int id;

  /// Version of the immutable execution plan attached to a wakeup.
  final int revision;

  /// Approved label displayed in the task list and result conversation.
  final String title;

  /// Approved user request sent when the execution window opens.
  final String prompt;

  /// The approved model identity and protocol, without provider credentials.
  final TurnModelBinding model;

  /// First instant at which an execution can claim this task.
  final DateTime runAt;

  /// First instant at which an unclaimed task has expired.
  final DateTime expiresAt;

  /// Current execution state.
  final PersonalTaskStatus status;

  /// When the scheduler first acknowledged this plan revision.
  final DateTime? enqueuedAt;

  /// The saved local conversation, if it still exists.
  final int? resultGroupId;

  /// Bounded failure identifier suitable for mapping to a user-facing message.
  final String? failureCode;
}
