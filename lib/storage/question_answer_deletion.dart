import '../models/chat_event.dart';
import '../models/chat_message.dart';
import '../models/chat_turn.dart';
import '../models/response/message_content_type.dart';

/// The scope shared by the timeline affordance and both local stores.
bool isPlainQuestionAndAnswer(ChatMessage question, ChatMessage answer) {
  final turnId = answer.payloadJson?['agentTurnId'];
  final finalAnswer = answer.payloadJson?['isFinalAnswer'];
  return question.id != null &&
      answer.id != null &&
      question.id != answer.id &&
      question.isUser &&
      answer.isAssistant &&
      question.contentType == MessageContentType.plainText &&
      answer.contentType == MessageContentType.plainText &&
      answer.status == MessageStatus.completed &&
      (turnId == null
          ? finalAnswer == null
          : turnId is int && finalAnswer == true);
}

/// A simple turn has one persisted user input and one completed answer.
/// A continuation, steer, approval or tool chain cannot be split here.
bool ownsPlainQuestionAndAnswer({
  required ChatTurn turn,
  required List<ChatEvent> events,
  required int groupId,
  required int questionId,
  required ChatMessage answer,
}) {
  if (turn.groupId != groupId ||
      turn.id != answer.payloadJson?['agentTurnId'] ||
      turn.status != ChatTurnStatus.completed ||
      turn.toolCallCount != 0 ||
      turn.finalResponseText != answer.text) {
    return false;
  }
  var opening = false;
  var finished = false;
  for (final event in events) {
    if (event.groupId != groupId || event.turnId != turn.id) return false;
    switch (event.eventType) {
      case ChatEventType.userMessage:
        if (event.userMessageKind == ChatEventUserMessageKind.systemReminder) {
          continue;
        }
        if (opening ||
            finished ||
            event.userMessageKind != ChatEventUserMessageKind.start ||
            event.payloadJson?['messageId'] != questionId) {
          return false;
        }
        opening = true;
      case ChatEventType.finalAnswer:
        if (!opening ||
            finished ||
            event.isFailedAnswer ||
            event.content != answer.text) {
          return false;
        }
        finished = true;
      case ChatEventType.assistantReasoningDelta:
      case ChatEventType.assistantTextDelta:
      case ChatEventType.assistantTextFinal:
      case ChatEventType.assistantTurnSnapshot:
        break;
      case ChatEventType.turnStatus:
        if (event.payloadJson?['continuedFromMessageId'] != null) return false;
      default:
        return false;
    }
  }
  return opening && finished;
}

/// Persisted phases that can still own a run or an interaction checkpoint.
const unfinishedTurnStatuses = [
  'running',
  'awaitingToolConfirmation',
  'awaitingUserInteraction',
];
