import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/chat_blocks/final_response_block.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const mobile =
      TargetPlatformVariant({TargetPlatform.iOS, TargetPlatform.android});

  Future<void> pumpAnswer(WidgetTester tester, List<String> quotes,
      {bool streaming = false}) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: SingleChildScrollView(
            child: FinalResponseBlock(
              title: '',
              text:
                  '第一段。\n\n**Spring** starts in March.\n\nSummer follows.\n\n最后一段。',
              isStreaming: streaming,
              onQuote: quotes.add,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> selectWord(WidgetTester tester) async {
    final paragraph = find.text('Spring starts in March.').last;
    await tester.longPressAt(
      tester.getTopLeft(paragraph) + const Offset(12, 12),
    );
    await tester.pumpAndSettle();
  }

  final quote = find.byTooltip('引用追问');
  final menu = find.text('引用追问');

  testWidgets('dragging across paragraphs quotes the final range with a break',
      (tester) async {
    final quotes = <String>[];
    await pumpAnswer(tester, quotes);
    Offset at(String text, int offset) {
      final paragraph = tester.renderObject<RenderParagraph>(find.descendant(
        of: find.text(text),
        matching: find.byType(RichText),
      ));
      final caret = paragraph.getOffsetForCaret(
        TextPosition(offset: offset),
        Rect.zero,
      );
      return paragraph.localToGlobal(caret + const Offset(1, 10));
    }

    final drag = await tester.startGesture(at('Spring starts in March.', 9));
    await tester.pump(kLongPressTimeout);
    await drag.moveTo(at('Summer follows.', 3));
    await drag.up();
    await tester.pumpAndSettle();
    await tester.tap(menu);
    await tester.pumpAndSettle();
    expect(quotes, ['starts in March.\nSummer']);
  }, variant: mobile);

  testWidgets('only the selected rendered text can be quoted from the menu',
      (tester) async {
    final quotes = <String>[];
    await pumpAnswer(tester, quotes);
    expect(menu, findsNothing);
    expect(find.text('复制'), findsNothing);
    await selectWord(tester);
    await tester.tap(menu);
    await tester.pumpAndSettle();
    expect(quotes, ['Spring']);
    expect(menu, findsNothing);
    expect(find.byTooltip('复制全文'), findsOneWidget);
  }, variant: mobile);

  testWidgets('select all still offers copy and never quotes the answer',
      (tester) async {
    final quotes = <String>[];
    await pumpAnswer(tester, quotes);
    await selectWord(tester);
    // Android may put Select All in the overflow menu on a narrow screen.
    final region =
        tester.state<SelectableRegionState>(find.byType(SelectableRegion));
    region.contextMenuButtonItems
        .singleWhere((item) => item.type == ContextMenuButtonType.selectAll)
        .onPressed!();
    await tester.pumpAndSettle();
    expect(menu, findsNothing);
    expect(find.text('复制'), findsOneWidget);
    final button = tester.widget<IconButton>(
      find.ancestor(of: quote, matching: find.byType(IconButton)),
    );
    expect(button.onPressed, isNull);
    expect(quotes, isEmpty);
    expect(find.text('选取引用片段'), findsNothing);
  }, variant: mobile);

  testWidgets('the footer lets the reader cancel or confirm a fragment',
      (tester) async {
    final quotes = <String>[];
    await pumpAnswer(tester, quotes);
    await tester.tap(quote);
    await tester.pumpAndSettle();
    expect(find.text('选取引用片段'), findsOneWidget);
    await tester.tap(quote.last);
    await tester.pumpAndSettle();
    expect(find.text('选取引用片段'), findsOneWidget);
    await tester.tapAt(const Offset(12, 12));
    await tester.pumpAndSettle();
    expect(quotes, isEmpty);
    expect(find.text('选取引用片段'), findsNothing);

    await tester.tap(quote);
    await tester.pumpAndSettle();
    await selectWord(tester);
    await tester.tap(quote.last);
    await tester.pumpAndSettle();
    expect(find.text('选取引用片段'), findsNothing);
    expect(quotes, ['Spring']);
  }, variant: mobile);

  testWidgets('the streaming menu never offers quoting', (tester) async {
    final quotes = <String>[];
    await pumpAnswer(tester, quotes, streaming: true);
    await selectWord(tester);
    expect(menu, findsNothing);
    expect(quote, findsNothing);
    expect(find.text('复制'), findsOneWidget);
  }, variant: mobile);
}
