import 'dart:io';

import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'chat_send_live_test_harness.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();

  for (final stop in [false, true]) {
    test(
      stop
          ? 'live stop retains the original task on a short follow-up'
          : 'live steer changes a pending answer in the same turn',
      () async {
        final harness = await ChatSendLiveTestHarness.bootstrap(
          providerStyle: ChatTurnProviderStyle.openaiChatCompletions,
        );
        addTearDown(harness.dispose);
        final active = harness.sendUserMessage(
          '我想在青竹馆办海风读书会。帮我写一套详细的内部活动方案，列出十五个环节和相应的串场词。',
        );
        final container = harness.container;
        final runs = container.read(agentRunManagerProvider);
        final timer = Stopwatch()..start();
        while (true) {
          await Future<void>.delayed(const Duration(milliseconds: 25));
          final id = container.read(currentGroupProvider)?.id;
          if (id != null && runs.mainTurnForGroup(id)?.plannerRequest != null) {
            break;
          }
          if (timer.elapsed > const Duration(seconds: 10)) {
            fail('No live planner request to interrupt');
          }
        }
        // Allow dispatch without waiting for a full SSE event or a response.
        await Future<void>.delayed(const Duration(milliseconds: 350));
        final first = (await harness.listTurns()).single;
        expect(first.status, ChatTurnStatus.running);
        if (stop) {
          container.read(chatControllerProvider).cancelStreamSubscription();
          await active.timeout(const Duration(seconds: 5));
          expect((await harness.listTurns()).single.status,
              ChatTurnStatus.cancelled);
          await harness.sendUserMessage('先只告诉我刚才说的活动名称和地点就好。');
        } else {
          await harness.sendUserMessage('地点换到云松小屋。现在只告诉我新地点，暂时不用写方案了。');
          await active;
        }
        final turns = await harness.listTurns();
        expect(turns, hasLength(stop ? 2 : 1));
        final answer = turns.last;
        expect(answer.status, ChatTurnStatus.completed);
        final events = await harness.databaseHelper.getEventsByTurn(first.id!);
        expect(events.where((e) => e.eventType == ChatEventType.finalAnswer),
            hasLength(stop ? 0 : 1));
        // Before the first assistant response, both inputs share one start
        // segment. The dispatch mode distinguishes the accepted steer.
        expect(
            events.where((e) =>
                e.eventType == ChatEventType.userMessage &&
                e.payloadJson?['dispatchMode'] == 'steer'),
            hasLength(stop ? 0 : 1));
        if (stop) {
          expect(answer.finalResponseText, contains('海风'));
          expect(answer.finalResponseText, contains('青竹馆'));
        } else {
          expect(answer.id, first.id);
          expect(answer.finalResponseText, contains('云松小屋'));
        }
      },
      skip: (Platform.environment['HEADLESS_LIVE_PROVIDER_CHAT_COMPLETIONS'] ??
              '')
          .trim()
          .isEmpty,
      tags: const ['live-headless-agent'],
    );
  }
}
