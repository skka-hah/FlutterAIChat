import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../constants/route_constant.dart';
import '../providers/chat_collection_providers.dart';
import '../providers/task_notification_navigation_provider.dart';
import '../providers/task_notifications.dart';
import 'task_notification_center.dart';

/// The shared entry point for the app-wide conversation inbox.
class TaskNotificationEntry extends ConsumerStatefulWidget {
  const TaskNotificationEntry({super.key});

  @override
  ConsumerState<TaskNotificationEntry> createState() =>
      _TaskNotificationEntryState();
}

class _TaskNotificationEntryState extends ConsumerState<TaskNotificationEntry> {
  bool _opening = false;

  @override
  Widget build(BuildContext context) {
    final unread = ref.watch(inAppTaskNoticesProvider.select(
      (notices) => notices.where((notice) => !notice.isRead).length,
    ));
    if (unread <= 0) return const SizedBox.shrink();
    return TaskNotificationButton(unreadCount: unread, onPressed: _open);
  }

  Future<void> _open() async {
    final origin = ModalRoute.of(context);
    if (_opening || origin?.isCurrent == false) return;
    _opening = true;
    final navigation = ref.read(taskNotificationNavigationProvider);
    final messenger = ScaffoldMessenger.maybeOf(context);
    // Conversation selection can change without changing the chat route.
    var selectionChanged = false;
    final selectionListener = ref.listenManual(
      currentGroupProvider.select((group) => group?.id ?? group),
      (_, __) => selectionChanged = true,
    );
    try {
      final overview = await navigation.loadOverview();
      if (!mounted ||
          overview.isEmpty ||
          selectionChanged ||
          origin?.isCurrent == false) {
        return;
      }
      final selection = await showTaskNotificationCenter(
        context,
        items: [
          for (final (index, row) in overview.indexed)
            taskNotificationItem('$index', row)
        ],
      );
      if (!mounted ||
          selection == null ||
          selectionChanged ||
          origin?.isCurrent == false) {
        return;
      }
      await openTaskNotification(
        context: context,
        ref: ref,
        notice: overview[int.parse(selection.id)].notice,
      );
    } catch (_) {
      if (mounted && !selectionChanged) _showUnavailable(messenger);
    } finally {
      selectionListener.close();
      _opening = false;
    }
  }
}

/// Maps one local notification preview into the shared banner and list layout.
TaskNotificationItem taskNotificationItem(String id, TaskNoticeSummary row) {
  final (:notice, :title, :subject) = row;
  final kind = notice.kind;
  return TaskNotificationItem(
    id: id,
    conversationTitle: title,
    status: switch (kind) {
      InAppTaskNoticeKind.chatCompleted ||
      InAppTaskNoticeKind.personalTaskCompleted =>
        TaskNotificationStatus.completed,
      InAppTaskNoticeKind.chatFailed => TaskNotificationStatus.failed,
      InAppTaskNoticeKind.awaitingConfirmation =>
        TaskNotificationStatus.confirmation,
      InAppTaskNoticeKind.awaitingAnswer => TaskNotificationStatus.question,
    },
    unread: !notice.isRead,
    preview: kind == InAppTaskNoticeKind.personalTaskCompleted
        ? (subject == null ? '个人任务' : '个人任务 · $subject')
        : subject,
  );
}

/// Performs the same ownership check and explicit navigation for both surfaces.
Future<void> openTaskNotification({
  required BuildContext context,
  required WidgetRef ref,
  required InAppTaskNotice notice,
}) async {
  final origin = ModalRoute.of(context);
  if (origin?.isCurrent == false) return;
  final scaffold = Scaffold.maybeOf(context);
  final navigator = Navigator.of(context, rootNavigator: true);
  final messenger = ScaffoldMessenger.maybeOf(context);
  final navigation = ref.read(taskNotificationNavigationProvider);
  var selectionChanged = false;
  final subscription = ref.listenManual(
    currentGroupProvider.select((group) => group?.id ?? group),
    (_, __) => selectionChanged = true,
  );
  try {
    final destination = await navigation.prepare(notice);
    if (!context.mounted ||
        selectionChanged ||
        origin?.isCurrent == false ||
        !navigator.mounted) {
      return;
    }
    if (destination == null) {
      _showUnavailable(messenger);
      return;
    }
    if (scaffold?.isDrawerOpen == true) scaffold!.closeDrawer();
    navigator.popUntil((route) =>
        route.isFirst || route.settings.name == RouteConstant.chatPage);
    if (!await navigation.open(destination)) _showUnavailable(messenger);
  } catch (_) {
    if (context.mounted && !selectionChanged) _showUnavailable(messenger);
  } finally {
    subscription.close();
  }
}

void _showUnavailable(ScaffoldMessengerState? messenger) {
  if (messenger?.mounted != true) return;
  messenger!.showSnackBar(const SnackBar(content: Text('这条通知暂时无法打开')));
}
