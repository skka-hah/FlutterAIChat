import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/assistant_task_providers.dart';
import '../services/assistant_task_service.dart';
import '../theme/app_control_style.dart';
import '../theme/app_theme_context.dart';
import 'settings/settings_activity.dart';
import 'shared/app_bottom_sheet.dart';

/// Displays current assistant tasks and returns the chosen saved task ID.
Future<int?> showAssistantTasksPanel(BuildContext context) =>
    showAppBottomSheet<int>(
      context: context,
      mode: AppBottomSheetMode.adaptive,
      title: '助手任务',
      body: const _AssistantTasksPanel(),
    );

class _AssistantTasksPanel extends ConsumerWidget {
  const _AssistantTasksPanel();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final tasks = ref.watch(assistantTasksProvider);
    return tasks.when(
      data: (entries) {
        if (entries.isEmpty) {
          return _PanelMessage(Text('暂无助手任务', style: context.captionStyle));
        }
        return ListView.separated(
          key: const ValueKey('assistant-task-list'),
          shrinkWrap: true,
          primary: false,
          padding: EdgeInsets.fromLTRB(gap.lg, 0, gap.lg, gap.lg),
          itemCount: entries.length,
          separatorBuilder: (_, __) => Divider(height: 1, color: spec.divider),
          itemBuilder: (context, index) {
            final view = entries[index];
            return AssistantTaskRow(
              key: ValueKey(('assistant-task', view.task.id)),
              title: view.task.title,
              status: view.status,
              onTap: () {
                if (ModalRoute.isCurrentOf(context) == true) {
                  Navigator.pop(context, view.task.id);
                }
              },
            );
          },
        );
      },
      error: (_, __) => _PanelMessage(Wrap(
        alignment: WrapAlignment.center,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: gap.xs,
        children: [
          Text('暂时无法读取助手任务', style: context.captionStyle),
          TextButton(
            onPressed: () => ref.invalidate(assistantTasksProvider),
            child: const Text('重试'),
          ),
        ],
      )),
      loading: () => const _PanelMessage(
        SettingsActivity(label: '正在读取助手任务'),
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
    return Padding(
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
  });

  final String title;
  final AssistantTaskViewStatus? status;
  final VoidCallback? onTap;

  /// Submission status shown until the saved task state becomes available.
  final String receiptStatus;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final (label, icon, tone) = switch (status) {
      AssistantTaskViewStatus.queued => (
          '已排队',
          CupertinoIcons.clock,
          spec.secondaryText,
        ),
      AssistantTaskViewStatus.running => (
          '进行中',
          CupertinoIcons.timelapse,
          spec.workflowRunning,
        ),
      AssistantTaskViewStatus.awaitingUser => (
          '待你处理',
          CupertinoIcons.question_circle,
          spec.workflowWarning,
        ),
      AssistantTaskViewStatus.completed => (
          '已完成',
          CupertinoIcons.checkmark_circle,
          spec.workflowSuccess,
        ),
      AssistantTaskViewStatus.failed => (
          '未完成',
          CupertinoIcons.exclamationmark_circle,
          spec.semantic.state.error,
        ),
      AssistantTaskViewStatus.interrupted => (
          '已中断',
          CupertinoIcons.pause_circle,
          spec.secondaryText,
        ),
      null => (receiptStatus, CupertinoIcons.list_bullet, spec.secondaryText),
    };
    return MergeSemantics(
      child: Semantics(
        button: onTap != null,
        hint: onTap == null ? null : '打开任务对话',
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(spec.core.radius.md),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 56),
            child: Padding(
              padding:
                  EdgeInsets.symmetric(horizontal: gap.md, vertical: gap.sm),
              child: Row(spacing: gap.sm, children: [
                Icon(icon, size: 18, color: tone),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: gap.xxs,
                    children: [
                      Text(title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: context.uiType(15, weight: FontWeight.w600)),
                      Text(label, style: context.captionStyle),
                    ],
                  ),
                ),
                if (onTap != null)
                  Icon(Icons.chevron_right_rounded,
                      size: 18, color: spec.secondaryText),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}
