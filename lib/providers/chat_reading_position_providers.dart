import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/chat_message.dart';
import '../models/response/message_content_type.dart';
import '../models/tool/tool_result.dart';
import '../services/turn_delivery.dart';
import '../repositories/chat_recovery_repository.dart';
import 'chat_collection_providers.dart';
import 'chat_dependency_providers.dart';

/// Persist a message anchor, independent of screen size and dynamic row heights.
final chatReadingPositionProvider = Provider<ChatReadingPosition>((ref) {
  return ChatReadingPosition(ref, ref.watch(chatRecoveryRepositoryProvider));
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

  /// Keep the result watermark stable when the user scrolls through history.
  void save(int groupId, int? messageId) {
    if (messageId == null) {
      _storage.write(groupId, 'reading', null);
      return;
    }
    final previous = _storage.read(groupId, 'reading');
    _storage.write(groupId, 'reading', {
      'anchor': messageId,
      'lastResult': previous?['lastResult'] ??
          _latestResult(_ref.read(messagesForGroupProvider(groupId))),
    });
  }

  /// Ignore intermediate progress, previews, failed answers and older pages.
  bool hasNewResult(int groupId, List<ChatMessage> messages) {
    final previous = _storage.read(groupId, 'reading')?['lastResult'];
    return previous is int && _latestResult(messages) > previous;
  }

  int _latestResult(List<ChatMessage> messages) {
    for (final message in messages.reversed) {
      if (!message.isAssistant ||
          message.status != MessageStatus.completed ||
          message.id == null) {
        continue;
      }
      final payload = message.payloadJson;
      if (payload == null) continue;
      if (payload['isFinalAnswer'] == true ||
          (message.contentType == MessageContentType.toolResult &&
              TurnDelivery.hasDisplayableResult(
                  ToolResult.fromJson(payload)))) {
        return message.id!;
      }
    }
    return 0;
  }
}
