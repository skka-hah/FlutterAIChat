import 'package:ai_chat/models/chat/active_turn_status_presentation.dart';
import 'package:ai_chat/models/chat/assistant_turn_block.dart';
import 'package:ai_chat/models/chat/turn_presentation.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/services/chat_backends/chat_backend_contract.dart';
import 'package:flutter/widgets.dart';

/// Stable description for a single rendered timeline row.
enum ChatTimelineItemType {
  contextBoundary,
  userBubble,
  assistantBlock,
  processGroup,
  backendQuestion,
}

/// UI-facing item model used to decouple timeline structure from widget instances.
class ChatTimelineItem {
  /// Stable row identity used to preserve row state across parent rebuilds.
  final String stableKey;

  /// Determines which row renderer path is used.
  final ChatTimelineItemType type;

  /// User message for anchor bubble rows.
  final ChatMessage? userMessage;

  /// Source system marker message for non-bubble timeline dividers.
  final ChatMessage? boundaryMessage;

  /// Source assistant message that produced the current block when available.
  final ChatMessage? sourceMessage;

  /// All messages from the current segment so tool previews can resolve context.
  final List<ChatMessage> sourceMessages;

  /// Local tool results for this answer, including those before a steer.
  /// Retain the visible segment separately for editing and row ownership.
  final List<ChatMessage>? turnResults;

  /// Assistant block payload for assistant rows.
  final AssistantTurnBlock? block;

  /// Presentation-only group. Never written back as an assistant message.
  final TurnProcess? process;

  /// Disclosure identity stays stable when a preview becomes a final answer.
  final String? processId;

  /// A live backend question presented at the tail of the same timeline.
  final ChatBackendPendingInteraction? backendQuestion;

  /// Optional unified running status appended under the active anchor row.
  final ActiveTurnStatusPresentation? activeStatus;

  /// Stable anchor key used to measure inline status visibility in the viewport.
  final Key? statusAnchorKey;

  /// Optional row-level key used for transient viewport measurements such as
  /// send-time pinning and latest-tail inset shrink calculations.
  final Key? rowAnchorKey;

  /// Whether the inline status should stay laid out but visually hidden because
  /// the floating host is currently active.
  final bool hideInlineStatus;

  const ChatTimelineItem({
    required this.stableKey,
    required this.type,
    this.userMessage,
    this.boundaryMessage,
    this.sourceMessage,
    this.sourceMessages = const [],
    this.turnResults,
    this.block,
    this.process,
    this.processId,
    this.backendQuestion,
    this.activeStatus,
    this.statusAnchorKey,
    this.rowAnchorKey,
    this.hideInlineStatus = false,
  });
}

/// Resolve the original message for a projected block, including grouped tools.
ChatMessage? resolveTimelineSource(
  List<ChatMessage> messages,
  AssistantTurnBlock block,
) {
  final payload = block.payload;
  final sourceMessageId = payload?['sourceMessageId'];
  if (sourceMessageId is int) {
    return messages
        .where((message) => message.id == sourceMessageId)
        .firstOrNull;
  }

  return messages
      .where((message) => message.timestamp == block.createdAt)
      .firstOrNull;
}
