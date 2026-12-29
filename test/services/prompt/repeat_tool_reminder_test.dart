import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/services/prompt/prompt_locale.dart';
import 'package:ai_chat/services/prompt/repeat_tool_reminder.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  ChatEvent event(ChatEventType type, [Map<String, dynamic>? payload]) =>
      ChatEvent(
        turnId: 1,
        groupId: 1,
        sequence: 0,
        eventType: type,
        payloadJson: payload,
      );

  const tool = 'private-tool';
  const args = {
    'input': 'private-argument',
    'options': [
      {'a': null, 'b': 1},
      'two',
    ],
  };
  ChatEvent call(int step,
          {String name = tool, Map<String, dynamic> arguments = args}) =>
      event(ChatEventType.assistantToolCall, {
        'toolName': name,
        'arguments': arguments,
        'stepId': step,
        'providerCallId': 'id-$step',
      });
  ChatEvent result(int step, {String name = tool, String? error}) => event(
        error == null ? ChatEventType.toolResult : ChatEventType.toolError,
        {
          ...ToolResult(
            toolName: name,
            providerCallId: 'id-$step',
            status: error == null
                ? ToolExecutionStatus.success
                : ToolExecutionStatus.failure,
            errorMessage: error,
            data: const {'text': 'private-result'},
          ).toJson(),
          'stepId': step,
        },
      );

  List<ChatEvent> attempts(int count) => [
        for (var i = 1; i <= count; i++) ...[
          event(ChatEventType.assistantTurnSnapshot),
          call(i),
          event(ChatEventType.toolExecutionStarted),
          result(i),
        ],
      ];
  String? reminder(List<ChatEvent> events) =>
      repeatToolReminder(events, PromptLocale.english);

  test('escalates at 3, 5 and 8 attempts without echoing tool payloads', () {
    for (final locale in PromptLocale.values) {
      final guidance = <String>[];
      for (var count = 0; count <= 9; count++) {
        final text = repeatToolReminder(attempts(count), locale);
        if (count < 3) {
          expect(text, isNull);
          continue;
        }
        expect(text, contains('$count'));
        expect(text, isNot(contains('private-')));
        guidance.add(text!.replaceAll('$count', 'N'));
      }
      expect(guidance.sublist(0, 2).toSet(), hasLength(1));
      expect(guidance.sublist(2, 5).toSet(), hasLength(1));
      expect(guidance.sublist(5).toSet(), hasLength(1));
      expect(guidance.toSet(), hasLength(3));
    }
  });

  test('ignores nested object order but respects array order and values', () {
    String? withArgs(Map<String, dynamic> arguments) =>
        reminder([...attempts(2), call(3, arguments: arguments), result(3)]);
    expect(
        withArgs({
          'options': [
            {'b': 1, 'a': null},
            'two',
          ],
          'input': 'private-argument',
        }),
        isNotNull);
    for (final options in [
      [
        'two',
        {'a': null, 'b': 1}
      ],
      [
        {'c': null, 'b': 1},
        'two'
      ],
      [
        {'a': null, 'b': '1'},
        'two'
      ],
    ]) {
      expect(withArgs({...args, 'options': options}), isNull);
    }
    expect(withArgs({...args, 'input': 'private-argument '}), isNull);
    expect(
        reminder([
          ...attempts(2),
          call(3, name: 'other'),
          result(3, name: 'other'),
        ]),
        isNull);
  });

  test('uses proposal order even when parallel results settle out of order',
      () {
    final outcomes = [
      result(3),
      result(2),
      result(1),
      result(4, name: 'other'),
    ];
    final calls = [call(1), call(2), call(3)];
    final other = call(4, name: 'other');
    expect(reminder([other, ...calls, ...outcomes]), isNotNull);
    expect(reminder([...calls, other, ...outcomes]), isNull);
  });

  test('counts failed attempts but skips unexecuted and blocked calls', () {
    final events = [
      ...attempts(2),
      call(3),
      result(3, error: 'tool_blocked'),
      call(4),
      result(4, error: 'tool_not_executed'),
    ];
    expect(reminder(events), isNull);
    expect(reminder([...events, call(5), result(5, error: 'timeout')]),
        reminder(attempts(3)));
  });

  test('requires matching receipts and never pairs across decisions', () {
    for (final tail in [
      [call(3)],
      [result(3)],
      [call(3), result(4)],
      [call(3), result(3, name: 'other')],
      [call(3), result(3), result(3)],
      [call(3), event(ChatEventType.assistantTurnSnapshot), result(3)],
      [call(3), result(3, error: 'tool_cancelled')],
    ]) {
      expect(reminder([...attempts(2), ...tail]), isNull);
    }
    // Providers may reuse IDs on independent decisions.
    expect(reminder([for (var i = 0; i < 3; i++) ...attempts(1)]), isNotNull);
  });

  test('only a skipped receipt may stand alone in a filtered decision', () {
    final events = [...attempts(2), event(ChatEventType.assistantTurnSnapshot)];
    expect(
        reminder([
          ...events,
          result(3, error: 'tool_not_executed'),
          ...attempts(1),
        ]),
        isNotNull);
    expect(reminder([...events, result(3), ...attempts(1)]), isNull);
    expect(
        reminder([
          ...events,
          call(3),
          event(ChatEventType.toolResult, {
            ...result(3).payloadJson!,
            'stepId': 4,
          }),
        ]),
        isNull);
  });

  test('new instructions or interactions reset the streak', () {
    for (final boundary in [
      event(ChatEventType.userMessage, {'userMessageKind': 'followUp'}),
      event(ChatEventType.userInteractionResult),
      event(ChatEventType.assistantToolConfirmation),
      event(ChatEventType.finalAnswer),
    ]) {
      expect(reminder([...attempts(3), boundary, ...attempts(2)]), isNull);
    }
    expect(
        reminder([
          ...attempts(2),
          event(
              ChatEventType.userMessage, {'userMessageKind': 'systemReminder'}),
          ...attempts(1),
        ]),
        isNotNull);
  });
}
