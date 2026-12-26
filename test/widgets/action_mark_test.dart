import 'dart:convert';
import 'dart:typed_data';

import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const marks = ValueKey('action-marks');
  const edge = 24;
  Future<void> fitCatalog(WidgetTester tester) async {
    await tester.binding
        .setSurfaceSize(Size(320, edge * ActionGlyph.values.length + 40.0));
    addTearDown(() => tester.binding.setSurfaceSize(null));
  }

  Widget catalog(
          {required bool running, bool reduced = false, ThemeData? theme}) =>
      MaterialApp(
        theme: theme,
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: reduced),
          child: Center(
            child: RepaintBoundary(
              key: marks,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final glyph in ActionGlyph.values)
                    ActionMark(
                        glyph: glyph, running: running, size: edge.toDouble()),
                ],
              ),
            ),
          ),
        ),
      );

  // Compare frames within one test run, without depending on a platform golden.
  Future<List<Uint8List>> frames(WidgetTester tester) async {
    final boundary =
        tester.renderObject<RenderRepaintBoundary>(find.byKey(marks));
    final data = await tester.runAsync(() async {
      final image = await boundary.toImage();
      final bytes = await image.toByteData();
      image.dispose();
      return bytes!.buffer.asUint8List();
    });
    const stride = edge * edge * 4;
    return [
      for (final glyph in ActionGlyph.values)
        Uint8List.sublistView(
            data!, glyph.index * stride, (glyph.index + 1) * stride)
    ];
  }

  testWidgets('each action moves and returns to its own resting artwork',
      (tester) async {
    await fitCatalog(tester);
    final theme = AppTheme.light();
    await tester.pumpWidget(catalog(running: false, theme: theme));
    final still = await frames(tester);
    expect(
        still.map(base64Encode).toSet(), hasLength(ActionGlyph.values.length));
    await tester.pumpWidget(catalog(running: true, theme: theme));
    final start = await frames(tester);
    await tester.pump(const Duration(milliseconds: 370));
    final next = await frames(tester);
    for (final glyph in ActionGlyph.values) {
      expect(next[glyph.index], isNot(orderedEquals(start[glyph.index])),
          reason: glyph.name);
    }
    await tester.pumpWidget(catalog(running: false, theme: theme));
    await tester.pumpAndSettle();
    expect(await frames(tester), equals(still));
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('reduced motion stops live actions in dark mode', (tester) async {
    await fitCatalog(tester);
    final theme = AppTheme.dark();
    await tester.pumpWidget(catalog(running: true, theme: theme));
    await tester.pump(const Duration(milliseconds: 280));
    await tester
        .pumpWidget(catalog(running: true, reduced: true, theme: theme));
    await tester.pumpAndSettle();
    final frozen = await frames(tester);
    await tester.pump(const Duration(seconds: 1));
    expect(await frames(tester), equals(frozen));
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('standalone cards can render without theme extensions',
      (tester) async {
    await fitCatalog(tester);
    await tester.pumpWidget(catalog(running: false));
    expect(find.byType(ActionMark), findsNWidgets(ActionGlyph.values.length));
    expect(tester.takeException(), isNull);
  });
}
