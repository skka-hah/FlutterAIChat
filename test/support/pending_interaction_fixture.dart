import 'package:ai_chat/models/agent/chat_turn_step.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/storage/chat_storage.dart';

/// Persist the planned step and request normally written by TurnHarness.
/// The caller projects the returned event or persists [card] independently.
Future<ChatEvent> recordPendingRequest(
  ChatStorage storage,
  ChatMessage card,
  int groupId,
) async {
  final payload = card.payloadJson!;
  final turnId = payload['agentTurnId'] as int;
  final question = card.contentType == MessageContentType.askUserQuestionPrompt;
  final sequence = await storage.getNextEventSequence(turnId);
  final call = payload['providerCallId'] as String? ?? 'call_$sequence';
  final step = await storage.insertTurnStep(ChatTurnStep(
    turnId: turnId,
    stepIndex: sequence,
    providerCallId: call,
    toolName: question ? 'ask_user_question' : payload['toolName'] as String,
    toolArgsJson: question
        ? {'questions': payload['questions']}
        : payload['arguments'] as Map<String, dynamic>,
    status: ChatTurnStepStatus.planned,
  ));
  card.payloadJson = {
    ...payload,
    'stepId': step,
    'providerCallId': call,
    if (!question) ...{
      'status': 'awaitingConfirmation',
      'summary': card.text,
      'requiresConfirmation': true,
    },
  };
  final event = ChatEvent(
    turnId: turnId,
    groupId: groupId,
    sequence: sequence,
    eventType: question
        ? ChatEventType.assistantQuestionPrompt
        : ChatEventType.assistantToolConfirmation,
    role: MessageRole.assistant,
    content: card.text,
    payloadJson: card.payloadJson,
    createdAt: card.timestamp,
  );
  await storage.insertEvent(event);
  return event;
}

/// Seed a complete request, including its timeline projection.
Future<int> insertPendingCard(
  ChatStorage storage,
  ChatMessage card,
  int groupId,
) async {
  await recordPendingRequest(storage, card, groupId);
  return storage.insertMessage(card, groupId);
}
