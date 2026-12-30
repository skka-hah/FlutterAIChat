import 'package:ai_chat/models/llm/api_protocol_resolver.dart';
import 'package:ai_chat/models/llm/planner_cache_prefix_tracker.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('tracks the native input prefix across a tool round and a new turn', () {
    final tracker = PlannerCachePrefixTracker();
    final user = {'role': 'user', 'content': 'Read the report.'};
    final reminder = {'role': 'user', 'content': 'Clock before reading'};
    final first = _capture(tracker, messages: [user, reminder]);
    expect(tracker.complete(first), {'prefixChange': 'firstSample'});

    final toolResult = {'role': 'tool', 'content': 'Report contents'};
    final second = _capture(tracker, messages: [
      user,
      toolResult,
      {'role': 'user', 'content': 'Clock after reading'},
    ]);
    expect(tracker.complete(second), {
      'prefixChange': 'context',
      'prefixScope': 'sameTurn',
      'sharedContextItems': 1,
      'previousContextItems': 2,
    });

    final third = _capture(tracker, turnId: 3, messages: [user, toolResult]);
    expect(tracker.complete(third)['prefixScope'], 'nextTurn');
    final followUp = _capture(tracker, turnId: 3, messages: [
      user,
      toolResult,
      {'role': 'user', 'content': 'Show the total.'},
    ]);
    expect(tracker.complete(followUp), {
      'prefixChange': 'appendOnly',
      'prefixScope': 'sameTurn',
      'sharedContextItems': 2,
      'previousContextItems': 2,
    });
  });

  test('separates tools, instructions and route ownership', () {
    final tracker = PlannerCachePrefixTracker();
    Map<String, Object> complete({
      int groupId = 1,
      String endpoint = 'https://example.test',
      String instructions = 'Base rules',
      List<String> tools = const ['read'],
    }) =>
        tracker.complete(tracker.capture(
          groupId: groupId,
          turnId: 2,
          apiStyle: ApiStyle.responses,
          model: 'test-model',
          endpoint: endpoint,
          providerId: null,
          payload: {
            'instructions': instructions,
            'tools': tools,
            'input': ['User message'],
          },
        ));

    expect(complete()['prefixChange'], 'firstSample');
    expect(complete(groupId: 2)['prefixChange'], 'firstSample');
    expect(complete(endpoint: 'https://other.test')['prefixChange'],
        'firstSample');
    expect(complete(tools: ['read', 'list'])['prefixChange'], 'tools');
    expect(
      complete(
          instructions: 'New rules', tools: ['read', 'list'])['prefixChange'],
      'system',
    );
    expect(complete(groupId: 2)['prefixChange'], 'same');
  });

  test('moving an Anthropic cache marker preserves the content prefix', () {
    final tracker = PlannerCachePrefixTracker();
    final message = {
      'role': 'user',
      'content': [
        {'type': 'text', 'text': 'Report'},
      ],
    };
    PlannerCachePrefixSample capture(List<Object> messages) => tracker.capture(
          groupId: 1,
          turnId: 2,
          apiStyle: ApiStyle.anthropicMessages,
          model: 'test-model',
          endpoint: 'https://example.test',
          providerId: null,
          payload: {'system': 'Base rules', 'messages': messages},
        );
    tracker.complete(capture([
      {
        'role': 'user',
        'content': [
          {
            'type': 'text',
            'text': 'Report',
            'cache_control': {'type': 'ephemeral'},
          },
        ],
      },
    ]));
    final next = capture([
      message,
      {'role': 'assistant', 'content': 'The result'},
    ]);
    expect(tracker.complete(next)['prefixChange'], 'appendOnly');
  });
}

PlannerCachePrefixSample _capture(
  PlannerCachePrefixTracker tracker, {
  required List<Object> messages,
  int turnId = 2,
}) =>
    tracker.capture(
      groupId: 1,
      turnId: turnId,
      apiStyle: ApiStyle.chatCompletions,
      model: 'test-model',
      endpoint: 'https://example.test',
      providerId: null,
      payload: {
        'messages': [
          {'role': 'system', 'content': 'Base rules'},
          ...messages,
        ],
      },
    );
