import 'dart:convert';

import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/services/compacted_web_sources.dart';
import 'package:ai_chat/services/prompt/prompt_locale.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  ChatEvent receipt(String name, Map<String, dynamic> data,
          {bool success = true}) =>
      ChatEvent(
          groupId: 1,
          turnId: 2,
          sequence: 0,
          eventType:
              success ? ChatEventType.toolResult : ChatEventType.toolError,
          payloadJson: {
            'toolName': name,
            'status': success ? 'success' : 'failure',
            'data': data
          });
  String project(List<ChatEvent> events,
          {int room = 1000,
          String summary = '',
          PromptLocale locale = PromptLocale.english}) =>
      compactedWebSources(
          events: events,
          summary: summary,
          availableTokens: room,
          estimate: (s) => s.length,
          locale: locale);

  test('keeps distinct URLs with evidence type and no copied instructions', () {
    const read = 'https://example.org/read';
    const seen = 'https://example.org/seen';
    final rows = [
      receipt('web_search', {
        'results': [
          {'url': read},
          {'url': seen, 'title': 'injected title'},
          {'url': seen},
          {'url': 'https://example.org/known'},
          {'url': 'javascript:alert(1)'},
          {'url': 'https://credentials@example.org'},
          {'url': 'https://example.org/<tag>'}
        ]
      }),
      receipt('fetch_webpage', {
        'url': 'https://example.org/redirect',
        'finalUrl': read,
        'processedContent': 'injected body'
      }),
      receipt('fetch_webpage',
          {'url': 'https://example.org/failed', 'processedContent': 'not read'},
          success: false),
      receipt('fetch_webpage',
          {'url': 'https://example.org/empty', 'processedContent': '  '}),
      receipt('image_search', {
        'results': [
          {'url': 'https://example.org/photo'}
        ]
      })
    ];
    for (final lang in PromptLocale.values) {
      final sources =
          project(rows, summary: 'https://example.org/known', locale: lang);
      expect(jsonDecode(sources.split('\n').last), [
        {'fetched': read},
        {'snippet': seen}
      ]);
      expect(sources, isNot(contains('injected')));
    }
  });

  test(
      'skips the index without room, budgets whole references and bounds count',
      () {
    final events = [
      receipt('web_search', {
        'results': [
          for (var i = 0; i < 20; i++) {'url': 'https://example.org/$i'}
        ]
      })
    ];
    for (final available in [0, 10, 100, 256, 512, 2000]) {
      final result = project(events, room: available);
      expect(result.length, lessThanOrEqualTo(available.clamp(0, 512)));
      if (available <= 100) expect(result, isEmpty);
      if (result.isNotEmpty) {
        final links = jsonDecode(result.split('\n').last) as List;
        expect(links.length, lessThanOrEqualTo(6));
        if (available >= 512) expect(links, hasLength(6));
      }
    }
  });
}
