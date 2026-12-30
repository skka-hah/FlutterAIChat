import 'session/turn_model_binding.dart';

/// Actionable errors from editing a scheduled task.
enum PersonalTaskEditFailure implements Exception {
  invalidTitle('请输入 1–120 个字的任务名称。'),
  invalidPrompt('请输入最多 8000 字的任务内容。'),
  invalidTime('请选择未来的执行时间。'),
  expired('原执行窗口已结束，请选择未来的执行时间。'),
  stale('任务或对话已变更，请重新打开任务。');

  const PersonalTaskEditFailure(this.message);

  /// A local message suitable for display in the editor.
  final String message;
}

/// The values to save as a new revision of a personal task.
class PersonalTaskEdit {
  const PersonalTaskEdit({
    required this.title,
    required this.prompt,
    required this.runAt,
  });

  /// The edited task name.
  final String title;

  /// The complete standalone task body, including its whitespace.
  final String prompt;

  /// The earliest instant when the task may run.
  final DateTime runAt;
}

/// Lifecycle of a one-time Personal Agent execution.
enum PersonalTaskStatus {
  planned,
  running,
  completed,
  failed,
  cancelled,
  expired
}

/// The saved request and execution window for a scheduled task.
class PersonalTask {
  const PersonalTask({
    required this.id,
    required this.revision,
    required this.title,
    required this.prompt,
    this.model,
    required this.runAt,
    required this.expiresAt,
    required this.status,
    this.enqueuedAt,
    this.resultGroupId,
    this.resultTurnId,
    this.originGroupId,
    this.fromChat = false,
    this.failureCode,
  });

  /// Stable task ID used by the scheduler and task list.
  final int id;

  /// Version of the immutable execution plan attached to a wakeup.
  final int revision;

  /// Label displayed in the task list and result conversation.
  final String title;

  /// User request sent when the execution window opens.
  final String prompt;

  /// The legacy model identity for an independently scheduled task.
  final TurnModelBinding? model;

  /// First instant at which an execution can claim this task.
  final DateTime runAt;

  /// First instant at which an unclaimed task has expired.
  final DateTime expiresAt;

  /// Current execution state.
  final PersonalTaskStatus status;

  /// When the scheduler first acknowledged this plan revision.
  final DateTime? enqueuedAt;

  /// The result conversation for a task scheduled outside chat.
  final int? resultGroupId;

  /// The published task turn, if its conversation still exists.
  final int? resultTurnId;

  /// The local conversation where a task created from chat runs.
  final int? originGroupId;

  /// Whether the task was created from chat, even if the chat was deleted.
  final bool fromChat;

  /// Bounded failure identifier suitable for mapping to a user-facing message.
  final String? failureCode;

  /// A task can be changed only while no execution has claimed it.
  bool get canEdit =>
      status == PersonalTaskStatus.planned ||
      status == PersonalTaskStatus.expired;
}
