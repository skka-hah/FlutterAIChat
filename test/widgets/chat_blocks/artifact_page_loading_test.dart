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
                child: ArtifactPageLoading(
                  generating: generating,
                  height: height,
                ),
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
      expect(find.text('正在编排页面'), findsOneWidget);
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
      expect(find.textContaining('逐步显示'), findsOneWidget);

      await tester.pumpWidget(scene(theme: theme, generating: false));
      expect(find.text('正在打开页面'), findsOneWidget);
      expect(find.textContaining('逐步显示'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.binding.transientCallbackCount, 0);
    });
  }

  testWidgets('compact restored page leaves room for enlarged type',
      (tester) async {
    await tester
        .pumpWidget(scene(theme: AppTheme.light(), height: 180, scale: 2));
    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.byKey(illustration)).height, 180);
  });
}
