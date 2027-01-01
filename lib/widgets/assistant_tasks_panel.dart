import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../providers/assistant_task_providers.dart';
import '../services/assistant_task_service.dart';
import '../theme/app_control_style.dart';
import '../theme/app_theme_context.dart';
import 'shared/app_alert.dart';
import 'shared/app_bottom_sheet.dart';
import 'shared/app_choice_group.dart';
import 'shared/app_empty.dart';
import 'shared/app_icon.dart';
import 'shared/app_press_feedback.dart';
import 'shared/app_status_indicator.dart';

/// Filter buckets for the delegated task activity sheet.
enum AssistantTaskFilter {
  all('全部'),
  inProgress('进行中'),
  awaitingUser('待处理'),
  completed('已完成');

  const AssistantTaskFilter(this.label);

  final String label;

  bool matches(AssistantTaskViewStatus status) => switch (this) {
        AssistantTaskFilter.all => true,
        AssistantTaskFilter.inProgress =>
          status == AssistantTaskViewStatus.queued ||
              status == AssistantTaskViewStatus.running,
        AssistantTaskFilter.awaitingUser =>
          status == AssistantTaskViewStatus.awaitingUser,
        AssistantTaskFilter.completed =>
          status == AssistantTaskViewStatus.completed ||
              status == AssistantTaskViewStatus.failed ||
              status == AssistantTaskViewStatus.interrupted,
      };
}

/// Displays current assistant tasks and returns the chosen saved task ID.
Future<int?> showAssistantTasksPanel(BuildContext context) =>
    showAppBottomSheet<int>(
      context: context,
      mode: AppBottomSheetMode.adaptive,
      title: '已交办的任务',
      body: const _AssistantTasksPanel(),
    );

class _AssistantTasksPanel extends ConsumerStatefulWidget {
  const _AssistantTasksPanel();

  @override
  ConsumerState<_AssistantTasksPanel> createState() =>
      _AssistantTasksPanelState();
}

class _AssistantTasksPanelState extends ConsumerState<_AssistantTasksPanel> {
  AssistantTaskFilter _filter = AssistantTaskFilter.all;
  final _busyTaskIds = <int>{};

  Future<void> _runTaskAction(
    AssistantTaskView view,
    Future<bool> Function(AssistantTaskView) action,
  ) async {
    final taskId = view.task.id;
    if (_busyTaskIds.contains(taskId)) return;
    setState(() => _busyTaskIds.add(taskId));
    try {
      await action(view);
      if (mounted) ref.invalidate(assistantTasksProvider);
    } finally {
      if (mounted) setState(() => _busyTaskIds.remove(taskId));
    }
  }

  Widget _emptyForFilter() {
    final (title, description) = switch (_filter) {
      AssistantTaskFilter.inProgress => (
          '暂无进行中的任务',
          '排队或执行中的交办任务会显示在这里。',
        ),
      AssistantTaskFilter.awaitingUser => (
          '暂无待处理的任务',
          '需要你确认或回复的交办任务会显示在这里。',
        ),
      AssistantTaskFilter.completed => (
          '暂无已结束的任务',
          '已完成、未完成或已中断的任务会显示在这里。',
        ),
      AssistantTaskFilter.all => (
          '暂无交办任务',
          '交办的任务会显示在这里。',
        ),
    };
    return _PanelMessage(
      AppEmpty(
        icon: LucideIcons.clipboardList,
        title: title,
        description: description,
        action: _filter == AssistantTaskFilter.all
            ? null
            : TextButton(
                key: const ValueKey('assistant-task-filter-reset'),
                onPressed: () =>
                    setState(() => _filter = AssistantTaskFilter.all),
                child: const Text('查看全部'),
              ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final tasks = ref.watch(assistantTasksProvider);
    final controller = ref.watch(assistantTaskActionControllerProvider);
    return tasks.when(
      // Retain mounted rows across service updates so a running operation can
      // settle in place. Only an explicit retry replaces the error with work.
      skipLoadingOnReload: true,
      skipLoadingOnRefresh: false,
      data: (entries) {
        if (entries.isEmpty) {
          return const _PanelMessage(AppEmpty(
            icon: LucideIcons.clipboardList,
            title: '暂无交办任务',
            description: '交办的任务会显示在这里。',
          ));
        }
        final filtered = entries
            .where((entry) => _filter.matches(entry.status))
            .toList(growable: false);
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(gap.lg, 0, gap.lg, gap.sm),
              child: AppChoiceGroup<AssistantTaskFilter>(
                key: const ValueKey('assistant-task-filter'),
                value: _filter,
                options: const {
                  AssistantTaskFilter.all: '全部',
                  AssistantTaskFilter.inProgress: '进行中',
                  AssistantTaskFilter.awaitingUser: '待处理',
                  AssistantTaskFilter.completed: '已完成',
                },
                onChanged: (next) => setState(() => _filter = next),
              ),
            ),
            Flexible(
              child: filtered.isEmpty
                  ? _emptyForFilter()
                  : ListView.separated(
                      key: const ValueKey('assistant-task-list'),
                      shrinkWrap: true,
                      primary: false,
                      padding: EdgeInsets.fromLTRB(gap.lg, 0, gap.lg, gap.lg),
                      itemCount: filtered.length,
                      separatorBuilder: (_, __) =>
                          Divider(height: 1, color: spec.divider),
                      itemBuilder: (context, index) {
                        final view = filtered[index];
                        final busy = _busyTaskIds.contains(view.task.id);
                        final canStop = !busy && controller.canStopTask(view);
                        final canRetry =
                            !busy && controller.canRetryTask(view);
                        return AssistantTaskRow(
                          key: ValueKey(('assistant-task', view.task.id)),
                          title: view.task.title,
                          status: view.status,
                          resultPreview: assistantTaskResultPreview(view),
                          onStop: canStop
                              ? () => _runTaskAction(view, controller.stopTask)
                              : null,
                          onRetry: canRetry
                              ? () =>
                                  _runTaskAction(view, controller.retryTask)
                              : null,
                          onTap: () {
                            if (ModalRoute.isCurrentOf(context) == true) {
                              Navigator.pop(context, view.task.id);
                            }
                          },
                        );
                      },
                    ),
            ),
          ],
        );
      },
      error: (_, __) => _PanelMessage(AppAlert(
        message: '暂时无法读取任务',
        action: TextButton(
          onPressed: () => ref.invalidate(assistantTasksProvider),
          child: const Text('重试'),
        ),
      )),
      loading: () => const _PanelMessage(
        AppStatusIndicator(phase: AppStatusPhase.running, label: '正在读取任务'),
      ),
    );
  }
}

class _PanelMessage extends StatelessWidget {
  const _PanelMessage(this.child);

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final gap = context.appThemeSpec.core.spacing;
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(gap.lg, gap.lg, gap.lg, gap.xl),
      child: Center(heightFactor: 1, child: child),
    );
  }
}

/// Shared task summary for the task directory and opening a saved chat receipt.
class AssistantTaskRow extends StatelessWidget {
  const AssistantTaskRow({
    super.key,
    required this.title,
    required this.status,
    required this.onTap,
    this.receiptStatus = '已委派',
    this.resultPreview,
    this.onStop,
    this.onRetry,
  });

  final String title;
  final AssistantTaskViewStatus? status;
  final VoidCallback? onTap;

  /// Submission status shown until the saved task state becomes available.
  final String receiptStatus;

  /// Optional 1–2 line summary preview of the latest task result.
  final String? resultPreview;

  /// Optional action to stop an active (`running` / `queued`) task.
  final VoidCallback? onStop;

  /// Optional action to retry a `failed` / `interrupted` task.
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final preview = resultPreview?.trim();
    final hasPreview = preview != null && preview.isNotEmpty;
    final hasAction = onStop != null || onRetry != null;
    final (label, phase) = switch (status) {
      AssistantTaskViewStatus.queued => ('已排队', AppStatusPhase.queued),
      AssistantTaskViewStatus.running => ('进行中', AppStatusPhase.running),
      AssistantTaskViewStatus.awaitingUser => ('待你处理', AppStatusPhase.waiting),
      AssistantTaskViewStatus.completed => ('已完成', AppStatusPhase.success),
      AssistantTaskViewStatus.failed => ('未完成', AppStatusPhase.error),
      AssistantTaskViewStatus.interrupted => (
          '已中断',
          AppStatusPhase.interrupted
        ),
      null => (receiptStatus, AppStatusPhase.idle),
    };
    final primaryRow = MergeSemantics(
      child: Semantics(
        button: onTap != null,
        hint: onTap == null ? null : '打开任务对话',
        child: AppPressFeedback(
          pressedScale: 1,
          enabled: onTap != null,
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(spec.core.radius.md)),
          child: InkWell(
            highlightColor: Colors.transparent,
            onTap: onTap,
            borderRadius: BorderRadius.circular(spec.core.radius.md),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 56),
              child: Padding(
                padding: EdgeInsets.symmetric(
                    horizontal: gap.md, vertical: gap.sm),
                child: Row(spacing: gap.sm, children: [
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: gap.xxs,
                      children: [
                        Text(
                          title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: context.uiText(
                            AppTextRole.rowTitle,
                            weight: FontWeight.w600,
                          ),
                        ),
                        if (hasPreview)
                          Text(
                            preview,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: context.uiText(
                              AppTextRole.caption,
                              color: spec.secondaryText,
                            ),
                          ),
                        AppStatusIndicator(phase: phase, label: label),
                      ],
                    ),
                  ),
                  if (onTap != null && !hasAction)
                    AppIcon(
                      LucideIcons.chevronRight,
                      size: AppIconSize.md,
                      color: spec.secondaryText,
                    ),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
    if (!hasAction) return primaryRow;
    return Row(
      children: [
        Expanded(child: primaryRow),
        if (onStop != null)
          _TaskRowActionButton(
            key: const ValueKey('assistant-task-stop-button'),
            icon: LucideIcons.square,
            optical: AppIconOptical.compact,
            tooltip: '停止任务',
            onPressed: onStop!,
          ),
        if (onRetry != null)
          _TaskRowActionButton(
            key: const ValueKey('assistant-task-retry-button'),
            icon: LucideIcons.rotateCw,
            tooltip: '重试任务',
            onPressed: onRetry!,
          ),
      ],
    );
  }
}

class _TaskRowActionButton extends StatelessWidget {
  const _TaskRowActionButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.optical,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;
  final AppIconOptical? optical;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final foreground = spec.secondaryText;
    return AppPressFeedback(
      shape: const CircleBorder(),
      child: IconButton(
        tooltip: tooltip,
        onPressed: onPressed,
        style: IconButton.styleFrom(
          minimumSize: const Size.square(44),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ).copyWith(overlayColor: AppPressFeedback.inklessOverlay(foreground)),
        icon: AppIcon(
          icon,
          size: AppIconSize.sm,
          optical: optical,
          color: foreground,
        ),
      ),
    );
  }
}
