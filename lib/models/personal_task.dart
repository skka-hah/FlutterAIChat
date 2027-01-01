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

/// Repetition cadence for a scheduled personal task.
enum PersonalTaskRecurrence {
  once('once', '单次'),
  daily('daily', '每天'),
  weekdays('weekdays', '工作日'),
  weekly('weekly', '每周');

  const PersonalTaskRecurrence(this.wireValue, this.label);

  /// Stable wire/storage identifier.
  final String wireValue;

  /// Concise localized label for UI display.
  final String label;

  /// Whether this task repeats after completing, failing, or expiring.
  bool get isRecurring => this != PersonalTaskRecurrence.once;

  /// Parses an explicit recurrence wire value; returns `null` if invalid.
  static PersonalTaskRecurrence? tryParse(Object? raw) {
    if (raw is! String) return null;
    final normalized = raw.trim().toLowerCase();
    for (final value in values) {
      if (value.wireValue == normalized) return value;
    }
    return null;
  }

  /// Parses a persisted recurrence value, falling back to [once].
  static PersonalTaskRecurrence fromStorage(Object? raw) =>
      tryParse(raw) ?? PersonalTaskRecurrence.once;

  /// Computes the next future local occurrence strictly after both
  /// [previousRunAt] and [now], preserving local wall-clock time-of-day from
  /// [previousRunAt] and skipping any missed past windows so offline devices
  /// never fire a catch-up storm.
  ///
  /// Returns `null` for [PersonalTaskRecurrence.once].
  DateTime? nextRunAt(DateTime previousRunAt, DateTime now) {
    if (this == PersonalTaskRecurrence.once) return null;
    final anchor = previousRunAt.toLocal();
    final floor = now.isAfter(previousRunAt) ? now : previousRunAt;
    final floorLocal = floor.toLocal();

    DateTime atLocalDayOffset(int dayOffset) => DateTime(
          floorLocal.year,
          floorLocal.month,
          floorLocal.day + dayOffset,
          anchor.hour,
          anchor.minute,
          anchor.second,
          anchor.millisecond,
          anchor.microsecond,
        );

    switch (this) {
      case PersonalTaskRecurrence.once:
        return null;
      case PersonalTaskRecurrence.daily:
        var candidate = atLocalDayOffset(0);
        if (!candidate.isAfter(floor)) {
          candidate = atLocalDayOffset(1);
        }
        return candidate;
      case PersonalTaskRecurrence.weekdays:
        var dayOffset = 0;
        var candidate = atLocalDayOffset(dayOffset);
        if (!candidate.isAfter(floor)) {
          dayOffset = 1;
          candidate = atLocalDayOffset(dayOffset);
        }
        while (candidate.weekday == DateTime.saturday ||
            candidate.weekday == DateTime.sunday) {
          dayOffset++;
          candidate = atLocalDayOffset(dayOffset);
        }
        return candidate;
      case PersonalTaskRecurrence.weekly:
        final targetWeekday = anchor.weekday;
        var dayOffset = (targetWeekday - floorLocal.weekday + 7) % 7;
        var candidate = atLocalDayOffset(dayOffset);
        if (!candidate.isAfter(floor)) {
          candidate = atLocalDayOffset(dayOffset + 7);
        }
        return candidate;
    }
  }
}

/// The values to save as a new revision of a personal task.
class PersonalTaskEdit {
  const PersonalTaskEdit({
    required this.title,
    required this.prompt,
    required this.runAt,
    this.recurrence,
  });

  /// The edited task name.
  final String title;

  /// The complete standalone task body, including its whitespace.
  final String prompt;

  /// The earliest instant when the task may run.
  final DateTime runAt;

  /// Optional updated repetition cadence; `null` keeps the existing cadence.
  final PersonalTaskRecurrence? recurrence;
}

/// Lifecycle of a scheduled Personal Agent execution.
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
    this.recurrence = PersonalTaskRecurrence.once,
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

  /// Repetition cadence for this scheduled task.
  final PersonalTaskRecurrence recurrence;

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

  /// Whether the previous recurring execution missed its scheduling window.
  bool get missedLastWindow => failureCode == 'window_missed';

  /// Whether the user can explicitly trigger a one-time catch-up run now.
  bool get canCatchUpNow =>
      status == PersonalTaskStatus.expired ||
      status == PersonalTaskStatus.failed ||
      (status == PersonalTaskStatus.planned &&
          recurrence.isRecurring &&
          failureCode != null);

  /// A task can be changed only while no execution has claimed it.
  bool get canEdit =>
      status == PersonalTaskStatus.planned ||
      status == PersonalTaskStatus.expired;
}
