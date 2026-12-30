import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/inline_components/component_markdown.dart';
import 'package:ai_chat/widgets/markdown/code_widget.dart';
import 'package:ai_chat/widgets/markdown/flutter_markdown_impl.dart';
import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<void> show(WidgetTester tester, String source,
      {bool streaming = false}) async {
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: SingleChildScrollView(
          child: ComponentPhase(
            streaming: streaming,
            child: FlutterMarkdownImpl(data: source, components: true),
          ),
        ),
      ),
    ));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(tester.widget<MarkdownBody>(find.byType(MarkdownBody).first).data,
        source);
  }

  void expectLabel(WidgetTester tester, String label, String body,
      {String prefix = ''}) {
    final text = '$prefix$label$body';
    final paragraphs = tester.widgetList<RichText>(find.byType(RichText));
    expect(paragraphs.map((p) => p.text.toPlainText()), contains(text));
    final paragraph =
        paragraphs.singleWhere((p) => p.text.toPlainText() == text);
    int weight(int offset) => paragraph.text
        .getSpanForPosition(TextPosition(offset: offset))!
        .style!
        .fontWeight!
        .value;
    expect(weight(prefix.length), greaterThanOrEqualTo(600));
    expect(weight(prefix.length + label.length - 1), greaterThanOrEqualTo(600));
    expect(weight(prefix.length + label.length), lessThan(600));
  }

  testWidgets('CJK list labels stay bold as the stream appends and reopens',
      (tester) async {
    const label = '- **平台：**';
    const full = '$label支持 iOS\n- **存储：**聊天记录';
    await show(tester, label, streaming: true);
    expect(find.textContaining('**', findRichText: true), findsNothing);
    await show(tester, full, streaming: true);
    expectLabel(tester, '平台：', '支持 iOS');
    expectLabel(tester, '存储：', '聊天记录');
    await show(tester, full);
    expectLabel(tester, '平台：', '支持 iOS');
    await tester.pumpWidget(const SizedBox.shrink());
    await show(tester, full);
    expectLabel(tester, '平台：', '支持 iOS');
    expectLabel(tester, '存储：', '聊天记录');
  });

  testWidgets('CJK punctuation can also open strong text inside a sentence',
      (tester) async {
    await show(
        tester, '查看**「文档」**了解更多。\n\n**系统：**iOS\n\n**普通**正文\n\n**Bold** text');
    expectLabel(tester, '「文档」', '了解更多。', prefix: '查看');
    expectLabel(tester, '系统：', 'iOS');
    expectLabel(tester, '普通', '正文');
    expectLabel(tester, 'Bold', ' text');
  });

  testWidgets('a CJK strong label still parses a nested link', (tester) async {
    await show(tester, '**[手册](https://example.org)：**查看步骤');
    expectLabel(tester, '手册：', '查看步骤');
    final text = tester.widget<RichText>(find.byWidgetPredicate((widget) =>
        widget is RichText && widget.text.toPlainText() == '手册：查看步骤'));
    final link = text.text.getSpanForPosition(const TextPosition(offset: 0));
    expect((link as TextSpan).recognizer, isNotNull);
  });

  testWidgets('escaped, unfinished, Latin and code examples stay literal',
      (tester) async {
    await show(tester, r'''
\*\*示例：\*\*保留

**未闭合：

**Note:**value

`**行内：**示例`

~~~text
- **代码：**示例
~~~
''');
    for (final text in ['**示例：**保留', '**未闭合：', '**Note:**value']) {
      expect(find.text(text, findRichText: true), findsOneWidget);
    }
    expect(
        tester.widget<CodeSegmentWidget>(find.byType(CodeSegmentWidget)).code,
        '**行内：**示例');
    expect(
        tester
            .widget<CodeBlockWidget>(find.byType(CodeBlockWidget))
            .code
            .trim(),
        '- **代码：**示例');
  });

  testWidgets('table cells preserve real and escaped CJK strong markers',
      (tester) async {
    await show(tester, r'''
| 说明 |
| --- |
| **存储：**聊天记录 |
| \*\*转义：\*\*保留 |
| `**行内：**示例` |
''');
    expectLabel(tester, '存储：', '聊天记录');
    expect(find.text('**转义：**保留', findRichText: true), findsOneWidget);
    expect(
        tester.widget<CodeSegmentWidget>(find.byType(CodeSegmentWidget)).code,
        '**行内：**示例');
  });
}
