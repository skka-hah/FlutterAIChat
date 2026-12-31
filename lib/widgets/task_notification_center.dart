import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../theme/app_control_style.dart';
import '../theme/app_theme_context.dart';
import 'shared/app_bottom_sheet.dart';
import 'shared/app_icon.dart';
import 'shared/app_press_feedback.dart';
import 'shared/app_toolbar_button.dart';

const _unreadNotificationsLabel = '未读通知';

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

/// Shared text layout for a notification list row or a transient banner.
class TaskNotificationContent extends StatelessWidget {
  const TaskNotificationContent({super.key, required this.item});

  final TaskNotificationItem item;

  @override
  Widget build(BuildContext context) {
    final colors = context.appThemeSpec;
    final status = switch (item.status) {
      TaskNotificationStatus.completed => '已完成',
      TaskNotificationStatus.confirmation => '待确认',
      TaskNotificationStatus.question => '待回复',
      TaskNotificationStatus.failed => '未完成',
    };
    final preview = item.preview?.trim() ?? '';
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          item.conversationTitle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: context.uiType(
            15,
            color: colors.primaryText,
            weight: item.unread ? FontWeight.w600 : FontWeight.w500,
          ),
        ),
        SizedBox(height: colors.core.spacing.xxs),
        Text(
          preview.isEmpty ? status : '$status · $preview',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: context.uiType(14, color: colors.secondaryText),
        ),
      ],
    );
  }
}

/// Compact bell icon button showing the current unread notification count.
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
    final colors = context.appThemeSpec;
    final gap = colors.core.spacing;
    final unread = unreadCount > 0;
    final label = unread
        ? '$_unreadNotificationsLabel，$unreadCount 条'
        : _unreadNotificationsLabel;
    final foreground = colors.primaryText;
    return AppPressFeedback(
      shape: const CircleBorder(),
      child: IconButton(
        tooltip: label,
        onPressed: onPressed,
        color: foreground,
        style: IconButton.styleFrom(
          minimumSize: const Size.square(AppToolbarButton.extent),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ).copyWith(overlayColor: AppPressFeedback.inklessOverlay(foreground)),
        icon: ExcludeSemantics(
          child: Badge(
            isLabelVisible: unread,
            label: MediaQuery.withClampedTextScaling(
              maxScaleFactor: 1.25,
              child: Text(unreadCount > 99 ? '99+' : '$unreadCount'),
            ),
            textStyle: context.uiType(11, weight: FontWeight.w600),
            backgroundColor: colors.actionInk,
            textColor: colors.semantic.text.inverse,
            largeSize: 16,
            padding: EdgeInsets.symmetric(horizontal: gap.xxs),
            child: const Icon(LucideIcons.bell, size: AppIconSize.md),
          ),
        ),
      ),
    );
  }
}

/// Presents an ordered snapshot of unread notifications. A selection is
/// returned after the sheet closes so the caller can validate it against the
/// current conversation state.
Future<TaskNotificationItem?> showTaskNotificationCenter(
  BuildContext context, {
  required List<TaskNotificationItem> items,
}) {
  final gap = context.appThemeSpec.core.spacing;
  final entries = List<TaskNotificationItem>.unmodifiable(
    items.where((item) => item.unread),
  );
  return showAppBottomSheet<TaskNotificationItem>(
    context: context,
    mode: AppBottomSheetMode.adaptive,
    title: _unreadNotificationsLabel,
    body: entries.isEmpty
        ? Padding(
            padding: EdgeInsets.fromLTRB(gap.lg, gap.lg, gap.lg, gap.xl),
            child: Center(
              heightFactor: 1,
              child: Text(
                '暂无未读通知',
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
    return MergeSemantics(
      child: Semantics(
        button: true,
        child: AppPressFeedback(
            pressedScale: 1,
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(colors.core.radius.md)),
            child: InkWell(
              highlightColor: Colors.transparent,
              onTap: () {
                if (ModalRoute.isCurrentOf(context) == true) {
                  Navigator.pop(context, item);
                }
              },
              borderRadius: BorderRadius.circular(colors.core.radius.md),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 56),
                child: Padding(
                  padding: EdgeInsets.symmetric(
                      horizontal: gap.sm, vertical: gap.sm),
                  child: Row(
                    children: [
                      Expanded(child: TaskNotificationContent(item: item)),
                      SizedBox(width: gap.sm),
                      Icon(LucideIcons.chevronRight,
                          size: 18, color: colors.secondaryText),
                    ],
                  ),
                ),
              ),
            )),
      ),
    );
  }
}
