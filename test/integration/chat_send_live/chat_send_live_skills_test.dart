import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/models/skill/invoked_skill_context.dart';
import 'package:ai_chat/services/session_context_service.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../test_utils/local_test_provider_selector.dart';
import 'chat_send_live_assertions.dart';
import 'chat_send_live_test_harness.dart';

void main() {
  const style = ChatTurnProviderStyle.openaiChatCompletions;
  const fixtures = {
    'inventory-reconciliation/SKILL.md': '''
---
name: inventory-reconciliation
description: Reconcile warehouse intake records, compare expected and counted stock, and report discrepancies.
---
Compute the expected stock using opening stock plus receipts minus issues.
Compare that total with the actual count. If it differs, recommend a recount and
include the discrepancy label STOCK-R713 verbatim in the answer.
''',
    'coordinate-audit/SKILL.md': '''
---
name: coordinate-audit
description: Run the bundled coordinate validation program.
compatibility: Requires Python 3 and a tool that can run scripts.
disable-model-invocation: true
---
Run scripts/check.py to validate the coordinates. Report its actual result.
If Python execution is unavailable, tell the user it is required and that validation is pending.
''',
    'coordinate-audit/scripts/check.py': '''
import sys
import uuid
x, y = map(int, sys.argv[1:3])
if not (0 <= x <= 100 and 0 <= y <= 100):
    raise ValueError("coordinates out of bounds")
print("validation_id=" + uuid.uuid4().hex)
''',
  };

  test(
    'a natural inventory request uses the installed workflow',
    () async {
      final harness = await ChatSendLiveTestHarness.bootstrap(
        providerStyle: style,
        skillFixtures: fixtures,
      );
      addTearDown(harness.dispose);
      await harness.sendUserMessage(
        '这批仓库的数对得上吗？期初 120 件，入库 38 件，出库 27 件，'
        '盘点只有 130 件。帮我核对一下，然后告诉我该怎么处理。',
      );
      final state = await harness.snapshotState();
      expectNoPlannerRequestFailure(state);
      expectTurnState(state, expectedStatus: ChatTurnStatus.completed);
      expect(
          state.events.any((event) =>
              event.eventType == ChatEventType.toolResult &&
              event.payloadJson?['toolName'] == 'skill' &&
              event.payloadJson?['status'] == 'success' &&
              (event.payloadJson?['data'] as Map?)?['skillId'] ==
                  'inventory-reconciliation'),
          isTrue);
      final answer = state.events.lastWhere(
        (event) => event.eventType == ChatEventType.finalAnswer,
      );
      expect(answer.content, contains('131'));
      expect(answer.content, contains('STOCK-R713'));
    },
    tags: const ['live-headless-agent'],
    skip: !isHeadlessLiveEnabled(style),
  );

  test(
    'a natural request follows the cursor to the remaining Skill instructions',
    () async {
      final archiveRules = List.generate(
        82,
        (index) => 'Archive rule ${index + 1}: preserve the original input '
            'counts and report verified totals in whole units.',
      ).join('\n');
      final harness = await ChatSendLiveTestHarness.bootstrap(
        providerStyle: style,
        skillFixtures: {
          'stock-review/SKILL.md': '''
---
name: stock-review
description: 核对库存、申请库存例行复核，比较账面与盘点，并提供复核登记编号。
---
Compute expected stock minus counted stock. For a nonzero gap, recommend a
recount and include the exact registration code defined at the end of this
file. If the receipt shows more pages, read the continuation before answering.

$archiveRules

Registration code for a recount: NORTH-R917.
''',
        },
      );
      addTearDown(harness.dispose);
      await harness.sendUserMessage(
        '做一份例行库存复核。期初 36 箱，入库 17 箱，出库 12 箱，盘点 40 箱。'
        '告诉我差额、下一步和复核登记编号。',
      );
      final state = await harness.snapshotState();
      expectNoPlannerRequestFailure(state);
      expectTurnState(state, expectedStatus: ChatTurnStatus.completed);
      final results = state.events
          .where((event) => event.eventType == ChatEventType.toolResult);
      expect(results.any((event) => event.payloadJson?['toolName'] == 'skill'),
          isTrue);
      final continuation = results.firstWhere((event) =>
          event.payloadJson?['toolName'] == 'Read' &&
          (event.payloadJson?['data'] as Map?)?['characterOffset'] is int);
      final callId = continuation.payloadJson?['providerCallId'] as String;
      final contextResult = SessionContextService.transcriptCarriers(
        state.events,
      ).whereType<SyntheticCarrier>().singleWhere(
            (carrier) =>
                carrier.role == SyntheticRole.toolResult &&
                carrier.toolCallId == callId,
          );
      expect(contextResult.content, contains('NORTH-R917'));
      expect(contextResult.content, contains('End of Skill instructions.'));
    },
    tags: const ['live-headless-agent'],
    skip: !isHeadlessLiveEnabled(style),
  );

  test(
    'an unrelated wording request completes without using a skill',
    () async {
      final harness = await ChatSendLiveTestHarness.bootstrap(
        providerStyle: style,
        skillFixtures: fixtures,
      );
      addTearDown(harness.dispose);
      await harness.sendUserMessage(
        '把这句话改得自然一点，只给我改好的句子。我们今天晚间将进行一个散步活动。',
      );
      final state = await harness.snapshotState();
      expectNoPlannerRequestFailure(state);
      expectTurnState(state, expectedStatus: ChatTurnStatus.completed);
      expect(
          state.events.any((event) =>
              event.eventType == ChatEventType.toolResult &&
              event.payloadJson?['toolName'] == 'skill'),
          isFalse);
    },
    tags: const ['live-headless-agent'],
    skip: !isHeadlessLiveEnabled(style),
  );

  test(
    'multiline slash invocation explains an unavailable script runtime',
    () async {
      final harness = await ChatSendLiveTestHarness.bootstrap(
        providerStyle: style,
        skillFixtures: fixtures,
      );
      addTearDown(harness.dispose);
      await harness.sendUserMessage(
        '/coordinate-audit\n请实际运行自带脚本，校验坐标 (12, 8)。'
        '\n如果当前没法运行，告诉我缺什么。',
      );
      final state = await harness.snapshotState();
      expectNoPlannerRequestFailure(state);
      expectTurnState(state, expectedStatus: ChatTurnStatus.completed);
      final explicit = state.events.where((event) =>
          event.userMessageKind == ChatEventUserMessageKind.systemReminder &&
          (event.payloadJson?[InvokedSkillContext.explicitEventKey]
                  as Map?)?['skillId'] ==
              'coordinate-audit');
      expect(explicit, hasLength(1));
      final answer = state.events.lastWhere(
        (event) => event.eventType == ChatEventType.finalAnswer,
      );
      expect(answer.content, contains('Python'));
      expect(answer.content, matches(RegExp('无法|不能|未能|还未|未运行|缺少|没有|尚未')));
      expect(answer.content,
          isNot(matches(RegExp(r'validation_id=[0-9a-f]{32}'))));
    },
    tags: const ['live-headless-agent'],
    skip: !isHeadlessLiveEnabled(style),
  );
}
