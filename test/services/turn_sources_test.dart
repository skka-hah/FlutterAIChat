import 'dart:convert';

import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/services/presentation/turn_sources.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  ChatMessage tool(String name, Map<String, Object?> data, {int turn = 5}) =>
      ChatMessage(
        role: MessageRole.assistant,
        contentType: MessageContentType.toolResult,
        text: '',
        payloadJson: {
          'toolName': name,
          'status': 'success',
          'agentTurnId': turn,
          'data': data,
        },
      );

  test('answer order wins, search supplies labels, other reads follow', () {
    const intro = '对照 [甲](https://a.example#part) 及 [乙](https://b.example/)';
    const answer = '''$intro

Sources:
- [甲](https://A.example/#more)
- [丙](https://c.example/?p=1&n=2)
- [丁](https://c.example/?p=2&n=2)''';
    final projection = referencesForTurn(
      turnId: 5,
      answer: answer,
      messages: [
        tool(
            'fetch_webpage',
            {
              'url': 'https://unrelated.example',
              'processedContent': 'text',
            },
            turn: 4),
        tool('fetch_webpage', {
          'url': 'https://read.example',
          'title': '�',
          'chunks': [
            {'text': 'content'},
          ],
        }),
        tool('web_search', {
          'results': [
            {'url': 'https://a.example/', 'title': '搜索标题'},
            {'url': 'https://b.example/', 'title': '仅引用'},
            {'url': 'https://candidate.example/', 'title': '未引用'},
          ],
        }),
        tool('fetch_webpage', {
          'url': 'https://a.example',
          'title': latin1.decode(utf8.encode('网页标题')),
          'processedContent': 'text',
        }),
      ],
    );
    final sources = projection.sources;
    expect(
        sources.map((s) => s.title), ['网页标题', '仅引用', '丙', '丁', 'read.example']);
    expect(sources.map((s) => s.cited), [true, true, true, true, false]);
    expect(sources.map((s) => s.retrieved), [true, false, false, false, true]);
    expect(sources.first.uri.toString(), 'https://a.example#part');
    expect(sources[2].uri.query, 'p=1&n=2');
    expect(() => sources.clear(), throwsUnsupportedError);
  });

  test(
      'a page read needs no inline marker and search hits alone are not citations',
      () {
    final search = tool('web_search', {
      'results': [
        {'url': 'https://a.example', 'title': '候选'},
      ],
    });
    expect(
        referencesForTurn(answer: '普通回答', messages: [search]).sources, isEmpty);
    final result = referencesForTurn(
      answer: '已核对开放时间。',
      turnId: 5,
      messages: [
        search,
        tool('fetch_webpage', {
          'url': 'https://b.example',
          'processedContent': '开放时间',
        }),
      ],
    );
    final page = result.sources.single;
    expect(page.host, 'b.example');
    expect(page.retrieved, isTrue);
    expect(page.cited, isFalse);
  });

  test('redirect aliases merge original links with the final read page', () {
    final projection = referencesForTurn(
      answer: '[旧](https://example.com/old) [新](https://example.com/new#link)',
      messages: [
        tool('fetch_webpage', {
          'url': 'https://example.com/old',
          'finalUrl': 'https://example.com/new',
          'title': '已重定向',
          'processedContent': 'text',
        }),
      ],
    );
    final page = projection.sources.single;
    expect(page.title, '已重定向');
    expect(page.cited && page.retrieved, isTrue);
  });

  test('saved evidence dates follow cited pages without implying a fresh read',
      () {
    const reused = 'https://example.com/saved';
    const fresh = 'https://example.com/fresh';
    const ignored = 'https://example.com/uncited';
    const oldTurn = 'https://example.com/other-turn';
    Map<String, Object> source(String url, {int turn = 2}) => {
          'url': url,
          'title': '归档网页',
          'excerpt': '对应的网页摘录',
          'sourceTurnId': turn,
          'retrievedAt': '2026-12-28T12:00:00Z',
        };
    ChatMessage saved(List<Map<String, Object>> sources, {int turn = 5}) =>
        tool('search_chat_history', {'range': 'sources', 'sources': sources},
            turn: turn);

    final result = referencesForTurn(
      answer: '[1]($reused#topic) [更新]($fresh) [其他]($oldTurn)',
      turnId: 5,
      messages: [
        saved([source(reused), source(fresh), source(ignored)]),
        saved([source(oldTurn)], turn: 4),
        tool('fetch_webpage', {
          'url': fresh,
          'finalUrl': 'https://example.com/fresh-v2',
          'processedContent': '本轮读取内容',
        }),
      ],
    );
    expect(result.sources.map((entry) => entry.uri.toString()),
        ['$reused#topic', fresh, oldTurn, ignored]);
    expect(result.sources.first.title, '归档网页');
    expect(result.sources.first.reusedAt, DateTime.utc(2026, 12, 28, 12));
    expect(result.sources.first.retrieved, isFalse);
    expect(result.sources[1].retrieved, isTrue);
    expect(result.sources[1].reusedAt, isNull);
    expect(result.sources[2].reusedAt, isNull);
    expect(result.sources[3].cited, isFalse);
    expect(result.sources[3].reusedAt, DateTime.utc(2026, 12, 28, 12));
  });

  test('prefers page then homepage icons for the same origin and turn', () {
    const a = 'https://a.example.org';
    const b = 'https://b.example.org';
    const c = 'https://c.example.org';
    ChatMessage page(String url, String icon, {int turn = 5}) => tool(
        'fetch_webpage',
        {
          'url': url,
          'iconUrl': icon,
          'processedContent': '正文',
        },
        turn: turn);
    final projection = referencesForTurn(
      turnId: 5,
      answer: '[甲]($a/other) [乙]($b/unread) [丙]($c/story) [丁]($a/docs)',
      messages: [
        page('$a/docs', '$a/docs.png'),
        page(a, '$a/apple.png'),
        page('$b/read', '$b/assets/site.webp'),
        page('$c/story', '$a/foreign.png'),
        page(c, '$c/other-turn.ico', turn: 4),
        tool('web_search', {
          'results': [
            {'url': '$c/story', 'iconUrl': '$c/result.png'}
          ],
        }),
      ],
    );
    expect(projection.sources.map((s) => s.iconUri?.toString()), [
      '$a/apple.png',
      '$b/assets/site.webp',
      null,
      '$a/docs.png',
      '$a/apple.png',
      '$b/assets/site.webp',
    ]);
    expect(projection.sources.first.retrieved, isFalse);
  });

  test('numbered links keep the first anchor and use the bibliography name',
      () {
    const answer = '结论 [1](https://mine.example/#a)\n'
        'Sources: [书名](https://mine.example/#b)、[文档](https://other.example)';
    final projection = referencesForTurn(answer: answer, messages: []);
    expect(projection.sources.map((s) => s.title), ['书名', '文档']);
    expect(projection.sources.first.uri.fragment, 'a');
  });

  test('rebuilding a row picks up loaded tool results and changed text', () {
    final message = ChatMessage(
      role: MessageRole.assistant,
      text: '请看 [文档](https://a.example)',
    );
    final messages = <ChatMessage>[message];
    AnswerSource project() => referencesForTurn(
          answer: message.text,
          sourceMessage: message,
          messages: messages,
        ).sources.single;
    final first = project();
    expect(first.retrieved, isFalse);
    messages.insert(
        0,
        tool('fetch_webpage', {
          'url': 'https://a.example',
          'processedContent': '正文',
        }));
    final afterLoad = project();
    expect(afterLoad.uri, same(first.uri));
    expect(afterLoad.retrieved, isTrue);
    messages.removeAt(0);
    message.text = '[另一页](https://b.example)';
    expect(project().host, 'b.example');
  });

  test('markdown semantics exclude code, images and unsupported destinations',
      () {
    const answer = '''
[引用][id] [本地](/readme) [拒绝](javascript:alert(1))
[账号](https://user:secret@unsafe.example) [邮件](mailto:test@example.org)
![图片](https://image.example) [![图片](https://pic.example)](https://link.example)
[**![图片](https://pic.example)**](https://another.example)
`[示例](https://code.example)`

```component
{"url":"https://component.example"}
```

```
Sources:
- [示例](https://sample.example)
```

[id]: https://doc.example/a_(b)''';
    final result = referencesForTurn(answer: answer, messages: []);
    expect(result.sources.single.uri.toString(), 'https://doc.example/a_(b)');
  });

  for (final appendix in [
    '任意标题\n\n- [文档](https://doc.example)',
    '**Sources:**\n1. [文档](https://doc.example)',
    '### 参考资料\n\n- [文档](https://doc.example)',
    '> [!SOURCES] Sources\n> - [文档](https://doc.example)',
    '> [!SOURCES]\n> 1. [文档](https://doc.example)',
    '来源：\n<https://doc.example>',
  ]) {
    test(
        'collects links independent of the heading ${appendix.split('\n').first}',
        () {
      final result =
          referencesForTurn(answer: '总结。\n\n$appendix', messages: []);
      expect(result.sources.single.host, 'doc.example');
    });
  }

  test(
      'identifies only navigable references in annotated lists and link-only replies',
      () {
    for (final answer in [
      '结论。\n\nSources:\n- [文档](https://doc.example) 包含更多数据',
      '结论。\n\nSources: [文档](https://doc.example) 补充说明',
      '结论。\n\n> [!SOURCES] 说明与限制\n> 1. [文档](https://doc.example)',
      '结论。\n\nSources:\n- [文档](https://doc.example)\n- [其他](/private)',
      '结论。\n\nSources:\n- [文档](https://doc.example)\n\n另有说明。',
      'Sources:\n- [文档](https://doc.example)',
      '结论。\n\n- [文档](https://doc.example)',
      '结论。\n\nSources:\n- [文档](https://doc.example)\n- ![图](https://img.example)',
      '结论。\n\nSources:\n- [文档](https://doc.example)\n\n```\n演示\n```',
    ]) {
      final result = referencesForTurn(answer: answer, messages: []);
      expect(result.sources.single.host, 'doc.example');
    }
  });
}
