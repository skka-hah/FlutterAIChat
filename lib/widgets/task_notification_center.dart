import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../theme/app_control_style.dart';
import '../theme/app_theme_context.dart';
import 'shared/app_bottom_sheet.dart';
import 'shared/app_chat_icons.dart';
import 'shared/app_toolbar_button.dart';

/// Result shown for a background conversation update.
enum TaskNotificationStatus { completed, confirmation, question, failed }

/// Display values for one conversation update in the notification sheet.
class TaskNotificationItem {
  const TaskNotificationItem({
    required this.id,
    required this.conversationTitle,
    required this.status,
    required this.unread,
    this.preview,
  });

  /// Stable notification identity for routing exactly the selected update.
  final String id;
  final String conversationTitle;
  final TaskNotificationStatus status;
  final bool unread;

  /// A short, optional excerpt that helps users choose the result to open.
  final String? preview;
}

/// Opens the notification center with an accessible unread count.
class TaskNotificationButton extends StatelessWidget {
  const TaskNotificationButton({
    super.key,
    required this.unreadCount,
    required this.onPressed,
  });

  final int unreadCount;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    const action = AppChatIcon.notifications;
    final colors = context.appThemeSpec;
    final unread = unreadCount > 0;
    final label = unread ? '${action.label}，$unreadCount 条未读' : action.label;
    return Stack(
      children: [
        AppToolbarButton(
          tooltip: label,
          semanticLabel: label,
          icon: action.icon,
          onPressed: onPressed,
        ),
        if (unread)
          PositionedDirectional(
            end: 1,
            top: 0,
            child: IgnorePointer(
              child: ExcludeSemantics(
                child: MediaQuery.withClampedTextScaling(
                  maxScaleFactor: 1.25,
                  child: Badge(
                    label: Text(unreadCount > 99 ? '99+' : '$unreadCount'),
                    textStyle: context.uiType(10, weight: FontWeight.w600),
                    backgroundColor: colors.actionInk,
                    textColor: colors.semantic.text.inverse,
                    largeSize: 15,
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Presents an ordered snapshot. A selection is returned after the sheet
/// closes so the caller can validate it against the current conversation state.
Future<TaskNotificationItem?> showTaskNotificationCenter(
  BuildContext context, {
  required List<TaskNotificationItem> items,
}) {
  final gap = context.appThemeSpec.core.spacing;
  final entries = List<TaskNotificationItem>.unmodifiable(items);
  return showAppBottomSheet<TaskNotificationItem>(
    context: context,
    mode: AppBottomSheetMode.adaptive,
    title: AppChatIcon.notifications.label,
    body: entries.isEmpty
        ? Padding(
            padding: EdgeInsets.fromLTRB(gap.lg, gap.lg, gap.lg, gap.xl),
            child: Center(
              heightFactor: 1,
              child: Text(
                '暂无通知',
                style: context.uiType(15,
                    color: context.appThemeSpec.secondaryText),
              ),
            ),
          )
        : ListView.separated(
            key: const ValueKey('task-notification-list'),
            shrinkWrap: true,
            primary: false,
            padding: EdgeInsets.fromLTRB(gap.lg, 0, gap.lg, gap.lg),
            itemCount: entries.length,
            separatorBuilder: (context, index) =>
                Divider(height: 1, color: context.appThemeSpec.divider),
            itemBuilder: (context, index) => _TaskNotificationRow(
              key: ValueKey(entries[index].id),
              item: entries[index],
            ),
          ),
  );
}

class _TaskNotificationRow extends StatelessWidget {
  const _TaskNotificationRow({super.key, required this.item});

  final TaskNotificationItem item;

  @override
  Widget build(BuildContext context) {
    final colors = context.appThemeSpec;
    final gap = colors.core.spacing;
    final (status, icon, tone) = switch (item.status) {
      TaskNotificationStatus.completed => (
          '已完成',
          CupertinoIcons.checkmark_circle,
          colors.workflowSuccess
        ),
      TaskNotificationStatus.confirmation => (
          '待确认',
          CupertinoIcons.exclamationmark_circle,
          colors.workflowWarning
        ),
      TaskNotificationStatus.question => (
          '待回复',
          AppChatIcon.pending.icon,
          colors.workflowRunning
        ),
      TaskNotificationStatus.failed => (
          '未完成',
          CupertinoIcons.xmark_circle,
          colors.semantic.state.error
        ),
    };
    final preview = item.preview?.trim() ?? '';
    return MergeSemantics(
      child: Semantics(
        button: true,
        child: InkWell(
          onTap: () {
            if (ModalRoute.isCurrentOf(context) == true) {
              Navigator.pop(context, item);
            }
          },
          borderRadius: BorderRadius.circular(colors.core.radius.md),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 56),
            child: Padding(
              padding:
                  EdgeInsets.symmetric(horizontal: gap.sm, vertical: gap.sm),
              child: Row(
                children: [
                  Icon(icon, size: 18, color: tone),
                  SizedBox(width: gap.sm),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          item.conversationTitle,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: context.uiType(15,
                              weight: item.unread
                                  ? FontWeight.w600
                                  : FontWeight.w500),
                        ),
                        SizedBox(height: gap.xxs),
                        Wrap(
                          spacing: gap.sm,
                          runSpacing: gap.xxs,
                          children: [
                            Text(status,
                                style: context.uiType(13,
                                    color: colors.secondaryText,
                                    weight: FontWeight.w500)),
                            if (preview.isNotEmpty)
                              Text(
                                preview,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: context.uiType(13,
                                    color: colors.secondaryText),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  SizedBox(width: gap.sm),
                  if (item.unread) ...[
                    Semantics(
                      label: '未读',
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: colors.actionInk,
                          shape: BoxShape.circle,
                        ),
                        child: const SizedBox.square(dimension: 6),
                      ),
                    ),
                    SizedBox(width: gap.xs),
                  ],
                  Icon(Icons.chevron_right_rounded,
                      size: 18, color: colors.secondaryText),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
