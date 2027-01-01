import 'chat/chat_attachment.dart';

/// Durable handoff state for one request sent through the personal assistant.
enum AssistantTaskRequestState {
  queued,
  dispatched,
  interrupted,
}

/// A delegated task and its most recent request within its execution chat.
class AssistantTask {
  const AssistantTask({
    required this.id,
    required this.assistantGroupId,
    required this.groupId,
    required this.title,
    required this.requestState,
    required this.latestRequestId,
    required this.latestPrompt,
    this.latestAttachments = const <ChatAttachment>[],
    this.latestTurnId,
  });

  /// Stable task identifier used by later requests to the assistant.
  final int id;

  /// Local assistant conversation that owns this task.
  final int assistantGroupId;

  /// Independent conversation where the delegated task runs.
  final int groupId;

  /// Task title, independent of renames to the execution conversation.
  final String title;

  /// Handoff status of the latest request. Execution status belongs to its turn.
  final AssistantTaskRequestState requestState;

  /// Stable identifier of the most recent request accepted for this task.
  final int latestRequestId;

  /// Input saved for inspection if handoff was interrupted.
  final String latestPrompt;

  /// Attachments forwarded with the latest request (images and documents).
  final List<ChatAttachment> latestAttachments;

  /// Exact initial execution turn for the latest dispatched request.
  final int? latestTurnId;
}
