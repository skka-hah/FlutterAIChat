import 'dart:typed_data';

import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/chat_blocks/artifact_page_loading.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const illustration = ValueKey('loading-art');

  Widget scene({
    required ThemeData theme,
    bool generating = true,
    bool reduce = false,
    double height = 440,
    double scale = 1,
    DateTime? progress,
    bool visible = true,
  }) =>
      MaterialApp(
        theme: theme,
        home: MediaQuery(
          data: MediaQueryData(
            disableAnimations: reduce,
            textScaler: TextScaler.linear(scale),
          ),
          child: Scaffold(
            body: SizedBox(
              width: 280,
              child: RepaintBoundary(
                key: illustration,
                child: TickerMode(
                    enabled: visible,
                    child: ArtifactPageLoading(
                      generating: generating,
                      height: height,
                      lastProgressAt: progress,
                    )),
              ),
            ),
          ),
        ),
      );

  Future<Uint8List> capture(WidgetTester tester) async {
    final box =
        tester.renderObject<RenderRepaintBoundary>(find.byKey(illustration));
    final bytes = await tester.runAsync(() async {
      final image = await box.toImage();
      final result = await image.toByteData();
      image.dispose();
      return result!.buffer.asUint8List();
    });
    return bytes!;
  }

  for (final dark in [false, true]) {
    testWidgets(
        'loading continues through pauses and respects reduced motion '
        '(dark=$dark)', (tester) async {
      final theme = dark ? AppTheme.dark() : AppTheme.light();
      await tester.pumpWidget(scene(theme: theme));
      expect(find.text('正在编写图解'), findsOneWidget);
      final size = tester.getSize(find.byKey(illustration));
      // The entrance is long over. No new HTML is arriving.
      await tester.pump(const Duration(seconds: 9));
      final first = await capture(tester);
      await tester.pump(const Duration(milliseconds: 430));
      expect(await capture(tester), isNot(orderedEquals(first)));
      expect(tester.getSize(find.byKey(illustration)), size);
      await tester.pumpWidget(scene(theme: theme, reduce: true));
      await tester.pumpAndSettle();
      final still = await capture(tester);
      await tester.pump(const Duration(milliseconds: 430));
      expect(await capture(tester), orderedEquals(still));
      expect(tester.binding.transientCallbackCount, 0);
      expect(find.textContaining('预览就绪'), findsOneWidget);

      await tester.pumpWidget(scene(theme: theme, generating: false));
      expect(find.text('正在打开页面'), findsOneWidget);
      expect(find.textContaining('预览就绪'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.binding.transientCallbackCount, 0);
    });
  }

  testWidgets('stalled authoring freezes strokes and resumes on real progress',
      (tester) async {
    await tester.pumpWidget(scene(
        theme: AppTheme.light(),
        progress: DateTime.now().subtract(const Duration(seconds: 21))));
    expect(find.text('等待新内容'), findsOneWidget);
    final first = await capture(tester);
    await tester.pump(const Duration(milliseconds: 430));
    expect(await capture(tester), orderedEquals(first));
    await tester
        .pumpWidget(scene(theme: AppTheme.light(), progress: DateTime.now()));
    expect(find.text('正在编写图解'), findsOneWidget);
    final resumed = await capture(tester);
    await tester.pump(const Duration(milliseconds: 430));
    expect(await capture(tester), isNot(orderedEquals(resumed)));
    await tester.pumpWidget(scene(
        theme: AppTheme.light(), progress: DateTime.now(), visible: false));
    final offscreen = await capture(tester);
    await tester.pump(const Duration(milliseconds: 430));
    expect(await capture(tester), orderedEquals(offscreen));
    expect(tester.binding.transientCallbackCount, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('cached authoring stops when scrolled outside the viewport',
      (tester) async {
    final scroll = ScrollController();
    await tester.pumpWidget(MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
            body: SizedBox(
                height: 220,
                child:
                    ListView(controller: scroll, cacheExtent: 2000, children: [
                  ArtifactPageLoading(
                      height: 196,
                      generating: true,
                      lastProgressAt: DateTime.now()),
                  const SizedBox(height: 1200)
                ])))));
    await tester.pump();
    expect(tester.binding.transientCallbackCount, greaterThan(0));
    scroll.jumpTo(450);
    await tester.pump();
    await tester.pump();
    expect(
        find.byType(ArtifactPageLoading, skipOffstage: false), findsOneWidget);
    expect(tester.binding.transientCallbackCount, 0);
    scroll.jumpTo(0);
    await tester.pump();
    await tester.pump();
    expect(tester.binding.transientCallbackCount, greaterThan(0));
    await tester.pumpWidget(const SizedBox.shrink());
    scroll.dispose();
  });

  testWidgets('compact restored page leaves room for enlarged type',
      (tester) async {
    await tester
        .pumpWidget(scene(theme: AppTheme.light(), height: 180, scale: 2));
    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.byKey(illustration)).height, 180);
  });
}
