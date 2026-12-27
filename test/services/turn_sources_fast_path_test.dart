import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/services/presentation/turn_sources.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('plain answers still surface pages retrieved in the same turn', () {
    final page = ChatMessage(
      role: MessageRole.assistant,
      contentType: MessageContentType.toolResult,
      text: '',
      payloadJson: const {
        'toolName': 'fetch_webpage',
        'agentTurnId': 8,
        'status': 'success',
        'data': {'url': 'https://park.example', 'processedContent': 'Open'},
      },
    );
    final result = referencesForTurn(
      answer: '今天开放。\n\n**注意** 开放时间为 9:00 到 17:00。',
      messages: [page],
      turnId: 8,
    ).sources.single;
    expect(result.host, 'park.example');
    expect(result.retrieved, isTrue);
    expect(result.cited, isFalse);
  });

  test('detects GFM autolinks, references and escaped link destinations', () {
    final owner = ChatMessage(role: MessageRole.assistant, text: '');
    for (final (answer, host) in [
      ('www.travel.example', 'www.travel.example'),
      ('HTTPS://weather.example/stations', 'weather.example'),
      ('<https://library.example>', 'library.example'),
      ('[guide](https&#58;//schedule.example)', 'schedule.example'),
      ('[info][a]\n\n[a]: https://data.example', 'data.example'),
      ('No web addresses.', null),
      ('`https://example.org`', null),
    ]) {
      final links = referencesForTurn(
        answer: answer,
        messages: const [],
        sourceMessage: owner,
      ).sources;
      expect(links.map((s) => s.host), [if (host != null) host],
          reason: answer);
    }
  });

  test('a long history without citations stays free of source buttons', () {
    final answers = List.generate(
        200,
        (i) =>
            '## Notes $i\n\n${'Use **a simple plan** for today. 记下明天的安排。\n\n' * 12}');
    final timer = Stopwatch()..start();
    var count = 0;
    for (final answer in answers) {
      count +=
          referencesForTurn(answer: answer, messages: const []).sources.length;
    }
    timer.stop();
    debugPrint('200 plain answers: ${timer.elapsedMicroseconds} us');
    expect(count, 0);
  });
}
