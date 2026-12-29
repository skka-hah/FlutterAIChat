import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

int _localQuestionCount(ChatMessage? message) {
  final questions = message?.payloadJson?['questions'];
  return message?.id != null && questions is List ? questions.length : 0;
}

int _backendCount(ChatBackendPendingInteraction interaction) =>
    interaction.questions.isEmpty ? 1 : interaction.questions.length;

/// The drawer and composer count individual questions and authorizations,
/// while the original request remains the unit of submission.
int countPendingDecisions({
  ChatMessage? question,
  bool toolConfirmation = false,
  List<ChatBackendPendingInteraction> backend = const [],
}) =>
    _localQuestionCount(question) +
    (toolConfirmation ? 1 : 0) +
    backend.fold<int>(0, (total, item) => total + _backendCount(item));

/// A request in the current conversation. Each of its pages is one decision.
/// Only structured questions own a saved answer draft.
class PendingDecisionBatch {
  PendingDecisionBatch._question(ChatMessage message)
      : key = message.id!,
        count = _localQuestionCount(message),
        question = message,
        confirmation = null,
        backend = null;

  PendingDecisionBatch._confirmation(PendingToolConfirmation value)
      : key = ('confirmation', value.message.id ?? value.message.timestamp),
        count = 1,
        question = null,
        confirmation = value,
        backend = null;

  PendingDecisionBatch._backend(ChatBackendPendingInteraction interaction)
      : key = interaction.reference.presentationKey,
        count = _backendCount(interaction),
        question = null,
        confirmation = null,
        backend = interaction;

  /// Message ID or session-bound remote identity, never a list index.
  final Object key;
  final int count;
  final ChatMessage? question;
  final PendingToolConfirmation? confirmation;
  final ChatBackendPendingInteraction? backend;
}

/// Retain the authority of the existing timeline projection for local actions.
/// In particular, never offer a confirmation again from paginated history.
final pendingDecisionBatchesProvider = Provider((ref) {
  final groupId = ref.watch(currentGroupProvider.select((group) => group?.id));
  final question = ref.watch(activeAskUserQuestionMessageProvider);
  final confirmation = ref.watch(activePendingToolConfirmationProvider);
  return [
    if (question != null && _localQuestionCount(question) > 0)
      PendingDecisionBatch._question(question),
    if (confirmation != null &&
        ref.watch(chatBackendCapabilitiesProvider).canConfirmTools)
      PendingDecisionBatch._confirmation(confirmation),
    if (groupId != null)
      for (final interaction in ref.watch(
        chatBackendPendingInteractionsForSessionProvider(groupId),
      ))
        PendingDecisionBatch._backend(interaction),
  ];
});

/// Number of pages an explicit tap on the current conversation's chip opens.
final pendingDecisionCountProvider = Provider<int>((ref) => ref
    .watch(pendingDecisionBatchesProvider)
    .fold(0, (total, request) => total + request.count));

/// Closing a conversation or resolving its last request dismisses the panel.
/// Answer drafts are keyed separately and survive switching conversations.
final pendingDecisionExpandedProvider = StateProvider.autoDispose<bool>((ref) {
  ref.watch(currentGroupProvider.select((group) => group?.id));
  ref.watch(pendingDecisionCountProvider.select((count) => count > 0));
  return false;
});

/// Allow the last line of the timeline to scroll above the nonmodal panel.
final pendingDecisionHeightProvider = StateProvider.autoDispose<double>((ref) {
  ref.watch(pendingDecisionExpandedProvider);
  return 0;
});
