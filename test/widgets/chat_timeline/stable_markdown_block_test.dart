import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/markdown/flutter_markdown_impl.dart';
import 'package:ai_chat/widgets/chat_timeline/stable_markdown_block.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
      'stable markdown block keeps markdown subtree identity for unchanged content',
      (tester) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    Widget page(String identity) => MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: ListView(
              cacheExtent: 0,
              controller: scroll,
              children: [
                StableMarkdownBlock(
                  cacheKey: identity,
                  child: FlutterMarkdownImpl(data: '# Title\n\n$identity'),
                ),
                const SizedBox(height: 1800),
              ],
            ),
          ),
        );
    await tester.pumpWidget(page('message-2'));
    final markdown = find.byType(FlutterMarkdownImpl);
    final initial = tester.element(markdown);
    scroll.jumpTo(1200);
    await tester.pumpAndSettle();
    expect(initial.mounted, isTrue);
    scroll.jumpTo(0);
    await tester.pumpAndSettle();
    await tester.pumpWidget(page('message-2'));
    expect(tester.element(markdown), same(initial));
    await tester.pumpWidget(page('message-3'));
    expect(tester.element(markdown), isNot(same(initial)));
    expect(find.text('message-3', findRichText: true), findsWidgets);
  });
}
