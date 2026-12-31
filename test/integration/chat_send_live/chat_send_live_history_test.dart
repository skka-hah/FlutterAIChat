import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/services/debug_test_case_loader.dart';
import 'package:flutter_test/flutter_test.dart';
import '../../test_utils/local_test_provider_selector.dart';
import 'chat_send_live_assertions.dart';
import 'chat_send_live_test_harness.dart';

void main() {
  for (final style in ChatTurnProviderStyle.values) {
    test('live current-chat history lookup (${style.name})', () async {
      final harness =
          await ChatSendLiveTestHarness.bootstrap(providerStyle: style);
      addTearDown(harness.dispose);
      final cases = (await AssetDebugTestCaseLoader().load()).allCases;
      await harness.sendUserMessage(
          cases.singleWhere((c) => c.id == 'history-search-seed').prompt);
      final seed = (await harness.autoContinueCurrentTurn()).finalState;
      expectNoPlannerRequestFailure(seed);
      expectTurnState(seed, expectedStatus: ChatTurnStatus.completed);
      await harness.sendUserMessage(
          cases.singleWhere((c) => c.id == 'history-search-recall').prompt);
      final state = (await harness.autoContinueCurrentTurn()).finalState;
      expectNoPlannerRequestFailure(state);
      expectTurnState(state, expectedStatus: ChatTurnStatus.completed);
      final searches = state.events
          .where((e) =>
              e.eventType == ChatEventType.toolResult &&
              e.payloadJson?['toolName'] == 'search_chat_history')
          .toList();
      expect(searches, isNotEmpty,
          reason: 'This case explicitly requests a saved-history lookup.');
      final result = ToolResult.fromJson(searches.first.payloadJson!);
      expect(result.status, ToolExecutionStatus.success);
      expect(result.data['matchCount'], greaterThan(0));
      expect(result.data['matches'].toString(), contains('海棠'));
      final answer = state.events
          .lastWhere((e) => e.eventType == ChatEventType.finalAnswer)
          .content;
      expect(answer, contains('蓝色文件夹'));
    },
        tags: const ['live-headless-agent'],
        skip: !isHeadlessLiveEnabled(style));
  }
}
