import 'dart:convert';

import 'package:ai_chat/models/inline_components/inline_document.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:ai_chat/widgets/chat_blocks/final_response_block.dart';
import 'package:ai_chat/widgets/inline_components/component_markdown.dart';
import 'package:ai_chat/widgets/inline_components/inline_view.dart';
import 'package:ai_chat/widgets/markdown/flutter_markdown_impl.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

String fence(String json) => '```component\n$json\n```';

const budget = '''{"type":"group","children":[
{"type":"segmented","label":"单价","id":"price","options":[["低",2],["高",5]]},
{"type":"slider","label":"数量","id":"n","min":1,"max":5,"step":1,"value":2},
{"type":"metric","label":"合计","value":["*","price","n"],"unit":"元"},
{"type":"progress","label":"预算","value":["*","price","n"],"max":25}
]}''';

Widget answer(String text,
        {bool streaming = false,
        double scale = 1,
        bool olive = false,
        double width = 300}) =>
    ProviderScope(
        child: MaterialApp(
            theme: olive ? AppTheme.dark() : AppTheme.light(),
            home: Scaffold(
                body: MediaQuery(
                    data: MediaQueryData(textScaler: TextScaler.linear(scale)),
                    child: SingleChildScrollView(
                        child: SizedBox(
                            width: width,
                            child: FinalResponseBlock(
                                title: '',
                                text: text,
                                markdownCacheKey: 'answer',
                                isStreaming: streaming)))))));

void main() {
  test('sample indices bind values and composed math stays bounded', () {
    const json = '''{"type":"column","children":[
      {"type":"slider","id":"x","label":"天","min":1,"max":2,"value":2,
       "data":[["周一",23],["周二",27]]},
      {"type":"metric","label":"费用","value":["*",2,"x",3]},
      {"type":"metric","label":"除零","value":["/",1,0]}
    ]}''';
    final doc = InlineDocument.parse(json)!;
    expect(doc.defaults['x'], 27);
    expect(doc.text, contains('费用 · 162'));
    expect(doc.text, contains('除零 · —'));
    expect(
        InlineDocument.parse(json.replaceFirst('"max":2', '"max":3')), isNull);
    expect(readableAnswer(fence('{"type":"unknown","data":[["周一",23]]}')),
        contains('周一 · 23'));
  });

  test('reject invalid data, unknown bindings and excessive trees', () {
    for (final source in [
      '{}',
      '[]',
      '{"type":"metric","label":"x","value":1e999}',
      budget.replaceFirst('"price","n"', '"price","z"'),
      budget.replaceFirst('"id":"n"', '"id":"price"'),
      budget.replaceFirst('"step":1', '"step":0'),
      budget.replaceFirst('"*"', '"eval"'),
      budget.replaceFirst('"group"', '"group","v":2'),
      '{"type":"bar","data":[["x",null]]}',
      '{"type":"donut","data":[["x",-1]]}',
      '{"type":"markdown","text":"![x](https://example.org)"}',
      '{"type":"column","children":[' * 6 + budget + ']}' * 6,
    ]) {
      expect(InlineDocument.parse(source), isNull, reason: source);
    }
  });

  test('copy preserves code and prose and exports only real blocks', () {
    final example = '~~~~markdown\n${fence(budget)}\n~~~~';
    final result = readableAnswer('$example\n\n正文\n${fence(budget)}\n完');
    expect(result, startsWith('$example\n\n正文\n'));
    expect(result, contains('合计 · 4 元'));
    expect(result, endsWith('完'));
    expect(readableAnswer('plain'), 'plain');
  });

  testWidgets('copy current values stays local and leaves full answer intact',
      (tester) async {
    final copies = <String>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copies.add(call.arguments['text'] as String);
      }
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final body = '正文\n\n${fence(budget)}\n\n${fence(budget)}';
    await tester.pumpWidget(answer(body));
    await tester.tap(find.text('高').first);
    await tester.drag(find.byType(Slider).first, const Offset(300, 0));
    await tester.pumpAndSettle();
    final copy = find.byTooltip('复制当前结果');
    expect(copy, findsNWidgets(2));
    await tester.tap(copy.first);
    await tester.pumpAndSettle();
    expect(copies.single, '单价 · 高 · 5\n数量 · 5\n合计 · 25 元\n预算 · 25 / 25 · 100%');
    await tester.ensureVisible(copy.last);
    await tester.tap(copy.last);
    await tester.pumpAndSettle();
    expect(copies.last, contains('合计 · 4 元'));
    expect(copies.last, isNot(contains('25 元')));
    final full = find.byTooltip('复制全文');
    await tester.ensureVisible(full);
    await tester.tap(full);
    await tester.pumpAndSettle();
    expect(copies.last, readableAnswer(body));
    expect(copies.last, isNot(contains('25 元')));
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  test('copy current result selects the active tab and exact sampled label',
      () {
    final document = InlineDocument.parse('''{"type":"tabs","labels":["甲","乙"],
      "children":[{"type":"metric","label":"隐藏","value":7},
      {"type":"slider","label":"气温","id":"temp","unit":"℃",
       "data":[["上午",18],["下午",18]]}]}''')!;
    expect(
        document.currentResult(document.defaults,
            {document.root: 1, document.root.children[1]: 1}),
        '乙\n气温 · 下午 · 18 ℃');
    expect(document.text, contains('隐藏 · 7'));
  });

  testWidgets(
      'streaming handoff, local linked state, repeated blocks and replay',
      (tester) async {
    const prefix = '正文\n\n```component\n{"type":"';
    await tester.pumpWidget(answer(prefix, streaming: true));
    expect(find.text('正在生成…'), findsOneWidget);
    final mark = find.byWidgetPredicate(
        (widget) => widget is ActionMark && widget.glyph == ActionGlyph.write);
    expect(tester.widget<ActionMark>(mark).running, isTrue);
    await tester.pumpWidget(answer(prefix));
    expect(find.text('内容未生成完整'), findsOneWidget);
    expect(mark, findsNothing);
    final body = '正文\n\n${fence(budget)}';
    await tester.pumpWidget(answer(body, streaming: true));
    expect(find.text('4 元'), findsOneWidget);
    expect(mark, findsNothing);
    await tester.tap(find.text('高'));
    await tester.pumpAndSettle();
    expect(find.text('10 元'), findsOneWidget);
    await tester.pumpWidget(answer('$body\n\n${fence(budget)}'));
    expect(find.text('10 元'), findsOneWidget);
    expect(find.text('4 元'), findsOneWidget);
    await tester.drag(find.byType(Slider).first, const Offset(300, 0));
    await tester.pumpAndSettle();
    expect(find.text('25 元'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(answer(body));
    expect(find.text('4 元'), findsOneWidget);
  });
  for (final prefix in ['', '${'word ' * 82}\n\n']) {
    testWidgets(
        'control after ${prefix.length} characters retains input when prose arrives',
        (tester) async {
      final body = '$prefix${fence(budget)}';
      await tester.pumpWidget(answer(body, streaming: true));
      await tester.ensureVisible(find.text('高'));
      await tester.tap(find.text('高'));
      await tester.pumpAndSettle();
      expect(find.text('10 元'), findsOneWidget);
      final more = '$body\n${'more text ' * 100}';
      await tester.pumpWidget(answer(more, streaming: true));
      expect(find.text('10 元'), findsOneWidget);
      await tester.pumpWidget(answer(more));
      expect(find.text('10 元'), findsOneWidget);
    });
  }

  testWidgets('regular Markdown, nested examples and quotes stay inert',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
            body: SingleChildScrollView(
                child: FlutterMarkdownImpl(data: fence(budget))))));
    expect(find.byType(InlineView), findsNothing);
    await tester.pumpWidget(answer(
        '~~~~markdown\n${fence(budget)}\n~~~~\n\n${fence(budget).split('\n').map((s) => '> $s').join('\n')}'));
    expect(find.byType(InlineView), findsNothing);
  });

  testWidgets('narrow layouts, multiple tabs, chart readouts and stable thumb',
      (tester) async {
    final long = '很长的样本名' * 8;
    final source = jsonEncode({
      'type': 'tabs',
      'labels': ['样本', '图表'],
      'children': [
        {
          'type': 'column',
          'children': [
            {
              'type': 'slider',
              'label': '样本',
              'id': 's',
              'data': [
                ['一', 2],
                [long, 3],
                ['三', 2]
              ]
            },
            {'type': 'metric', 'label': '读数', 'value': 's', 'unit': '度'},
            {
              'type': 'row',
              'children': [
                {'type': 'markdown', 'text': '**测试**'},
                {
                  'type': 'flowchart',
                  'steps': [
                    '起点',
                    ['甲', '乙'],
                    '终点'
                  ]
                }
              ]
            },
            {
              'type': 'timeline',
              'items': [
                ['上午', '开会'],
                ['下午', '阅读']
              ]
            },
          ]
        },
        {
          'type': 'grid',
          'children': [
            {
              'type': 'bar',
              'data': [
                ['最低', -2],
                ['最高', 3],
                ['并列', 3]
              ]
            },
            {
              'type': 'line',
              'data': [
                ['一', -2],
                ['二', 3]
              ]
            },
            {
              'type': 'donut',
              'data': [
                ['甲', 4],
                ['乙', 6]
              ]
            },
          ]
        },
      ]
    });
    await tester.pumpWidget(answer(fence(source), scale: 1.5, olive: true));
    final center = tester.getCenter(find.byType(Slider));
    await tester.tapAt(center);
    await tester.pumpAndSettle();
    expect(tester.getCenter(find.byType(Slider)), center);
    expect(find.text('3 度'), findsOneWidget);
    await tester.tap(find.text('图表'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('最低'));
    await tester.pumpAndSettle();
    expect(find.textContaining('比最高值少 5').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('ring legend keeps all shares visible and updates the center',
      (tester) async {
    final source = fence(
        '{"type":"donut","unit":"元","data":[["交通",30],["餐饮",70],["门票",0]]}');
    await tester.pumpWidget(answer(source));
    expect(find.byTooltip('复制当前结果'), findsNothing);
    expect(find.text('70%'), findsNWidgets(2));
    expect(find.text('30%'), findsOneWidget);
    await tester.tap(find.text('交通'));
    await tester.pumpAndSettle();
    expect(find.text('30%'), findsNWidgets(2));
    await tester.tap(find.text('门票'));
    await tester.pumpAndSettle();
    expect(find.text('0%'), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'line selection tracks the pointer and stays local across theme changes',
      (tester) async {
    final source = fence(
        '{"type":"line","title":"本周变化","data":[["周一",-10],["周二",5],["周三",0]]}');
    await tester.pumpWidget(answer(source));
    expect(find.text('周三 · 0').hitTestable(), findsOneWidget);
    final plot = find
        .descendant(
            of: find.byType(InlineView), matching: find.byType(GestureDetector))
        .last;
    await tester.tapAt(tester.getCenter(plot));
    await tester.pumpAndSettle();
    expect(find.text('周二 · 5').hitTestable(), findsOneWidget);
    await tester.pumpWidget(answer(source, olive: true));
    await tester.pumpAndSettle();
    expect(find.text('周二 · 5').hitTestable(), findsOneWidget);
    await tester.drag(plot, const Offset(-125, 0));
    await tester.pumpAndSettle();
    expect(find.text('周一 · -10').hitTestable(), findsOneWidget);
  });

  testWidgets('parallel stages keep their meaning at large text sizes',
      (tester) async {
    final source = fence(
        '{"type":"flowchart","steps":["准备",["主菜","配菜","饮品"],["摆盘","摆餐具"],"开饭"]}');
    await tester.pumpWidget(answer(source, scale: 1.8));
    expect(find.text('同时进行'), findsNWidgets(2));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(answer(source, width: 400));
    await tester.pumpAndSettle();
    expect(find.text('同时进行'), findsNothing);
    expect(tester.getCenter(find.text('主菜')).dy,
        tester.getCenter(find.text('饮品')).dy);
    expect(tester.takeException(), isNull);
  });
}
