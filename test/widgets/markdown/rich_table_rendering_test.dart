import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/inline_components/component_markdown.dart';
import 'package:ai_chat/widgets/markdown/flutter_markdown_impl.dart';
import 'package:ai_chat/widgets/markdown/table_edge_fade_scroll_shell.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _wrap(Widget child) => MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(body: SingleChildScrollView(child: child)),
    );

void main() {
  group('RichTableElementBuilder rendering', () {
    testWidgets('renders a Table inside TableEdgeFadeScrollShell',
        (tester) async {
      const data = '''
| a | b |
|---|---|
| 1 | 2 |
''';

      await tester.pumpWidget(_wrap(const FlutterMarkdownImpl(data: data)));
      await tester.pump();

      expect(find.byType(TableEdgeFadeScrollShell), findsOneWidget);
      expect(find.byType(Table), findsOneWidget);

      final Table table = tester.widget(find.byType(Table));
      expect(table.defaultColumnWidth, isA<TableColumnWidth>());
    });

    testWidgets('streamed rows update both edges without another scroll',
        (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      const short = '| A | B | C |\n|---|---|---|\n| 1 | 2 | 3 |';
      const longCell = '这是一行需要在窄屏上换行显示的长内容';
      const wide = '$short\n| $longCell | $longCell | 4 |';
      const wider = '$wide\n| 5 | 6 | $longCell |';
      final left = find.byKey(const ValueKey('table-edge-fade-left'));
      final right = find.byKey(const ValueKey('table-edge-fade-right'));
      Future<ScrollPosition> show(String source,
          {bool streaming = true}) async {
        await tester.pumpWidget(_wrap(ComponentPhase(
          streaming: streaming,
          child: FlutterMarkdownImpl(data: source, components: true),
        )));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        final scroll = find.descendant(
            of: find.byType(TableEdgeFadeScrollShell),
            matching: find.byType(Scrollable));
        return tester.state<ScrollableState>(scroll).position;
      }

      expect((await show(short)).maxScrollExtent, 0);
      expect(left, findsNothing);
      expect(right, findsNothing);
      expect((await show(wide)).maxScrollExtent, greaterThan(0));
      expect(right, findsOneWidget);
      expect(left, findsNothing);
      expect((await show(short)).maxScrollExtent, 0);
      expect(right, findsNothing);

      final position = await show(wide);
      final oldEnd = position.maxScrollExtent;
      position.jumpTo(oldEnd);
      await tester.pumpAndSettle();
      expect(left, findsOneWidget);
      expect(right, findsNothing);
      final expanded = await show(wider);
      expect(expanded.maxScrollExtent, greaterThan(oldEnd));
      expect(expanded.pixels, oldEnd);
      expect(left, findsOneWidget);
      expect(right, findsOneWidget);
      await show(wider, streaming: false);
      expect(left, findsOneWidget);
      expect(right, findsOneWidget);
    });

    testWidgets('viewport changes show and clear the fade without a drag',
        (tester) async {
      Future<void> resize(double width) async {
        await tester.pumpWidget(_wrap(SizedBox(
          width: width,
          child: const TableEdgeFadeScrollShell(
            child: SizedBox(width: 420, height: 64),
          ),
        )));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }

      final right = find.byKey(const ValueKey('table-edge-fade-right'));
      await resize(500);
      expect(right, findsNothing);
      await resize(280);
      expect(right, findsOneWidget);
      await resize(500);
      expect(right, findsNothing);
    });

    testWidgets('cell inline bold renders as a styled span, not literal **',
        (tester) async {
      const data = '''
| h |
|---|
| **bold** |
''';

      await tester.pumpWidget(_wrap(const FlutterMarkdownImpl(data: data)));
      await tester.pump();

      expect(find.textContaining('**bold**'), findsNothing);
      expect(find.textContaining('bold'), findsWidgets);
    });

    testWidgets('cell inline code renders as code (no backticks)',
        (tester) async {
      const data = '''
| h |
|---|
| `x` |
''';

      await tester.pumpWidget(_wrap(const FlutterMarkdownImpl(data: data)));
      await tester.pump();

      expect(find.textContaining('`x`'), findsNothing);
      expect(find.textContaining('x'), findsWidgets);
    });

    testWidgets('alignment attribute reaches a DefaultTextStyle in the cell',
        (tester) async {
      const data = '''
| L | C | R |
|:--|:-:|--:|
| 1 | 2 | 3 |
''';

      await tester.pumpWidget(_wrap(const FlutterMarkdownImpl(data: data)));
      await tester.pump();

      // The builder wraps each cell in a DefaultTextStyle whose textAlign
      // reflects the column alignment. Any DefaultTextStyle inside the
      // tree should report center alignment for the middle column.
      final defaultTextStyles = tester
          .widgetList<DefaultTextStyle>(find.byType(DefaultTextStyle))
          .toList();
      expect(
        defaultTextStyles.any((s) => s.textAlign == TextAlign.center),
        isTrue,
      );
    });

    testWidgets('short content still stays narrower than long content',
        (tester) async {
      const data = '''
| short | long                                              |
|-------|---------------------------------------------------|
| 1     | this is a much longer content cell expected wider |
''';

      await tester.pumpWidget(_wrap(const FlutterMarkdownImpl(data: data)));
      await tester.pump();

      final cells = tester
          .widgetList<TableCell>(find.byType(TableCell))
          .toList();
      expect(cells.length, greaterThanOrEqualTo(4));

      // The last two cells are the body row; the long-content cell width
      // should exceed the short-content cell width by a healthy margin.
      final shortRect = tester.getRect(find.byWidget(cells[2]));
      final longRect = tester.getRect(find.byWidget(cells[3]));
      expect(longRect.width, greaterThan(shortRect.width));
    });

    testWidgets('long cell content wraps at the per-column width cap',
        (tester) async {
      const detail = 'this is a long markdown table cell intended to wrap onto '
          'multiple lines when the available width is limited instead of '
          'stretching the whole table into one very long row';
      const data = '''
| field | detail |
|-------|--------|
| status | $detail |
''';

      await tester.binding.setSurfaceSize(const Size(320, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        _wrap(
          const SizedBox(
            width: 280,
            child: FlutterMarkdownImpl(data: data),
          ),
        ),
      );
      await tester.pump();

      final text = find.text(detail, findRichText: true);
      final paragraph = tester.renderObject<RenderParagraph>(text);
      final documentWidth =
          tester.getSize(find.byType(FlutterMarkdownImpl)).width;
      expect(paragraph.size.width, lessThanOrEqualTo(documentWidth));
      expect(paragraph.didExceedMaxLines, isFalse);
      final boxes = paragraph.getBoxesForSelection(
        const TextSelection(baseOffset: 0, extentOffset: detail.length),
      );
      expect(boxes.last.top, greaterThan(boxes.first.top));
    });
  });
}
