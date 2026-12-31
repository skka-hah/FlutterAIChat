import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/markdown/flutter_markdown_impl.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Markdown rendering regressions', () {
    testWidgets('list items keep the same body font size as normal paragraphs',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(
            body: SingleChildScrollView(
              child: FlutterMarkdownImpl(
                data: 'Paragraph text\n\n- First item\n- Second item',
              ),
            ),
          ),
        ),
      );

      final paragraph = tester.widget<RichText>(
        find.byWidgetPredicate(
          (widget) =>
              widget is RichText &&
              widget.text.toPlainText() == 'Paragraph text',
        ),
      );
      final listItem = tester.widget<RichText>(
        find.byWidgetPredicate(
          (widget) =>
              widget is RichText && widget.text.toPlainText() == 'First item',
        ),
      );

      final paragraphSize = paragraph.text
          .getSpanForPosition(const TextPosition(offset: 0))
          ?.style
          ?.fontSize;
      final listSize = listItem.text
          .getSpanForPosition(const TextPosition(offset: 0))
          ?.style
          ?.fontSize;

      expect(paragraphSize, isNotNull);
      expect(listSize, paragraphSize);
    });

    testWidgets('table rendering keeps visible outer borders in Claude theme',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(
            body: SingleChildScrollView(
              child: FlutterMarkdownImpl(
                data: '| A | B |\n| --- | --- |\n| 1 | 2 |',
              ),
            ),
          ),
        ),
      );

      final table = tester.widget<Table>(find.byType(Table));
      final border = table.border;

      expect(border, isNotNull);
      expect(border!.top.color.a, greaterThan(0));
      expect(border.left.color.a, greaterThan(0));
      expect(border.right.color.a, greaterThan(0));
      expect(border.bottom.color.a, greaterThan(0));
    });

    testWidgets(
      'wide GFM tables keep formatted cells reachable by horizontal drag',
      (tester) async {
        const data = '''
| name | variety | region | category | code |
|------|---------|--------|----------|------|
| **apple** | Braeburn | South Island | Orchard fruit | `A17` |
| pear | Bartlett | Central Valley | Orchard fruit | B24 |
''';

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light(),
            home: const Scaffold(
              body: SingleChildScrollView(
                child: SizedBox(
                    width: 280, child: FlutterMarkdownImpl(data: data)),
              ),
            ),
          ),
        );
        await tester.pump();

        final first = find.text('apple', findRichText: true);
        final last = find.text('A17', findRichText: true);
        expect(first.hitTestable(), findsOneWidget);
        expect(last.hitTestable(), findsNothing);
        expect(
            find.textContaining('**apple**', findRichText: true), findsNothing);
        expect(find.textContaining('`A17`', findRichText: true), findsNothing);

        final width = tester.getSize(find.byType(FlutterMarkdownImpl)).width;
        await tester.drag(first, Offset(-width * 2, 0));
        await tester.pumpAndSettle();
        expect(last.hitTestable(), findsOneWidget);
        expect(first.hitTestable(), findsNothing);
      },
    );
  });
}
