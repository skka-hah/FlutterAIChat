import 'dart:io';

import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:flutter_test/flutter_test.dart';

import 'chat_send_live_assertions.dart';
import 'chat_send_live_test_harness.dart';

void main() {
  test(
    'the next planner call can use a fact present only in a workspace file',
    () async {
      final harness = await ChatSendLiveTestHarness.bootstrap(
        providerStyle: ChatTurnProviderStyle.openaiChatCompletions,
      );
      addTearDown(harness.dispose);
      // Neither the prompt nor the filename gives away the answer.
      final batch = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
      await harness.prepareWorkspaceFixture(
        scenarioId: 'read_body',
        files: {'docs/receipt.md': '入库记录\n批次编号：$batch\n库区：东区\n'},
      );
      await harness.sendUserMessage(
        '帮我读取当前工作区的 docs/receipt.md，告诉我里面的批次编号。请保留编号原文。',
      );
      final state = await harness.snapshotState();
      expectNoPlannerRequestFailure(state);
      expectTurnState(state, expectedStatus: ChatTurnStatus.completed);
      expect(
          state.events.any((event) =>
              event.eventType == ChatEventType.toolResult &&
              event.payloadJson?['toolName'] == 'Read'),
          isTrue);
      final answer = state.events.lastWhere(
        (event) => event.eventType == ChatEventType.finalAnswer,
      );
      expect(answer.content, contains(batch));
    },
    tags: const ['live-headless-agent'],
    skip:
        (Platform.environment['HEADLESS_LIVE_PROVIDER_CHAT_COMPLETIONS'] ?? '')
            .trim()
            .isEmpty,
  );
}
