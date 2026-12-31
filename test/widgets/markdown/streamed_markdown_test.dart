import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/answer_ui/answer_ui_markdown_bridge.dart';
import 'package:ai_chat/widgets/markdown/code_widget.dart';
import 'package:ai_chat/widgets/markdown/flutter_markdown_impl.dart';
import 'package:ai_chat/widgets/markdown/table_edge_fade_scroll_shell.dart';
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
          child: AnswerUiPhase(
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

  testWidgets('a short answer uses only the height of its text',
      (tester) async {
    for (final streaming in [true, false]) {
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: Align(
            child: AnswerUiPhase(
              streaming: streaming,
              child: const FlutterMarkdownImpl(data: 'Short answer'),
            ),
          ),
        ),
      ));
      expect(tester.getSize(find.byType(FlutterMarkdownImpl)).height,
          tester.getSize(find.text('Short answer')).height);
    }
  });

  testWidgets('prose after a lone code block keeps its wrap choice',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const code = '~~~dart\nfinal destination = "International Airport";\n~~~';
    await show(tester, code);
    final block = find.byType(CodeBlockWidget);
    final wrapped = tester.getSize(block).height;
    await tester.tap(find.byTooltip('关闭自动换行'));
    await tester.pumpAndSettle();
    final unwrapped = tester.getSize(block).height;
    expect(unwrapped, lessThan(wrapped));
    for (final streaming in [true, false]) {
      await show(tester, '$code\n\nMore details.', streaming: streaming);
      expect(find.byTooltip('开启自动换行'), findsOneWidget);
      expect(tester.getSize(block).height, unwrapped);
      expect(tester.getTopLeft(find.text('More details.')).dy,
          closeTo(tester.getBottomLeft(block).dy + 10, .01));
    }
  });

  testWidgets('prose after a lone table keeps the visible columns',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const table = '| Origin | Destination | Platform | Status |\n'
        '| --- | --- | --- | --- |\n'
        '| North Square | International Airport | 15 | On time |';
    await show(tester, table);
    final first = find.text('North Square', findRichText: true);
    final shell = find.byType(TableEdgeFadeScrollShell);
    final x = tester.getTopLeft(first).dx;
    await tester.drag(shell, const Offset(-125, 0));
    await tester.pumpAndSettle();
    final scrolled = tester.getTopLeft(first);
    expect(scrolled.dx, lessThan(x));
    for (final streaming in [true, false]) {
      await show(tester, '$table\n\nMore details.', streaming: streaming);
      expect(tester.getTopLeft(first), scrolled);
    }
  });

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

  testWidgets('open math and ui fences are not cut at blank lines',
      (tester) async {
    await show(tester, '\\[\n${paragraphs}x');
    expect(body, findsOneWidget);
    final openUi = '```ui\nroot = Stack([\n\n${'  Title("Item"),\n\n' * 40}';
    await show(tester, openUi);
    expect(body, findsOneWidget);
    expect(find.text('正在构建界面…'), findsOneWidget);
    await show(tester, openUi, streaming: false);
    expect(find.text('这部分内容暂时无法显示'), findsOneWidget);
  });
}
