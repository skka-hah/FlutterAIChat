import 'model_tool_call.dart';
import '../chat_turn.dart';

/// A provider call excluded from execution, paired with its machine-readable
/// reason for a matching "not executed" result in the transcript.
typedef SkippedToolCall = ({ModelToolCall call, String reason});

/// Normalized provider decision for one model turn before tool execution.
///
/// A single provider turn may contain both visible assistant text and one or
/// more tool calls. `assistantMessage` therefore represents intermediate-capable
/// model output, not only a final answer.
class ModelTurnDecision {
  final List<ModelToolCall> toolCalls;

  /// Distinct provider calls omitted from [toolCalls] during validation.
  /// They still belong to the original assistant snapshot.
  final List<SkippedToolCall> skippedToolCalls;
  final String? assistantMessage;

  /// Provider-returned reasoning/thinking text that is safe to show in the UI.
  ///
  /// This is not a request configuration knob. It only carries reasoning that
  /// the provider already returned in a readable form.
  final String? visibleReasoning;

  /// Planner diagnostic code preserved when compatibility layers translate
  /// legacy planner actions into provider-native decisions.
  final String? diagnosticCode;

  /// Provider-specific continuation state preserved across tool loops.
  final Map<String, dynamic> providerState;

  /// Runtime provider style used for this decision.
  final ChatTurnProviderStyle? providerStyle;

  /// Runtime model name used when requesting this decision.
  final String? modelName;

  /// Whether the provider considers this turn terminal for planner purposes.
  ///
  /// Terminal means no additional planner loop is required from this decision;
  /// it does not imply that `assistantMessage` is the final user-facing answer.
  final bool isTerminal;

  const ModelTurnDecision({
    required this.toolCalls,
    this.skippedToolCalls = const [],
    required this.assistantMessage,
    this.visibleReasoning,
    this.diagnosticCode,
    required this.providerState,
    this.providerStyle,
    this.modelName,
    required this.isTerminal,
  });

  ModelTurnDecision copyWith({
    List<ModelToolCall>? toolCalls,
    List<SkippedToolCall>? skippedToolCalls,
    String? assistantMessage,
    String? visibleReasoning,
    String? diagnosticCode,
    Map<String, dynamic>? providerState,
    ChatTurnProviderStyle? providerStyle,
    String? modelName,
    bool? isTerminal,
  }) {
    return ModelTurnDecision(
      toolCalls: toolCalls ?? this.toolCalls,
      skippedToolCalls: skippedToolCalls ?? this.skippedToolCalls,
      assistantMessage: assistantMessage ?? this.assistantMessage,
      visibleReasoning: visibleReasoning ?? this.visibleReasoning,
      diagnosticCode: diagnosticCode ?? this.diagnosticCode,
      providerState: providerState ?? this.providerState,
      providerStyle: providerStyle ?? this.providerStyle,
      modelName: modelName ?? this.modelName,
      isTerminal: isTerminal ?? this.isTerminal,
    );
  }
}
