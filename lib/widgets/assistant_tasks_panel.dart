import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/assistant_task_providers.dart';
import '../services/assistant_task_service.dart';
import '../theme/app_control_style.dart';
import '../theme/app_theme_context.dart';
import 'shared/app_alert.dart';
import 'shared/app_bottom_sheet.dart';
import 'shared/app_empty.dart';
import 'shared/app_status_indicator.dart';
import 'shared/app_press_feedback.dart';

/// Displays current assistant tasks and returns the chosen saved task ID.
Future<int?> showAssistantTasksPanel(BuildContext context) =>
    showAppBottomSheet<int>(
      context: context,
      mode: AppBottomSheetMode.adaptive,
      title: '已交办的任务',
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
    return MergeSemantics(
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
                          Text(title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style:
                                  context.uiType(15, weight: FontWeight.w600)),
                          AppStatusIndicator(phase: phase, label: label),
                        ],
                      ),
                    ),
                    if (onTap != null)
                      Icon(LucideIcons.chevronRight,
                          size: 18, color: spec.secondaryText),
                  ]),
                ),
              ),
            )),
      ),
    );
  }
}
