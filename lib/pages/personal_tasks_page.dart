import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../models/personal_task.dart';
import '../services/personal_task_service.dart';
import '../theme/app_control_style.dart';
import '../theme/app_theme_context.dart';
import '../widgets/animations/action_mark.dart';
import '../widgets/shared/app_choice_group.dart';
import '../widgets/shared/app_fields.dart';
import '../widgets/shared/app_page_scaffold.dart';
import '../widgets/shared/app_section_group.dart';
import '../widgets/shared/app_settings_row.dart';
import '../widgets/shared/app_surface.dart';
import '../widgets/shared/app_toolbar_button.dart';

/// Accepts the text, local run time, and recurrence confirmed on the schedule form.
typedef PersonalTaskSchedule = Future<PersonalTask> Function({
  required String title,
  required String prompt,
  required DateTime runAt,
  required PersonalTaskRecurrence recurrence,
});

/// Shows the current schedule and opens the saved result conversation.
class PersonalTasksPage extends StatefulWidget {
  const PersonalTasksPage({
    super.key,
    required this.load,
    required this.readStatuses,
    required this.schedule,
    required this.cancel,
    required this.openResult,
    this.runCatchUp,
  });

  /// Loads the foreground task register and its observed execution states.
  final Future<List<PersonalTask>> Function() load;

  /// Reads task states while the page is visible without retrying schedules.
  final Future<List<PersonalTask>> Function() readStatuses;

  /// Stores an explicitly confirmed one-time or recurring plan.
  final PersonalTaskSchedule schedule;

  /// Cancels the displayed revision of an unstarted plan.
  final Future<void> Function(PersonalTask) cancel;

  /// Navigates to the saved result conversation.
  final Future<void> Function(int groupId) openResult;

  /// Explicitly triggers a one-time immediate catch-up run for a missed or
  /// failed task.
  final Future<PersonalTask> Function(PersonalTask)? runCatchUp;

  @override
  State<PersonalTasksPage> createState() => _PersonalTasksPageState();
}

class _PersonalTasksPageState extends State<PersonalTasksPage> {
  List<PersonalTask> _tasks = const [];
  bool _loading = true;
  bool _loadFailed = false;
  int _loadVersion = 0;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: () {
      if (ModalRoute.of(context)?.isCurrent == true) unawaited(_reload());
    });
    unawaited(_reload());
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    final version = ++_loadVersion;
    setState(() => _loading = true);
    try {
      final tasks = await widget.load();
      if (!mounted || version != _loadVersion) return;
      setState(() {
        _tasks = tasks;
        _loadFailed = false;
        _loading = false;
      });
    } catch (_) {
      if (!mounted || version != _loadVersion) return;
      setState(() {
        _loadFailed = true;
        _loading = false;
      });
    }
  }

  Future<void> _refreshVisible() async {
    if (_loading) return;
    final version = _loadVersion;
    try {
      final tasks = await widget.readStatuses();
      if (!mounted ||
          version != _loadVersion ||
          ModalRoute.isCurrentOf(context) != true) {
        return;
      }
      if (!_loadFailed &&
          tasks.length == _tasks.length &&
          tasks.indexed.every(
            (entry) => _taskState(entry.$2) == _taskState(_tasks[entry.$1]),
          )) {
        return;
      }
      setState(() {
        _tasks = tasks;
        _loadFailed = false;
      });
    } catch (_) {
      // Keep the last visible state. The explicit refresh can report failures.
    }
  }

  Future<void> _openSchedule() async {
    if (ModalRoute.of(context)?.isCurrent != true) return;
    final task =
        await Navigator.of(context).push<PersonalTask>(MaterialPageRoute(
      builder: (_) => _PersonalTaskSchedulePage(
        schedule: widget.schedule,
      ),
    ));
    if (!mounted || task == null) return;
    setState(() => _tasks = [
          for (final item in _tasks)
            if (item.id != task.id) item,
          task
        ]);
    await _reload();
  }

  Future<void> _openDetail(PersonalTask task) async {
    if (ModalRoute.of(context)?.isCurrent != true) return;
    await Navigator.of(context).push<void>(MaterialPageRoute(
      builder: (_) => _PersonalTaskDetailPage(
        task: task,
        load: widget.load,
        readStatuses: widget.readStatuses,
        cancel: widget.cancel,
        openResult: widget.openResult,
        runCatchUp: widget.runCatchUp,
      ),
    ));
    if (mounted) await _reload();
  }

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final spacing = spec.core.spacing;
    final today = DateUtils.dateOnly(DateTime.now());
    final plannedLater = <PersonalTask>[];
    final current = <PersonalTask>[];
    final earlier = <PersonalTask>[];
    for (final task in _tasks) {
      final date = DateUtils.dateOnly(task.runAt.toLocal());
      if (date == today) {
        current.add(task);
      } else if (date.isAfter(today)) {
        plannedLater.add(task);
      } else {
        earlier.add(task);
      }
    }
    current.sort((a, b) => a.runAt.compareTo(b.runAt));
    plannedLater.sort((a, b) => a.runAt.compareTo(b.runAt));
    earlier.sort((a, b) => b.runAt.compareTo(a.runAt));

    final page = AppPageScaffold(
      title: '个人任务',
      headerStyle: AppPageHeaderStyle.nested,
      trailing: _tasks.isNotEmpty || _loadFailed
          ? AppToolbarButton(
              buttonKey: const ValueKey('personal-tasks-add'),
              tooltip: '安排任务',
              icon: LucideIcons.plus,
              onPressed: _openSchedule,
            )
          : null,
      body: RefreshIndicator(
        onRefresh: _reload,
        child: ListView(
          key: const ValueKey('personal-tasks-list'),
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.only(
              bottom: MediaQuery.paddingOf(context).bottom + spacing.lg),
          children: [
            if (_loading && _tasks.isEmpty)
              Semantics(
                label: '正在读取个人任务',
                child: const Center(
                    child:
                        ActionMark(glyph: ActionGlyph.calendar, running: true)),
              )
            else if (_loadFailed)
              _TaskNotice(
                message: '未能读取任务，请重试。',
                action: TextButton(
                  key: const ValueKey('personal-tasks-refresh'),
                  onPressed: _loading ? null : _reload,
                  child: const Text('重试'),
                ),
              )
            else if (_tasks.isEmpty)
              Padding(
                padding: EdgeInsets.symmetric(vertical: spacing.xl),
                child: Column(
                  children: [
                    Text('还没有安排任务', style: context.sectionTitle),
                    SizedBox(height: spacing.xs),
                    Text('添加一项任务，指定执行时间。',
                        style: context.uiType(14, color: spec.secondaryText)),
                    SizedBox(height: spacing.md),
                    FilledButton(
                      key: const ValueKey('personal-tasks-add'),
                      onPressed: _openSchedule,
                      child: const Text('安排任务'),
                    ),
                  ],
                ),
              ),
            for (final (label, tasks) in [
              ('今天', current),
              ('之后', plannedLater),
              ('过往', earlier),
            ])
              if (tasks.isNotEmpty)
                Padding(
                  padding: EdgeInsets.only(bottom: spacing.lg),
                  child: AppSectionGroup(
                    title: label,
                    children: [
                      for (final task in tasks)
                        AppSettingsRow(
                          key: ValueKey('personal-task-${task.id}'),
                          title: task.title,
                          description: _taskRowDescription(context, task),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            spacing: spacing.xs,
                            children: [
                              _TaskRecurrenceBadge(recurrence: task.recurrence),
                              Flexible(child: _TaskStatusLabel(task: task)),
                            ],
                          ),
                          onTap: () => _openDetail(task),
                        ),
                    ],
                  ),
                ),
          ],
        ),
      ),
    );
    return _ForegroundTaskRefresh(
      active: _tasks.any(_isPending),
      refresh: _refreshVisible,
      child: page,
    );
  }
}

class _PersonalTaskSchedulePage extends StatefulWidget {
  const _PersonalTaskSchedulePage({required this.schedule});

  final PersonalTaskSchedule schedule;

  @override
  State<_PersonalTaskSchedulePage> createState() =>
      _PersonalTaskSchedulePageState();
}

class _PersonalTaskSchedulePageState extends State<_PersonalTaskSchedulePage> {
  final _form = GlobalKey<FormState>();
  final _title = TextEditingController();
  final _prompt = TextEditingController();
  DateTime? _date;
  TimeOfDay? _time;
  PersonalTaskRecurrence _recurrence = PersonalTaskRecurrence.once;
  bool _saving = false;
  String? _problem;

  @override
  void dispose() {
    _title.dispose();
    _prompt.dispose();
    super.dispose();
  }

  DateTime get _suggestedTime =>
      DateTime.now().add(const Duration(minutes: 15));

  Future<void> _chooseDate() async {
    final today = DateUtils.dateOnly(DateTime.now());
    final initialDate = _date ?? DateUtils.dateOnly(_suggestedTime);
    final chosen = await showDatePicker(
      context: context,
      helpText: '选择执行日期',
      cancelText: '取消',
      confirmText: '确定日期',
      firstDate: today,
      lastDate: DateTime(9999, 12, 31),
      initialDate: initialDate.isBefore(today) ? today : initialDate,
    );
    if (mounted && chosen != null) {
      setState(() {
        _date = chosen;
        _problem = null;
      });
    }
  }

  Future<void> _chooseTime() async {
    final chosen = await showTimePicker(
      context: context,
      helpText: '选择执行时间',
      cancelText: '取消',
      confirmText: '确定时间',
      initialTime: _time ?? TimeOfDay.fromDateTime(_suggestedTime),
    );
    if (mounted && chosen != null) {
      setState(() {
        _time = chosen;
        _problem = null;
      });
    }
  }

  Future<void> _submit() async {
    if (_saving || _form.currentState?.validate() != true) return;
    final date = _date;
    final time = _time;
    if (date == null || time == null) {
      setState(() => _problem = '请选择执行日期和时间。');
      return;
    }
    final runAt =
        DateTime(date.year, date.month, date.day, time.hour, time.minute);
    if (runAt.hour != time.hour || runAt.minute != time.minute) {
      setState(() => _problem = '该时间在本机时区不可用，请重新选择。');
      return;
    }
    if (!runAt.isAfter(DateTime.now())) {
      setState(() => _problem = '请选择未来的执行时间。');
      return;
    }
    final title = _title.text.trim();
    final prompt = _prompt.text;
    FocusScope.of(context).unfocus();
    setState(() {
      _saving = true;
      _problem = null;
    });
    try {
      final task = await widget.schedule(
        title: title,
        prompt: prompt,
        runAt: runAt,
        recurrence: _recurrence,
      );
      if (mounted) Navigator.of(context).pop(task);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _problem = '未能安排任务，请重试。';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final spacing = spec.core.spacing;
    final localizations = MaterialLocalizations.of(context);
    final date = _date;
    final time = _time;
    return PopScope<PersonalTask>(
      canPop: !_saving,
      child: AppPageScaffold(
        title: '安排任务',
        headerStyle: AppPageHeaderStyle.nested,
        body: SafeArea(
          top: false,
          child: Column(
            children: [
              Expanded(
                child: Form(
                  key: _form,
                  child: ListView(
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    children: [
                      Semantics(
                        label: '任务名称',
                        child: TextFormField(
                          key: const ValueKey('personal-task-title'),
                          controller: _title,
                          enabled: !_saving,
                          textInputAction: TextInputAction.next,
                          decoration: const InputDecoration(labelText: '任务名称'),
                          validator: (text) {
                            final length = text?.trim().length ?? 0;
                            const limit = PersonalTaskService.maxTitleLength;
                            if (length == 0) return '请输入任务名称';
                            if (length > limit) return '任务名称最多 $limit 字';
                            return null;
                          },
                        ),
                      ),
                      SizedBox(height: spacing.md),
                      Semantics(
                        label: '任务内容',
                        child: TextFormField(
                          key: const ValueKey('personal-task-prompt'),
                          controller: _prompt,
                          enabled: !_saving,
                          minLines: 4,
                          maxLines: 8,
                          keyboardType: TextInputType.multiline,
                          decoration: const InputDecoration(
                            labelText: '任务内容',
                            hintText: '写清要完成的事情和需要用到的文字。',
                            alignLabelWithHint: true,
                          ),
                          validator: (text) {
                            const limit = PersonalTaskService.maxPromptLength;
                            if (text == null || text.trim().isEmpty) {
                              return '请输入任务内容';
                            }
                            if (text.length > limit) return '任务内容最多 $limit 字';
                            return null;
                          },
                        ),
                      ),
                      SizedBox(height: spacing.lg),
                      Text('重复频率', style: context.sectionTitle),
                      SizedBox(height: spacing.xs),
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
                                  _problem = null;
                                }),
                      ),
                      SizedBox(height: spacing.lg),
                      Text('执行时间', style: context.sectionTitle),
                      SizedBox(height: spacing.xxs),
                      Text(
                        _recurrence.isRecurring
                            ? '按${_recurrence.label}循环，每次在计划时间后的 '
                                '${PersonalTaskService.recurringExecutionWindow.inHours} 小时内启动。'
                            : '所选时间后的 '
                                '${PersonalTaskService.executionWindow.inMinutes} 分钟内启动一次。',
                        style: context.captionStyle,
                      ),
                      SizedBox(height: spacing.sm),
                      AppSelectField(
                        key: const ValueKey('personal-task-date'),
                        label: '日期',
                        placeholder: '选择日期',
                        valueText: date == null
                            ? null
                            : localizations.formatCompactDate(date),
                        enabled: !_saving,
                        onTap: _chooseDate,
                      ),
                      SizedBox(height: spacing.sm),
                      AppSelectField(
                        key: const ValueKey('personal-task-time'),
                        label: '时间',
                        placeholder: '选择时间',
                        valueText:
                            time == null ? null : _formatTime(context, time),
                        enabled: !_saving,
                        onTap: _chooseTime,
                      ),
                    ],
                  ),
                ),
              ),
              Padding(
                padding: EdgeInsets.only(top: spacing.sm),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_problem case final problem?) ...[
                      _TaskNotice(message: problem),
                      SizedBox(height: spacing.sm),
                    ],
                    FilledButton(
                      key: const ValueKey('personal-task-submit'),
                      onPressed: _saving ? null : _submit,
                      child: _saving
                          ? Row(
                              mainAxisSize: MainAxisSize.min,
                              spacing: spacing.xs,
                              children: const [
                                ActionMark(
                                    glyph: ActionGlyph.calendar, running: true),
                                Text('正在安排'),
                              ],
                            )
                          : const Text('安排任务'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PersonalTaskDetailPage extends StatefulWidget {
  const _PersonalTaskDetailPage({
    required this.task,
    required this.load,
    required this.readStatuses,
    required this.cancel,
    required this.openResult,
    this.runCatchUp,
  });

  final PersonalTask task;
  final Future<List<PersonalTask>> Function() load;
  final Future<List<PersonalTask>> Function() readStatuses;
  final Future<void> Function(PersonalTask) cancel;
  final Future<void> Function(int groupId) openResult;
  final Future<PersonalTask> Function(PersonalTask)? runCatchUp;

  @override
  State<_PersonalTaskDetailPage> createState() =>
      _PersonalTaskDetailPageState();
}

class _PersonalTaskDetailPageState extends State<_PersonalTaskDetailPage> {
  late PersonalTask _task = widget.task;
  String? _working;
  String? _error;
  int _operationVersion = 0;
  late final AppLifecycleListener _lifecycle;

  bool get _busy => _working != null;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: () {
      if (ModalRoute.of(context)?.isCurrent == true) unawaited(_refresh());
    });
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  Future<PersonalTask> _reloadTask({bool readOnly = false}) async =>
      (await (readOnly ? widget.readStatuses() : widget.load()))
          .firstWhere((task) => task.id == _task.id);

  Future<void> _refresh() => _operate('正在刷新任务', _reloadTask, '无法读取最新状态，请重试。');

  Future<void> _refreshVisible() async {
    if (_busy) return;
    final version = _operationVersion;
    try {
      final task = await _reloadTask(readOnly: true);
      if (mounted &&
          version == _operationVersion &&
          ModalRoute.isCurrentOf(context) == true &&
          _taskState(task) != _taskState(_task)) {
        setState(() {
          _task = task;
          _error = null;
        });
      }
    } catch (_) {
      // Keep the last visible state. The explicit refresh can report failures.
    }
  }

  Future<void> _operate(String activity, Future<PersonalTask> Function() run,
      String message) async {
    if (_busy) return;
    _operationVersion++;
    setState(() {
      _working = activity;
      _error = null;
    });
    try {
      final task = await run();
      if (mounted) setState(() => _task = task);
    } catch (_) {
      if (mounted) setState(() => _error = message);
    } finally {
      if (mounted) setState(() => _working = null);
    }
  }

  Future<void> _cancel() async {
    final selected = _task;
    await _operate('正在取消计划', () async {
      try {
        await widget.cancel(selected);
      } catch (_) {
        final latest = await _reloadTask();
        if (latest.status != PersonalTaskStatus.planned) return latest;
        rethrow;
      }
      return _reloadTask();
    }, '未能确认取消结果，请刷新后重试。');
  }

  Future<void> _runCatchUp() async {
    final handler = widget.runCatchUp;
    if (handler == null) return;
    final selected = _task;
    await _operate('正在安排补跑', () async {
      await handler(selected);
      return _reloadTask();
    }, '未能安排补跑，请重试。');
  }

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final spacing = spec.core.spacing;
    final result = _task.resultGroupId ??
        (_task.resultTurnId == null ? null : _task.originGroupId);
    final canCancel = _task.status == PersonalTaskStatus.planned;
    final canCatchUp = widget.runCatchUp != null && _task.canCatchUpNow;
    final failureNote = _taskFailureNote(_task);
    final page = AppPageScaffold(
      title: _task.title,
      headerStyle: AppPageHeaderStyle.nested,
      trailing: AppToolbarButton(
        buttonKey: const ValueKey('personal-task-detail-refresh'),
        tooltip: '刷新任务',
        icon: LucideIcons.refreshCw,
        onPressed: _busy ? null : _refresh,
      ),
      body: ListView(
        key: const ValueKey('personal-task-detail'),
        padding: EdgeInsets.only(
            bottom: MediaQuery.paddingOf(context).bottom + spacing.lg),
        children: [
          Material(
            color: spec.paper,
            borderRadius: BorderRadius.circular(spec.core.radius.lg),
            child: Padding(
              padding: EdgeInsets.all(spacing.lg),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Semantics(
                    liveRegion: true,
                    child: Wrap(
                      spacing: spacing.xs,
                      runSpacing: spacing.xs,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        _TaskStatusLabel(task: _task, busy: _busy),
                        _TaskRecurrenceBadge(recurrence: _task.recurrence),
                      ],
                    ),
                  ),
                  SizedBox(height: spacing.sm),
                  Text('计划执行 ${_formatDateTime(context, _task.runAt)}',
                      style: context.uiType(15)),
                  SizedBox(height: spacing.xxs),
                  Text('执行窗口截止 ${_formatDateTime(context, _task.expiresAt)}',
                      style: context.captionStyle),
                  if (failureNote != null) ...[
                    SizedBox(height: spacing.xs),
                    Text(
                      failureNote,
                      key: const ValueKey('personal-task-failure-note'),
                      style: context.uiType(
                        13,
                        color: _task.missedLastWindow ||
                                _task.status == PersonalTaskStatus.expired
                            ? spec.workflowWarning
                            : spec.secondaryText,
                      ),
                    ),
                  ],
                  if (_error case final message?) ...[
                    SizedBox(height: spacing.sm),
                    _TaskNotice(message: message),
                  ],
                  if (_working case final activity?) ...[
                    SizedBox(height: spacing.sm),
                    Semantics(
                      liveRegion: true,
                      child: Row(
                        spacing: spacing.xs,
                        children: [
                          const ActionMark(
                              glyph: ActionGlyph.process, running: true),
                          Flexible(child: Text(activity)),
                        ],
                      ),
                    ),
                  ],
                  if (canCancel || canCatchUp || result != null) ...[
                    SizedBox(height: spacing.sm),
                    Wrap(
                      spacing: spacing.sm,
                      runSpacing: spacing.sm,
                      children: [
                        if (result != null)
                          FilledButton(
                            key: const ValueKey('personal-task-open-result'),
                            onPressed: _busy
                                ? null
                                : () => _operate(
                                      '正在打开会话',
                                      () async {
                                        await widget.openResult(result);
                                        return _task;
                                      },
                                      '未能打开执行会话，请重试。',
                                    ),
                            child: Text(_task.originGroupId == result
                                ? '查看原对话'
                                : '打开结果'),
                          ),
                        if (canCatchUp)
                          OutlinedButton(
                            key: const ValueKey('personal-task-catch-up'),
                            onPressed: _busy ? null : _runCatchUp,
                            child: const Text('立即补跑一次'),
                          ),
                        if (canCancel)
                          OutlinedButton(
                            key: const ValueKey('personal-task-cancel'),
                            onPressed: _busy ? null : _cancel,
                            child: const Text('取消计划'),
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
          SizedBox(height: spacing.lg),
          Semantics(
              header: true, child: Text('任务内容', style: context.sectionTitle)),
          SizedBox(height: spacing.xs),
          SelectableText(_task.prompt, style: context.uiType(15)),
        ],
      ),
    );
    return _ForegroundTaskRefresh(
      active: _isPending(_task),
      refresh: _refreshVisible,
      child: page,
    );
  }
}

bool _isPending(PersonalTask task) =>
    task.status == PersonalTaskStatus.planned ||
    task.status == PersonalTaskStatus.running;

Object _taskState(PersonalTask task) => (
      task.id,
      task.revision,
      task.status,
      task.runAt,
      task.recurrence,
      task.enqueuedAt,
      task.resultGroupId,
      task.resultTurnId,
      task.originGroupId,
      task.failureCode,
    );

/// A background worker can write these states through a separate Flutter engine.
/// Refresh durable state only while active tasks are visible in the foreground.
class _ForegroundTaskRefresh extends StatefulWidget {
  const _ForegroundTaskRefresh({
    required this.active,
    required this.refresh,
    required this.child,
  });

  final bool active;
  final Future<void> Function() refresh;
  final Widget child;

  @override
  State<_ForegroundTaskRefresh> createState() => _ForegroundTaskRefreshState();
}

class _ForegroundTaskRefreshState extends State<_ForegroundTaskRefresh> {
  static const _interval = Duration(seconds: 2);
  late final AppLifecycleListener _lifecycle;
  Timer? _timer;
  bool _routeIsCurrent = false;
  bool _reading = false;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onStateChange: (_) => _syncTimer());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _routeIsCurrent = ModalRoute.isCurrentOf(context) == true;
    _syncTimer();
  }

  @override
  void didUpdateWidget(_ForegroundTaskRefresh oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncTimer();
  }

  void _syncTimer() {
    final state = WidgetsBinding.instance.lifecycleState;
    if (!widget.active ||
        !_routeIsCurrent ||
        (state != null && state != AppLifecycleState.resumed)) {
      _timer?.cancel();
      _timer = null;
      return;
    }
    _timer ??= Timer.periodic(_interval, (_) async {
      if (_reading) return;
      _reading = true;
      try {
        await widget.refresh();
      } finally {
        _reading = false;
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _TaskRecurrenceBadge extends StatelessWidget {
  const _TaskRecurrenceBadge({required this.recurrence});

  final PersonalTaskRecurrence recurrence;

  @override
  Widget build(BuildContext context) {
    return AppBadge(
      label: recurrence.label,
      tone:
          recurrence.isRecurring ? AppBadgeTone.active : AppBadgeTone.neutral,
    );
  }
}

class _TaskStatusLabel extends StatelessWidget {
  const _TaskStatusLabel({required this.task, this.busy = false});

  final PersonalTask task;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final (label, color) = switch (task.status) {
      PersonalTaskStatus.planned => (
          task.enqueuedAt == null ? '待调度' : '已安排',
          spec.semantic.state.info
        ),
      PersonalTaskStatus.running => ('执行中', spec.workflowRunning),
      PersonalTaskStatus.completed => ('已完成', spec.workflowSuccess),
      PersonalTaskStatus.failed => ('未完成', spec.semantic.state.error),
      PersonalTaskStatus.cancelled => ('已取消', spec.secondaryText),
      PersonalTaskStatus.expired => ('已过期', spec.workflowWarning),
    };
    final text = Text(label, style: context.uiType(13, color: color));
    if (task.status != PersonalTaskStatus.running || busy) return text;
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: spec.core.spacing.xs,
      children: [
        ActionMark(
          glyph: ActionGlyph.calendar,
          running: true,
          color: color,
          size: 16,
        ),
        Flexible(child: text),
      ],
    );
  }
}

class _TaskNotice extends StatelessWidget {
  const _TaskNotice({required this.message, this.action});

  final String message;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final button = action;
    return Semantics(
      liveRegion: true,
      child: Wrap(
        spacing: spec.core.spacing.sm,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(message,
              style: context.uiType(13, color: spec.semantic.state.error)),
          if (button != null) button,
        ],
      ),
    );
  }
}

String _taskRowDescription(BuildContext context, PersonalTask task) {
  final scheduled = _formatDateTime(context, task.runAt);
  if (task.status == PersonalTaskStatus.planned &&
      task.recurrence.isRecurring &&
      task.failureCode != null) {
    final hint = task.missedLastWindow ? '上次错过执行窗口' : '上次执行未成功';
    return '$scheduled · $hint';
  }
  return scheduled;
}

String? _taskFailureNote(PersonalTask task) {
  if (task.status == PersonalTaskStatus.expired) {
    return '原执行窗口内未能启动（可能因设备休眠或离线），可立即补跑一次。';
  }
  if (task.status == PersonalTaskStatus.failed) {
    return switch (task.failureCode) {
      'session_unavailable' => '原对话已不可用。',
      'model_unavailable' => '对话模型不可用。',
      'execution_timeout' => '任务执行超时。',
      _ => '任务未能完成。',
    };
  }
  if (task.status == PersonalTaskStatus.planned &&
      task.recurrence.isRecurring &&
      task.failureCode != null) {
    return switch (task.failureCode) {
      'window_missed' => '上次因设备休眠或离线错过执行窗口，已自动排期至下次。',
      'model_unavailable' => '上次执行时模型不可用，已自动排期至下次。',
      'execution_timeout' => '上次执行超时，已自动排期至下次。',
      _ => '上次执行未能完成，已自动排期至下次。',
    };
  }
  return null;
}

String _formatDateTime(BuildContext context, DateTime value) {
  final local = value.toLocal();
  return '${MaterialLocalizations.of(context).formatCompactDate(local)} ${_formatTime(context, TimeOfDay.fromDateTime(local))}';
}

String _formatTime(BuildContext context, TimeOfDay value) =>
    MaterialLocalizations.of(context).formatTimeOfDay(value,
        alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context));
