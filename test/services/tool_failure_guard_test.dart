import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/services/session_runtime_marker_service.dart';
import 'package:ai_chat/services/tool_failure_guard.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const tool = 'share_result';
  final turn = ChatTurn(
    id: 1,
    groupId: 5,
    userInput: 'Prepare an example',
    status: ChatTurnStatus.running,
  );

  ChatEvent event(ChatEventType type, {ToolResult? result}) => ChatEvent(
        turnId: 1,
        groupId: 5,
        sequence: 0,
        eventType: type,
        payloadJson: result?.toJson(),
      );
  final boundary = event(ChatEventType.turnStatus);

  ChatEvent failure(String code) => event(
        ChatEventType.toolError,
        result: ToolResult(
          toolName: tool,
          status: ToolExecutionStatus.failure,
          errorMessage: code,
        ),
      );

  test('preserves two failed decisions across compaction', () {
    final failed = failure('invalid_example_input');
    final original = ToolFailureGuard.from(
      turn,
      [boundary, failed, boundary, failed],
    );
    expect(original.pauses(tool), isFalse);
    final continued = turn.copyWith(
      providerStateJson: {
        SessionRuntimeMarkerService.runtimeContextKey: {
          ToolFailureGuard.runtimeKey: original.toContinuation(),
        },
      },
    );
    expect(ToolFailureGuard.from(continued, []).pauses(tool), isFalse);
    expect(ToolFailureGuard.from(continued, [boundary, failed]).pauses(tool),
        isTrue);
  });

  test('cancellation, policy rejection and unexecuted calls are not failures',
      () {
    final failed = failure('invalid_example_input');
    final ignoredOutcomes = [
      failure('tool_cancelled'),
      failure('tool_blocked'),
      failure('tool_not_executed'),
      event(
        ChatEventType.toolResult,
        result: const ToolResult(
          toolName: tool,
          status: ToolExecutionStatus.success,
          data: {'shareStatus': 'dismissed'},
        ),
      ),
    ];
    final transcript = [
      boundary,
      failed,
      boundary,
      failed,
      for (final ignored in ignoredOutcomes) ...[boundary, ignored],
    ];
    expect(ToolFailureGuard.from(turn, transcript).pauses(tool), isFalse);
    expect(
      ToolFailureGuard.from(turn, [...transcript, boundary, failed])
          .pauses(tool),
      isTrue,
    );
  });
}
