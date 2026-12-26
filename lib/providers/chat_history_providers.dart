import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/chat_group.dart';
import '../storage/local_chat_history.dart';
import 'chat_providers.dart';

/// Title filtering stays synchronous. Only the active literal body query
/// continues scanning local messages after the user pauses typing.
final chatHistorySearchProvider = FutureProvider.autoDispose
    .family<List<HistoryHit>, String>((ref, query) async {
  final groups = ref.watch(groupsProvider);
  var cancelled = false;
  ref.onDispose(() => cancelled = true);
  await Future<void>.delayed(const Duration(milliseconds: 180));
  if (cancelled) return [];
  final storage = ref.read(databaseProvider);
  if (storage is! LocalChatHistory) return [];
  return storage.searchBodies(groups, query, cancelled: () => cancelled);
});

/// Shared entry for a search hit or a saved reading position.
final chatHistoryLocatorProvider =
    Provider<ChatHistoryLocator>((ref) => ChatHistoryLocator(ref));

/// Coalesces navigation and lets the session coordinator own all history I/O.
class ChatHistoryLocator {
  ChatHistoryLocator(this._ref);
  final Ref _ref;

  /// A restoration may never navigate away from the active group, or override
  /// an explicit user selection. Only an existing message can be highlighted.
  Future<bool> openMessage(ChatGroup group, int messageId,
      {bool restoring = false}) async {
    final groupId = group.id;
    if (groupId == null || group.backendId != localAgentBackendId) return false;
    final selected = _ref.read(currentGroupProvider)?.id == groupId;
    final state = _ref.read(chatHistoryTargetProvider.notifier);
    if (restoring && (!selected || state.state != null)) return false;
    final target = ChatHistoryTarget(groupId, messageId, restoring: restoring);
    state.state = target;
    bool loaded() => _ref
        .read(messagesForGroupProvider(groupId))
        .any((message) => message.id == messageId);
    try {
      if (!selected) {
        await _ref.read(chatControllerProvider).selectGroup(group);
      } else if (!loaded()) {
        await _ref.read(chatControllerProvider).loadMessages();
      }
      if (!identical(state.state, target) ||
          _ref.read(currentGroupProvider)?.id != groupId ||
          !loaded()) {
        return false;
      }
      state.state = ChatHistoryTarget(groupId, messageId,
          restoring: restoring, ready: true);
      return true;
    } finally {
      if (identical(state.state, target)) state.state = null;
    }
  }
}
