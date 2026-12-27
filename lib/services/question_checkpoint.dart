import '../models/agent/chat_turn_step.dart';
import '../models/interaction/ask_user_question_item.dart';
import '../models/interaction/ask_user_question_request.dart';
import '../models/interaction/ask_user_question_response.dart';

/// A single editable form can cover multiple adjacent interaction calls.
/// Only the form uses scoped question IDs. Each call keeps its own provider
/// ID, ledger step and original question IDs in the transcript.
class QuestionCheckpoint {
  QuestionCheckpoint(this.calls);

  /// Individual calls in the same order as the persisted question steps.
  final List<AskUserQuestionRequest> calls;

  /// Restore a grouped form from its contiguous planned interaction steps.
  /// Completed, skipped and different-decision steps are never included.
  static QuestionCheckpoint? restore(
    AskUserQuestionRequest prompt,
    List<ChatTurnStep> steps,
  ) {
    if (steps.isEmpty) return QuestionCheckpoint([prompt]);
    final start = steps.indexWhere((step) => step.id == prompt.stepId);
    if (start < 0) return null;
    final first = steps[start];
    bool belongsToForm(ChatTurnStep step) =>
        step.status == ChatTurnStepStatus.planned &&
        step.turnId == first.turnId &&
        step.providerResponseId == first.providerResponseId &&
        step.toolName == first.toolName;
    // A later sibling must never act as a separate resume handle.
    if (!belongsToForm(first) ||
        (start > 0 && belongsToForm(steps[start - 1]))) {
      return null;
    }
    final group = steps.skip(start).takeWhile(belongsToForm);
    if (group.length == 1) return QuestionCheckpoint([prompt]);
    return QuestionCheckpoint([
      for (final step in group)
        AskUserQuestionRequest.fromJson({
          'questions': step.toolArgsJson['questions'],
          'agentTurnId': step.turnId,
          'stepId': step.id,
          'providerCallId': step.providerCallId,
        }),
    ]);
  }

  /// The first step remains the resume handle for the whole form.
  AskUserQuestionRequest get prompt {
    if (calls.length == 1) return calls.single;
    return AskUserQuestionRequest(
      agentTurnId: calls.first.agentTurnId,
      stepId: calls.first.stepId,
      providerCallId: calls.first.providerCallId,
      questions: [
        for (final call in calls)
          for (final question in call.questions)
            AskUserQuestionItem(
              id: _key(call, question),
              header: question.header,
              question: question.question,
              multiSelect: question.multiSelect,
              options: question.options,
            ),
      ],
    );
  }

  /// Reconstruct exactly one provider call's answers, including explicit skips.
  AskUserQuestionResponse answersFor(
    AskUserQuestionRequest call,
    AskUserQuestionResponse response,
  ) {
    if (calls.length == 1) return response;
    Map<String, T> split<T>(Map<String, T> values) => {
          for (final item in call.questions)
            if (values.containsKey(_key(call, item)))
              item.id: values[_key(call, item)] as T,
        };
    return AskUserQuestionResponse(
      answersByQuestionId: split(response.answersByQuestionId),
      selectedOptionLabelsByQuestionId:
          split(response.selectedOptionLabelsByQuestionId),
      freeTextAnswersByQuestionId: split(response.freeTextAnswersByQuestionId),
    );
  }

  String _key(AskUserQuestionRequest call, AskUserQuestionItem item) =>
      '${call.stepId!}/${item.id}';
}
