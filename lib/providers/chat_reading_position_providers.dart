import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/chat_message.dart';
import '../models/response/message_content_type.dart';
import '../models/tool/tool_result.dart';
import '../services/turn_delivery.dart';
import '../repositories/chat_recovery_repository.dart';
import 'chat_collection_providers.dart';
import 'chat_dependency_providers.dart';
import 'chat_ui_providers.dart'
    show chatHistoryTargetProvider, scrollToBottomButtonVisibleProvider;
import 'task_notifications.dart';

/// Persist a message anchor, independent of screen size and dynamic row heights.
final chatReadingPositionProvider = Provider<ChatReadingPosition>((ref) {
  return ChatReadingPosition(ref, ref.watch(chatRecoveryRepositoryProvider));
});

/// Mobile and desktop chat readers publish app visibility to result delivery.
final chatReaderForegroundProvider = StateProvider<bool>((ref) => true);

/// The mounted chat route answers visibility checks even between two frames.
final chatReaderSurfaceProvider = Provider<ChatReaderSurface>(
  (ref) => ChatReaderSurface(),
);

class ChatReaderSurface {
  bool Function()? _visible;
  bool _hasMounted = false;

  bool get isVisible => _visible?.call() ?? !_hasMounted;

  /// Binds a mounted reader and returns a callback that only detaches it.
  void Function() attach(bool Function() visible) {
    _hasMounted = true;
    _visible = visible;
    return () {
      if (identical(_visible, visible)) _visible = null;
    };
  }
}

/// The latest delivered result this conversation's reader has yet to open.
final unreadConversationResultIdProvider =
    StateProvider.autoDispose.family<int?, int>((ref, groupId) {
  final value = ref
      .watch(chatRecoveryRepositoryProvider)
      .read(groupId, 'reading')?['unreadResultId'];
  return value is int ? value : null;
});

/// Per-conversation scroll anchors and the last known answer on leaving bottom.
class ChatReadingPosition {
  ChatReadingPosition(this._ref, this._storage);
  final Ref _ref;
  final ChatRecoveryRepository _storage;

  /// Returns null when the reader was following the newest response.
  int? get(int groupId) {
    final id = _storage.read(groupId, 'reading')?['anchor'];
    return id is int ? id : null;
  }

  /// True only while the reader can see newly appended rows in this chat.
  bool isFollowingLatest(int groupId) =>
      _ref.read(currentGroupProvider)?.id == groupId &&
      _ref.read(chatReaderForegroundProvider) &&
      _ref.read(chatReaderSurfaceProvider).isVisible &&
      _ref.read(readingWindowProvider) == null &&
      _ref.read(chatHistoryTargetProvider) == null &&
      !_ref.read(scrollToBottomButtonVisibleProvider) &&
      get(groupId) == null;

  /// Keep the result watermark stable when the user scrolls through history.
  void save(int groupId, int? messageId) {
    final unread = _ref.read(unreadConversationResultIdProvider(groupId));
    if (messageId == null) {
      _storage.write(groupId, 'reading',
          unread == null ? null : {'unreadResultId': unread});
      return;
    }
    final previous = _storage.read(groupId, 'reading');
    _storage.write(groupId, 'reading', {
      'anchor': messageId,
      'lastResult': previous?['lastResult'] ??
          _latestResult(_ref.read(messagesForGroupProvider(groupId))),
      if (unread != null) 'unreadResultId': unread,
    });
  }

  /// Mark durable results delivered while the reader is elsewhere.
  void noteDeliveredResult(int groupId, ChatMessage result) {
    if (!_isResult(result)) return;
    if (isFollowingLatest(groupId)) return;
    final provider = unreadConversationResultIdProvider(groupId);
    final id = result.id!;
    if (id <= (_ref.read(provider) ?? 0)) return;
    _storage.write(groupId, 'reading', {
      ...?_storage.read(groupId, 'reading'),
      'unreadResultId': id,
    });
    _ref.read(provider.notifier).state = id;
  }

  /// A late navigation cannot acknowledge a newer result in the same group.
  void acknowledgeResult(int groupId, int messageId) {
    final provider = unreadConversationResultIdProvider(groupId);
    if (_ref.read(provider) != messageId) return;
    final previous = _storage.read(groupId, 'reading');
    final remaining = <String, dynamic>{...?previous}..remove('unreadResultId');
    if (remaining['anchor'] is int) remaining['lastResult'] = messageId;
    _storage.write(groupId, 'reading', remaining.isEmpty ? null : remaining);
    _ref.read(provider.notifier).state = null;
    _ref
        .read(inAppTaskNoticesProvider.notifier)
        .markResultRead(groupId, messageId);
  }

  /// Ignore intermediate progress, previews, failed answers and older pages.
  bool hasNewResult(int groupId, List<ChatMessage> messages) =>
      newResultId(groupId, messages) != null;

  /// Latest result beyond the conversation's reading watermark.
  int? newResultId(int groupId, List<ChatMessage> messages) {
    final unread = _ref.read(unreadConversationResultIdProvider(groupId));
    if (unread != null) return unread;
    final previous = _storage.read(groupId, 'reading')?['lastResult'];
    if (previous is! int) return null;
    final latest = _latestResult(messages);
    return latest > previous ? latest : null;
  }

  int _latestResult(List<ChatMessage> messages) {
    for (final message in messages.reversed) {
      if (_isResult(message)) return message.id!;
    }
    return 0;
  }

  bool _isResult(ChatMessage message) {
    final payload = message.payloadJson;
    return message.isAssistant &&
        message.status == MessageStatus.completed &&
        message.id != null &&
        payload != null &&
        (payload['isFinalAnswer'] == true ||
            (message.contentType == MessageContentType.toolResult &&
                TurnDelivery.hasDisplayableResult(
                    ToolResult.fromJson(payload))));
  }
}
