import 'package:ai_chat/models/agent/agent_loop_limits.dart';
import 'package:ai_chat/models/agent/model_tool_call.dart';
import 'package:ai_chat/models/agent/model_turn_decision.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/services/prompt/prompt_locale.dart';
import 'package:ai_chat/services/prompt/web_lookup_reminder.dart';
import 'package:ai_chat/services/web_lookup_budget.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const limits =
      AgentLoopLimits(maxWebLookupRounds: 1, maxExtendedWebLookupRounds: 3);
  ChatEvent event(ChatEventType type, [Map<String, dynamic>? data]) =>
      ChatEvent(
          turnId: 2,
          groupId: 5,
          sequence: 0,
          eventType: type,
          payloadJson: data);
  ChatEvent start(String name, {Object? extended, String status = 'running'}) =>
      event(ChatEventType.toolExecutionStarted, {
        'toolName': name,
        'status': status,
        'arguments': {if (extended != null) 'extendedResearch': extended},
      });
  final batch = event(ChatEventType.turnStatus);
  final lookup = start('web_search');
  WebLookupBudget read(List<ChatEvent> events, {ChatTurn? turn}) =>
      WebLookupBudget.from(turn, events, limits);
  test('only admitted web operations spend or extend a decision', () {
    final initial = [
      event(ChatEventType.assistantToolCall, {'toolName': 'web_search'}),
      start('fetch_webpage', extended: true, status: 'cancelled'),
      event(ChatEventType.toolError),
      batch,
      start('image_search', extended: true),
      start('Read'),
    ];
    expect(read(initial).used, 0);
    final ordinary = read([
      ...initial,
      batch,
      lookup,
      start('fetch_webpage', extended: 'true'),
      event(ChatEventType.toolError)
    ]);
    expect(ordinary.remaining, 0);
    expect(ordinary.extended, isFalse);
    final deep = read(
        [...initial, batch, lookup, start('fetch_webpage', extended: true)]);
    expect(deep.used, 1);
    expect(deep.remaining, 2);
    expect(
        read([batch, lookup, batch, lookup],
            turn: ChatTurn(
                groupId: 5,
                userInput: '',
                status: ChatTurnStatus.running,
                providerStateJson: {
                  'runtime_context': {
                    WebLookupBudget.runtimeKey: deep.toContinuation()
                  }
                })).remaining,
        0);
  });
  test('only accepted new instructions refresh the allowance', () {
    final events = [
      batch,
      lookup,
      event(ChatEventType.userMessage, {'userMessageKind': 'systemReminder'}),
      event(ChatEventType.userInteractionResult),
      event(ChatEventType.assistantToolConfirmation),
      batch,
      start('Read'),
    ];
    expect(read(events).remaining, 0);
    for (final update in [
      {'userMessageKind': 'followUp'},
      {'userMessageKind': 'start', 'dispatchMode': 'steer'}
    ]) {
      expect(
          read([...events, event(ChatEventType.userMessage, update)]).remaining,
          1);
    }
  });
  test(
      'compacted and mixed turns still receive closing guidance in both languages',
      () {
    final exhausted = read([batch, lookup, batch, start('Read')]);
    final reminders = <String>{};
    for (final lang in PromptLocale.values) {
      final reminder = webLookupReminder([], lang, budget: exhausted);
      expect(reminder, startsWith('<system-reminder>'));
      reminders.add(reminder!);
      expect(webLookupReminder([], lang, budget: read([])), isNull);
    }
    expect(reminders, hasLength(2));
  });
  test('a filtered batch cannot claim verified output-only delivery', () {
    const proposal = ModelTurnDecision(
        toolCalls: [
          ModelToolCall(
              providerCallId: 'web',
              toolName: 'web_search',
              arguments: {'extendedResearch': true},
              sequence: 0),
          ModelToolCall(
              providerCallId: 'publish',
              toolName: 'create_visualization',
              arguments: {'final_delivery': true},
              sequence: 1),
        ],
        assistantMessage: null,
        providerState: {
          'raw_assistant_message': {'role': 'assistant'}
        },
        isTerminal: false);
    final filtered = read([batch, lookup]).enforce(proposal);
    expect(filtered.toolCalls.single.providerCallId, 'publish');
    expect(
        filtered.toolCalls.single.arguments, isNot(contains('final_delivery')));
    expect(filtered.skippedToolCalls.single.call.providerCallId, 'web');
    expect(filtered.providerState, proposal.providerState);
    expect(proposal.toolCalls.last.arguments['final_delivery'], isTrue);
  });
}
