import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/chat_group.dart';
import '../storage/local_chat_history.dart';
import 'chat_history_providers.dart';
import 'chat_providers.dart';
import 'chat_reading_position_providers.dart';
import 'pending_decision_providers.dart';
import 'task_notifications.dart';

/// One row of the inbox, with a local preview obtained on demand.
typedef TaskNoticeSummary = ({
  InAppTaskNotice notice,
  String title,
  String? subject,
});

/// A notice checked against its persisted conversation and turn.
typedef TaskNoticeDestination = ({InAppTaskNotice notice, ChatGroup group});

final taskNotificationNavigationProvider =
    Provider<TaskNotificationNavigation>(TaskNotificationNavigation.new);

/// Resolves inbox records through the existing conversation navigation paths.
class TaskNotificationNavigation {
  TaskNotificationNavigation(this._ref);

  final Ref _ref;

  /// Freezes one ordered list for display without changing its read state.
  Future<List<TaskNoticeSummary>> loadOverview() async {
    final notices = _ref.read(inAppTaskNoticesProvider);
    return Future.wait(notices.map(loadSummary));
  }

  /// Resolves the same compact preview for a live banner or an inbox row.
  Future<TaskNoticeSummary> loadSummary(InAppTaskNotice notice) async {
    final cached = _ref
        .read(groupsProvider)
        .where((group) => group.id == notice.groupId)
        .firstOrNull;
    String? title = cached?.title;
    String? subject;
    try {
      final storage = _ref.read(databaseProvider);
      title ??= (await storage.getGroupById(notice.groupId))?.title;
      final turn = await storage.getTurn(notice.turnId);
      if (turn?.groupId == notice.groupId) {
        subject = turn?.userInput.trim().replaceAll(RegExp(r'\s+'), ' ');
      }
    } catch (_) {
      // A temporarily unavailable preview does not hide the notice.
    }
    return (
      notice: notice,
      title: title ?? '会话',
      subject: subject == null || subject.isEmpty
          ? null
          : String.fromCharCodes(subject.runes.take(88)),
    );
  }

  /// Checks exact ownership and checkpoint state before the UI moves routes.
  Future<TaskNoticeDestination?> prepare(InAppTaskNotice notice) async {
    if (!_isListed(notice)) return null;
    final storage = _ref.read(databaseProvider);
    final group = await storage.getGroupById(notice.groupId);
    final turn = await storage.getTurn(notice.turnId);
    final expected = notice.kind.expectedStatus;
    if (group == null ||
        !group.isLocal ||
        turn?.groupId != notice.groupId ||
        turn?.status != expected) {
      _retire(notice);
      return null;
    }

    final messageId = notice.messageId;
    if (messageId != null) {
      if (storage is! LocalChatHistory) return null;
      final window = await storage.historyWindow(
        notice.groupId,
        aroundMessageId: messageId,
        limit: 1,
      );
      final source = window?.messages
          .where((row) =>
              row.id == messageId &&
              row.isAssistant &&
              row.payloadJson?['agentTurnId'] == notice.turnId)
          .singleOrNull;
      if (source == null ||
          notice.kind.requiresInput &&
              !await _ref.read(chatTurnRepositoryProvider).isPendingInteraction(
                    groupId: notice.groupId,
                    turnId: notice.turnId,
                    expected: expected,
                    source: source,
                  )) {
        _retire(notice);
        return null;
      }
    }
    return _isListed(notice) ? (notice: notice, group: group) : null;
  }

  /// Opens the exact receipt and records that notice as read after navigation.
  Future<bool> open(TaskNoticeDestination destination) async {
    final (:notice, :group) = destination;
    if (!_isListed(notice)) return false;
    final messageId = notice.messageId;
    if (messageId != null && !notice.kind.requiresInput) {
      if (!await _ref
          .read(chatHistoryLocatorProvider)
          .openMessage(group, messageId)) {
        return false;
      }
      _ref
          .read(chatReadingPositionProvider)
          .acknowledgeResult(notice.groupId, messageId);
    } else {
      await _ref.read(chatControllerProvider).selectGroup(group);
      if (_ref.read(currentGroupProvider)?.id != notice.groupId) return false;
      if (notice.kind.requiresInput) {
        if (_ref.read(pendingDecisionCountProvider) <= 0 ||
            await prepare(notice) == null) {
          return false;
        }
        if (_ref.read(currentGroupProvider)?.id != notice.groupId) return false;
        _ref.read(pendingDecisionExpandedProvider.notifier).state = true;
      }
    }
    _ref.read(inAppTaskNoticesProvider.notifier).markRead(notice);
    return true;
  }

  bool _isListed(InAppTaskNotice notice) => _ref
      .read(inAppTaskNoticesProvider)
      .any((entry) => entry.key == notice.key);

  void _retire(InAppTaskNotice notice) =>
      _ref.read(inAppTaskNoticesProvider.notifier).dismiss(notice);
}
