import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/personal_task.dart';
import '../../providers/chat_collection_providers.dart';
import '../../services/personal_task_service.dart';
import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import '../settings/settings_activity.dart';
import '../shared/app_choice_group.dart';
import '../shared/app_fields.dart';
import '../shared/app_surface.dart';

/// The saved tool call that owns a chat task.
typedef ChatPersonalTaskOrigin = ({
  int groupId,
  int turnId,
  int stepId,
  int taskId,
});

/// Shows a saved task and edits its current execution plan when still eligible.
class PersonalTaskEditSheet extends ConsumerStatefulWidget {
  const PersonalTaskEditSheet({
    super.key,
    required this.origin,
    required this.service,
    required this.onSaved,
  });

  final ChatPersonalTaskOrigin origin;
  final PersonalTaskService service;
  final VoidCallback onSaved;

  @override
  ConsumerState<PersonalTaskEditSheet> createState() =>
      _PersonalTaskEditSheetState();
}

class _PersonalTaskEditSheetState extends ConsumerState<PersonalTaskEditSheet> {
  late Future<PersonalTask?> _task = _load();
  bool _lostOwner = false;

  bool get _ownsConversation {
    if (!mounted || _lostOwner || ModalRoute.isCurrentOf(context) != true) {
      return false;
    }
    final group = ref.read(currentGroupProvider);
    return group?.isLocal == true && group?.id == widget.origin.groupId;
  }

  Future<PersonalTask?> _load() {
    final origin = widget.origin;
    return widget.service.loadChatTask(
      groupId: origin.groupId,
      taskId: origin.taskId,
      turnId: origin.turnId,
      stepId: origin.stepId,
    );
  }

  Future<void> _save(PersonalTask task, PersonalTaskEdit edit) async {
    if (!_ownsConversation) throw PersonalTaskEditFailure.stale;
    final origin = widget.origin;
    try {
      await widget.service.editChatTask(
        groupId: origin.groupId,
        taskId: origin.taskId,
        turnId: origin.turnId,
        stepId: origin.stepId,
        revision: task.revision,
        edit: edit,
        ownsConversation: () => _ownsConversation,
      );
    } on PersonalTaskEditFailure catch (failure) {
      if (failure == PersonalTaskEditFailure.stale && _ownsConversation) {
        // An execution can claim the plan while its editor is open.
        final latest = await _load();
        if (_ownsConversation && latest?.canEdit != true) {
          setState(() {
            _task = Future.value(latest);
          });
          widget.onSaved();
        }
      }
      rethrow;
    }
    if (!mounted) return;
    widget.onSaved();
    if (_ownsConversation) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final owner = currentGroupProvider
        .select((group) => group?.isLocal == true ? group?.id : null);
    ref.listen(owner, (previous, next) {
      if (next != widget.origin.groupId && !_lostOwner) {
        setState(() => _lostOwner = true);
      }
    });
    final gap = context.appThemeSpec.core.spacing;
    return Padding(
      padding: EdgeInsets.fromLTRB(gap.lg, gap.xs, gap.lg, gap.lg),
      child: _lostOwner || ref.watch(owner) != widget.origin.groupId
          ? const Text('当前对话无法打开这项任务。')
          : FutureBuilder<PersonalTask?>(
              future: _task,
              builder: (context, snapshot) {
                if (snapshot.connectionState != ConnectionState.done) {
                  return const SettingsActivity(label: '正在读取个人任务');
                }
                if (snapshot.hasError) {
                  return TextButton(
                    onPressed: () => setState(() {
                      _task = _load();
                    }),
                    child: const Text('无法读取个人任务，重试'),
                  );
                }
                final task = snapshot.data;
                if (task == null) return const Text('这项任务已不可用。');
                return _TaskForm(
                  key: ValueKey((task.id, task.revision, task.status)),
                  task: task,
                  onSave: (edit) => _save(task, edit),
                );
              },
            ),
    );
  }
}

class _TaskForm extends StatefulWidget {
  const _TaskForm({
    super.key,
    required this.task,
    required this.onSave,
  });

  final PersonalTask task;
  final Future<void> Function(PersonalTaskEdit) onSave;

  @override
  State<_TaskForm> createState() => _TaskFormState();
}

class _TaskFormState extends State<_TaskForm> {
  late final _title = TextEditingController(text: widget.task.title);
  late final _prompt = TextEditingController(text: widget.task.prompt);
  late DateTime _runAt = widget.task.runAt;
  late PersonalTaskRecurrence _recurrence = widget.task.recurrence;
  final _titleFocus = FocusNode();
  final _promptFocus = FocusNode();
  bool _picking = false;
  bool _saving = false;
  String? _error;

  bool get _changed =>
      _title.text.trim() != widget.task.title ||
      _prompt.text != widget.task.prompt ||
      !_runAt.isAtSameMomentAs(widget.task.runAt) ||
      _recurrence != widget.task.recurrence;

  @override
  void dispose() {
    _title.dispose();
    _prompt.dispose();
    _titleFocus.dispose();
    _promptFocus.dispose();
    super.dispose();
  }

  void _update() => setState(() => _error = null);

  Future<T?> _pick<T>(Future<T?> Function() open) async {
    if (_picking || _saving || ModalRoute.isCurrentOf(context) != true) {
      return null;
    }
    final focus = _promptFocus.hasFocus ? _promptFocus : _titleFocus;
    final restore =
        focus.hasFocus && MediaQuery.viewInsetsOf(context).bottom > 0;
    focus.unfocus();
    _picking = true;
    try {
      final choice = await open();
      if (!mounted || ModalRoute.isCurrentOf(context) != true) return null;
      if (restore && choice == null) focus.requestFocus();
      return choice;
    } finally {
      _picking = false;
    }
  }

  Future<void> _chooseDate() async {
    final today = DateUtils.dateOnly(DateTime.now());
    final last = DateTime(9999, 12, 31);
    final local = _runAt.toLocal();
    final initial = DateUtils.dateOnly(local);
    final date = await _pick(() => showDatePicker(
          context: context,
          helpText: '选择执行日期',
          cancelText: '取消',
          confirmText: '确定日期',
          firstDate: today,
          lastDate: last,
          initialDate: initial.isBefore(today)
              ? today
              : initial.isAfter(last)
                  ? last
                  : initial,
        ));
    if (date == null || DateUtils.isSameDay(date, local)) return;
    _setTime(date, TimeOfDay.fromDateTime(local), preserveSeconds: true);
  }

  Future<void> _chooseTime() async {
    final local = _runAt.toLocal();
    final initial = TimeOfDay.fromDateTime(local);
    final time = await _pick(() => showTimePicker(
          context: context,
          helpText: '选择执行时间',
          cancelText: '取消',
          confirmText: '确定时间',
          initialTime: initial,
          initialEntryMode: TimePickerEntryMode.input,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true),
            child: child!,
          ),
        ));
    if (time == null || time == initial) return;
    _setTime(local, time);
  }

  void _setTime(DateTime date, TimeOfDay time, {bool preserveSeconds = false}) {
    final local = _runAt.toLocal();
    final next = DateTime(
      date.year,
      date.month,
      date.day,
      time.hour,
      time.minute,
      preserveSeconds ? local.second : 0,
      preserveSeconds ? local.millisecond : 0,
      preserveSeconds ? local.microsecond : 0,
    );
    if (!DateUtils.isSameDay(next, date) ||
        next.hour != time.hour ||
        next.minute != time.minute) {
      setState(() => _error = '该时间在本机时区不可用，请重新选择。');
      return;
    }
    setState(() {
      _runAt = next.toUtc();
      _error = null;
    });
  }

  Future<void> _save() async {
    if (_saving || _picking || !_changed) return;
    final title = _title.text.trim();
    final prompt = _prompt.text;
    if (title.isEmpty || title.length > PersonalTaskService.maxTitleLength) {
      setState(() =>
          _error = '请输入 1–${PersonalTaskService.maxTitleLength} 个字的任务名称。');
      return;
    }
    if (prompt.trim().isEmpty ||
        prompt.length > PersonalTaskService.maxPromptLength) {
      setState(() =>
          _error = '请输入最多 ${PersonalTaskService.maxPromptLength} 字的任务内容。');
      return;
    }
    final now = DateTime.now();
    final needsFutureTime = !_runAt.isAtSameMomentAs(widget.task.runAt) ||
        !widget.task.expiresAt.isAfter(now) ||
        widget.task.status == PersonalTaskStatus.expired;
    if (needsFutureTime && !_runAt.isAfter(now)) {
      setState(() => _error = '请选择未来的执行时间。');
      return;
    }

    FocusScope.of(context).unfocus();
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.onSave(PersonalTaskEdit(
        title: title,
        prompt: prompt,
        runAt: _runAt,
        recurrence: _recurrence,
      ));
    } on PersonalTaskEditFailure catch (failure) {
      if (mounted) setState(() => _error = failure.message);
    } catch (_) {
      if (mounted) setState(() => _error = '无法保存任务，请重试。');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) =>
      widget.task.canEdit ? _editor(context) : _readOnly(context);

  Widget _readOnly(BuildContext context) {
    final task = widget.task;
    final local = task.runAt.toLocal();
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: context.appThemeSpec.core.spacing.sm,
        children: [
          Text(task.title, style: context.sectionTitle),
          SelectableText(task.prompt,
              style: context.uiType(15).copyWith(height: 1.5)),
          Wrap(
            spacing: context.appThemeSpec.core.spacing.xs,
            runSpacing: context.appThemeSpec.core.spacing.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              AppBadge(
                label: task.recurrence.label,
                tone: task.recurrence.isRecurring
                    ? AppBadgeTone.active
                    : AppBadgeTone.neutral,
              ),
              Text(
                '${personalTaskStatusLabel(task)} · ${personalTaskDayLabel(local)} ${personalTaskClockLabel(local)}',
                style: context.captionStyle,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _editor(BuildContext context) {
    final gap = context.appThemeSpec.core.spacing;
    final local = _runAt.toLocal();
    final date = AppSelectField(
      key: const ValueKey('personal-task-date'),
      label: '日期',
      placeholder: '选择日期',
      valueText: personalTaskDayLabel(local),
      enabled: !_saving,
      onTap: _chooseDate,
    );
    final time = AppSelectField(
      key: const ValueKey('personal-task-time'),
      label: '时间',
      placeholder: '选择时间',
      valueText: personalTaskClockLabel(local),
      enabled: !_saving,
      onTap: _chooseTime,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      spacing: gap.sm,
      children: [
        Flexible(
          child: SingleChildScrollView(
            primary: false,
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              spacing: gap.md,
              children: [
                AppTextArea(
                  inputKey: const ValueKey('personal-task-prompt'),
                  label: '任务内容',
                  controller: _prompt,
                  focusNode: _promptFocus,
                  readOnly: _saving,
                  minLines: 4,
                  maxLines: 7,
                  onChanged: (_) => _update(),
                ),
                AppTextInputField(
                  inputKey: const ValueKey('personal-task-title'),
                  label: '任务名称',
                  hintText: '任务名称',
                  controller: _title,
                  focusNode: _titleFocus,
                  enabled: !_saving,
                  onChanged: (_) => _update(),
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: gap.xs,
                  children: [
                    Text('计划开始 · 本机时间', style: context.captionStyle),
                    LayoutBuilder(builder: (context, constraints) {
                      final scale =
                          MediaQuery.textScalerOf(context).scale(14) / 14;
                      if (constraints.maxWidth >= 300 * scale) {
                        return Row(spacing: gap.sm, children: [
                          Expanded(child: date),
                          Expanded(child: time),
                        ]);
                      }
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: gap.sm,
                        children: [date, time],
                      );
                    }),
                  ],
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: gap.xs,
                  children: [
                    Text('重复频率', style: context.captionStyle),
                    AppChoiceGroup<PersonalTaskRecurrence>(
                      key: const ValueKey('personal-task-recurrence'),
                      value: _recurrence,
                      options: {
                        for (final value in PersonalTaskRecurrence.values)
                          value: value.label,
                      },
                      onChanged: _saving
                          ? null
                          : (value) => setState(() {
                                _recurrence = value;
                                _error = null;
                              }),
                    ),
                  ],
                ),
                if (widget.task.status == PersonalTaskStatus.expired)
                  Text('原执行时间已过期，可重新选择执行时间。', style: context.captionStyle),
              ],
            ),
          ),
        ),
        if (_error case final error?)
          Semantics(
            liveRegion: true,
            child: Text(error,
                style: context.uiType(14,
                    color: context.appThemeSpec.semantic.state.error)),
          ),
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: FilledButton(
            key: const ValueKey('personal-task-save'),
            onPressed: _saving || !_changed ? null : _save,
            child: Text(_saving ? '正在保存' : '保存修改'),
          ),
        ),
      ],
    );
  }
}

/// Formats the date portion of a task in the caller's local time zone.
String personalTaskDayLabel(DateTime date) =>
    '${date.year}-${_twoDigits(date.month)}-${_twoDigits(date.day)}';

/// Formats the clock portion using a 24-hour clock.
String personalTaskClockLabel(DateTime date) {
  final label = '${_twoDigits(date.hour)}:${_twoDigits(date.minute)}';
  return date.second == 0 ? label : '$label:${_twoDigits(date.second)}';
}

String _twoDigits(int value) => value.toString().padLeft(2, '0');

/// The current status of the latest saved execution plan.
String personalTaskStatusLabel(PersonalTask task) => switch (task.status) {
      PersonalTaskStatus.planned => task.enqueuedAt == null ? '待调度' : '已安排',
      PersonalTaskStatus.running => '执行中',
      PersonalTaskStatus.completed => '已完成',
      PersonalTaskStatus.failed => '未完成',
      PersonalTaskStatus.cancelled => '已取消',
      PersonalTaskStatus.expired => '已过期',
    };
