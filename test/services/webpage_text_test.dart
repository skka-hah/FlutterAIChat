import 'dart:convert';

import 'package:ai_chat/models/llm/base_llm.dart';
import 'package:ai_chat/services/default_tool_adapters.dart';
import 'package:ai_chat/services/tool_executor.dart';
import 'package:ai_chat/services/webpage_text.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  Future<ToolResult> fetch(List<int> bytes,
      {String? type, BaseLLM? model}) async {
    final client = MockClient((request) async => http.Response.bytes(
          bytes,
          200,
          headers: {if (type != null) 'Content-Type': type},
          request: request,
        ));
    addTearDown(client.close);
    return buildDefaultWebpageFetcher(client: client, sideModelLlm: model)(
        groupId: 1, url: 'https://example.com/article', prompt: 'read');
  }

  test('search results use UTF-8 JSON even without a response MIME type',
      () async {
    final client = MockClient((request) async => http.Response.bytes(
          utf8.encode('{"results":[{"title":"空気の研究",'
              '"url":"https://example.com/air","content":"空气质量"}]}'),
          200,
        ));
    addTearDown(client.close);
    final result = await buildTavilyWebSearcher(client: client)(
        query: 'air', apiKey: 'test-key');
    final item = (result.data['results'] as List).single as Map;
    expect(item['title'], '空気の研究');
    expect(item['snippet'], '空气质量');
  });

  test('unlabelled UTF-8 reaches page title, excerpt, model and photo captions',
      () async {
    final model = _PageReader();
    final result = await fetch(
      utf8.encode('<title>气候 &amp; 土壤</title><p>温度 🌦</p>'
          '<img src="/soil.jpg" alt="湿润的土壤">'),
      type: 'text/html',
      model: model,
    );
    expect(result.status, ToolExecutionStatus.success);
    expect(result.data['title'], '气候 & 土壤');
    expect(result.data['rawExcerpt'], contains('温度 🌦'));
    expect(result.data['processedContent'], model.input);
    expect(model.input, contains('温度 🌦'));
    expect(result.data['images'], [
      {'url': 'https://example.com/soil.jpg', 'description': '湿润的土壤'},
    ]);
  });

  test('respects charset declarations outside scripts and comments', () async {
    final result = await fetch([
      ...ascii.encode('<!-- <meta charset="utf-8"> -->'
          '<script>"<meta charset=big5><title>ignore</title>"</script>'
          '<meta content="text/html; charset=GB2312" http-equiv="Content-Type">'
          '<title>'),
      0xd6,
      0xd0,
      0xce,
      0xc4,
      ...ascii.encode(' &#x6807;&#39064;</title><p>'),
      0xb2,
      0xe2,
      0xca,
      0xd4,
      ...ascii.encode('</p>'),
    ]);
    expect(result.data['title'], '中文 标题');
    expect(result.data['rawExcerpt'], contains('测试'));
  });

  test('honors quoted HTTP charset before a conflicting HTML declaration',
      () async {
    final result = await fetch([
      ...ascii.encode('<meta charset="utf-8"><title>'),
      0xa4,
      0xa4,
      0xa4,
      0xe5,
      ...ascii.encode('</title><p>hello</p>'),
    ], type: 'text/html; CHARSET="Big5"');
    expect(result.data['title'], '中文');
  });

  test('a BOM overrides a stale HTTP charset', () async {
    final result = await fetch(
        [0xef, 0xbb, 0xbf, ...utf8.encode('<title>天气</title><p>雨</p>')],
        type: 'text/html; charset=GBK');
    expect(result.data['title'], '天气');
    expect(result.data['resultPreview'], contains('雨'));
  });

  test('detects UTF-16 page order from either BOM', () async {
    const source = '<title>日本語</title><p>🌲</p>';
    for (final little in [true, false]) {
      final result = await fetch([
        for (final unit in [0xfeff, ...source.codeUnits])
          if (little) ...[
            unit & 0xff,
            unit >> 8
          ] else ...[
            unit >> 8,
            unit & 0xff
          ],
      ]);
      expect(result.data['title'], '日本語');
      expect(result.data['rawExcerpt'], contains('🌲'));
    }
  });

  test('unknown HTTP label allows four-byte GB18030 declared in HTML',
      () async {
    final result = await fetch([
      ...ascii.encode('<meta charset="gb18030"><title>'),
      0x94,
      0x39,
      0xb4,
      0x38,
      ...ascii.encode('</title><p>forest</p>'),
    ], type: 'text/html; charset=unknown');
    expect(result.data['title'], '🌲');
  });

  test('a malformed GBK body does not corrupt a valid GBK title', () async {
    final result = await fetch([
      ...ascii.encode('<title>'),
      0xd6,
      0xd0,
      0xce,
      0xc4,
      ...ascii.encode('</title><p>'),
      0xff,
      ...ascii.encode('</p>'),
    ], type: 'text/html; charset=GBK');
    expect(result.data['title'], '中文');
  });

  test('shortened page excerpts keep complete UTF-16 characters', () async {
    final prefix = '文' * 159;
    final source = '$prefix🌲${'a' * 158}🌦';
    final result = await fetch(utf8.encode('<p>$source</p>'));
    expect(result.data['resultPreview'], '$prefix...');
    expect(result.data['rawExcerpt'], '${source.substring(0, 319)}...');
  });

  test('valid Western text stays readable', () async {
    final result = await fetch(
        latin1.encode('<title>Café</title><p>Crème brûlée</p>'),
        type: 'text/html; charset=ISO-8859-1');
    expect(result.data['title'], 'Café');
    expect(result.data['resultPreview'], contains('Crème brûlée'));
  });

  test('saved page labels are reversible without guessing unrelated text', () {
    const original = '中文标题 · résumé 🌲';
    expect(
        readableWebpageTitle(latin1.decode(utf8.encode(original))), original);
    expect(readableWebpageTitle('ä¸­æ–‡'), '中文');
    for (final title in ['中文日报', 'São Paulo', '日本語 · 科学', 'Café — 2026']) {
      expect(readableWebpageTitle(title), title);
    }
    for (final value in [null, 42, '  ', '网页�', 'a\u0083b']) {
      expect(readableWebpageTitle(value), isNull);
    }
  });
}

class _PageReader extends Fake implements BaseLLM {
  String? input;

  @override
  Future<String> processWebpageContent({
    required String webpageContent,
    required String prompt,
  }) async {
    input = webpageContent;
    return webpageContent;
  }
}
