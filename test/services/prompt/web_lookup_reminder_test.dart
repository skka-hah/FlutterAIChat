import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/services/prompt/prompt_locale.dart';
import 'package:ai_chat/services/prompt/web_lookup_reminder.dart';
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

  ChatEvent result(
    String name, {
    List<String> urls = const [],
    String? error,
    String? id = 'call',
  }) =>
      event(
        error == null ? ChatEventType.toolResult : ChatEventType.toolError,
        ToolResult(
          toolName: name,
          providerCallId: id,
          status: error == null
              ? ToolExecutionStatus.success
              : ToolExecutionStatus.failure,
          errorMessage: error,
          data: {
            'results': [
              for (final url in urls) {'url': url, 'snippet': 'untrusted'}
            ],
          },
        ).toJson(),
      );

  final decision = event(ChatEventType.assistantTurnSnapshot);
  final lookup = result('web_search', urls: ['https://example.org/a']);
  final page = result('fetch_webpage');

  test('counts decisions separately from calls and unique candidate URLs', () {
    final events = [
      decision,
      lookup,
      result('web_search', id: 'second', urls: [
        'https://example.org/a',
        'https://example.org/b',
        'https://example.org/c',
        ' ',
      ]),
      decision,
      page,
      result('web_search', id: 'other', urls: ['https://example.org/d']),
      result('web_search', id: 'failed', error: 'http_503', urls: ['partial']),
      result('fetch_webpage', id: 'skipped', error: 'tool_not_executed'),
    ];
    for (final locale in PromptLocale.values) {
      final text = webLookupReminder(events, locale)!;
      expect(RegExp(r'\d+').allMatches(text).map((m) => m[0]),
          ['2', '3', '4', '1', '1']);
      expect(text, isNot(contains('example.org')));
      expect(text, isNot(contains('untrusted')));
    }
  });

  test(
      'a partially successful batch counts individual queries and distinct sources',
      () {
    final receipt = event(
        ChatEventType.toolResult,
        const ToolResult(
            toolName: 'web_search',
            providerCallId: 'batch',
            status: ToolExecutionStatus.success,
            data: {
              'queryOutcomes': [
                {'status': 'success', 'query': 'private search'},
                {'status': 'success', 'resultCount': 0},
                {'status': 'failure', 'reason': 'search_timeout'},
              ],
              'results': [
                {
                  'url': 'https://example.org/one',
                  'queryIndices': [0]
                },
              ]
            }).toJson());
    for (final locale in PromptLocale.values) {
      final hint = webLookupReminder([decision, receipt], locale)!;
      expect(RegExp(r'\d+').allMatches(hint).map((m) => m[0]),
          ['1', '2', '1', '0', '1']);
      expect(hint, isNot(contains('private search')));
    }
  });

  test('empty results, failed calls and unexecuted calls remain distinct', () {
    final text = webLookupReminder([
      decision,
      result('web_search'),
      result('fetch_webpage', id: 'failed', error: 'download_timeout'),
    ], PromptLocale.english)!;
    expect(RegExp(r'\d+').allMatches(text).map((m) => m[0]),
        ['1', '1', '0', '0', '1']);
    for (final skipped in [
      result('web_search', error: 'tool_not_executed'),
      result('web_search', id: null),
      result('image_search'),
    ]) {
      expect(
          webLookupReminder([decision, skipped], PromptLocale.english), isNull);
    }
  });

  test('a follow-up or another task ends the lookup window', () {
    String? reminder(List<ChatEvent> events) =>
        webLookupReminder(events, PromptLocale.english);
    for (final boundary in [
      [
        event(ChatEventType.userMessage, {'userMessageKind': 'followUp'})
      ],
      [event(ChatEventType.userInteractionResult)],
      [event(ChatEventType.finalAnswer)],
      [decision, result('Read'), lookup],
      [decision, lookup, result('Read')],
      [decision, result('create_visualization__guideline')],
    ]) {
      final events = [decision, lookup, ...boundary];
      expect(reminder(events), isNull);
      expect(reminder([...events, decision, page]), reminder([decision, page]));
    }
  });
}
