import 'package:ai_chat/models/agent/chat_turn_step.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:flutter_test/flutter_test.dart';

import 'chat_send_live_test_harness.dart';

void main() {
  test('snapshot includes only adjacent continuations of the same request',
      () async {
    ChatTurn turn(int id,
            {int group = 1, String text = 'query', bool compacted = true}) =>
        ChatTurn(
            id: id,
            groupId: group,
            userInput: text,
            status: ChatTurnStatus.completed,
            stopReason: compacted ? 'auto_compacted_continue' : null);
    Future<List<String?>> calls(List<ChatTurn> turns,
        {bool fresh = false, int input = 7}) async {
      final (steps, events) = await latestRequestLedger(
        groupId: 1,
        turns: turns,
        readSteps: (id) async => [
          ChatTurnStep(
            turnId: id,
            stepIndex: 0,
            toolName: 'web_search',
            providerCallId: 'call_$id',
            toolArgsJson: const {},
            status: ChatTurnStepStatus.completed,
          )
        ],
        readEvents: (id) async {
          final start = id == 1 || fresh;
          return [
            ChatEvent(
              turnId: id,
              groupId: 1,
              sequence: 1,
              role: MessageRole.user,
              eventType:
                  start ? ChatEventType.userMessage : ChatEventType.turnStatus,
              payloadJson: start
                  ? {'userMessageKind': 'start', 'messageId': 7}
                  : {'continuedFromMessageId': input},
            )
          ];
        },
      );
      expect(events.map((e) => e.turnId), steps.map((s) => s.turnId));
      return steps.map((s) => s.providerCallId).toList();
    }

    final last = turn(3, compacted: false);
    expect(
        await calls([turn(1), turn(2), last]), ['call_1', 'call_2', 'call_3']);
    expect(await calls([turn(1), last], fresh: true), ['call_3']);
    expect(await calls([turn(1), last], input: 8), ['call_3']);
    for (final boundary in [
      turn(2, group: 2),
      turn(2, text: 'other'),
      turn(2, compacted: false)
    ]) {
      expect(await calls([turn(1), boundary, last]), ['call_3']);
    }
  });
}
