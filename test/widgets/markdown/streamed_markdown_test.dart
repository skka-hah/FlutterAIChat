import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/inline_components/component_markdown.dart';
import 'package:ai_chat/widgets/markdown/flutter_markdown_impl.dart';
import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // Table cells and embedded component text render their own Markdown.
  final body = find.byElementPredicate((element) =>
      element.widget is MarkdownBody &&
      element.findAncestorWidgetOfExactType<MarkdownBody>() == null);
  List<MarkdownBody> sections(WidgetTester tester) =>
      tester.widgetList<MarkdownBody>(body).toList();
  Future<void> show(WidgetTester tester, String input,
      {bool streaming = true, bool dark = false}) async {
    await tester.pumpWidget(MaterialApp(
      theme: dark ? AppTheme.dark() : AppTheme.light(),
      home: Scaffold(
        body: SingleChildScrollView(
          child: ComponentPhase(
            streaming: streaming,
            child: FlutterMarkdownImpl(data: input, components: true),
          ),
        ),
      ),
    ));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(sections(tester).map((b) => b.data).join(), input);
  }

  final paragraphs =
      'A complete paragraph with **emphasis** and 等宽文字。\n\n' * 27;

  testWidgets(
      'append reuses sealed Markdown and preserves mixed layout through completion',
      (tester) async {
    final prefix = '$paragraphs## Heading\n\n';
    await show(tester, '${prefix}Working');
    final initial = sections(tester);
    expect(initial.length, greaterThan(1));
    final full = '${prefix}Working details\n\n| A | B |\n|---|---|\n| 1 | 2 |';
    await show(tester, full);
    expect(sections(tester).first, same(initial.first));
    final height =
        tester.getSize(find.byType(FlutterMarkdownImpl).first).height;
    await show(tester, full, streaming: false);
    expect(
        tester.getSize(find.byType(FlutterMarkdownImpl).first).height, height);
    await show(tester, 'Replaced', streaming: false);
    expect(body, findsOneWidget);
    await show(tester, full, streaming: false);
    expect(body, findsOneWidget);
    expect(tester.getSize(find.byType(FlutterMarkdownImpl).first).height,
        closeTo(height, 0.01));
  });

  testWidgets(
      'code fences and list continuations own their internal blank lines',
      (tester) async {
    final code = '```text\n$paragraphs# literal';
    await show(tester, code);
    expect(body, findsOneWidget);
    await show(tester, '$code\n```\n\nFollowing text');
    expect(sections(tester).first.data, contains('# literal\n```'));
    final list = '- first\n\n${'  paragraph\n\n' * 110}  last\n- second';
    await show(tester, list);
    expect(body, findsOneWidget);
  });

  testWidgets(
      'late link definitions and source revisions invalidate earlier segments',
      (tester) async {
    final first = '[Read][r]\n\n${paragraphs}Tail';
    await show(tester, first);
    expect(sections(tester).length, greaterThan(1));
    await show(tester, '$first\n\n[r]: https://example.org');
    expect(body, findsOneWidget);
    await show(tester, 'A replacement', dark: true);
    expect(body, findsOneWidget);
  });

  testWidgets('open math and component fences are not cut at blank lines',
      (tester) async {
    await show(tester, '\\[\n${paragraphs}x');
    expect(body, findsOneWidget);
    await show(tester, '```component\n${paragraphs}unfinished');
    expect(body, findsOneWidget);
    expect(find.text('正在生成…'), findsOneWidget);
    await show(tester, '```component\n${paragraphs}unfinished',
        streaming: false);
    expect(find.text('内容未生成完整'), findsOneWidget);
  });
}
