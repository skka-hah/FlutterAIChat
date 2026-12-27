import 'dart:convert';
import 'dart:typed_data';

import 'package:ai_chat/models/chat/active_turn_status_presentation.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:ai_chat/widgets/chat_blocks/unified_turn_status_bar.dart';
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
  Future<Uint8List> frame(WidgetTester tester) async {
    final boundary =
        tester.renderObject<RenderRepaintBoundary>(find.byKey(marks));
    return (await tester.runAsync(() async {
      final image = await boundary.toImage();
      final bytes = await image.toByteData();
      image.dispose();
      return bytes!.buffer.asUint8List();
    }))!;
  }

  Future<List<Uint8List>> frames(WidgetTester tester) async {
    final data = await frame(tester);
    const stride = edge * edge * 4;
    return [
      for (final glyph in ActionGlyph.values)
        Uint8List.sublistView(
            data, glyph.index * stride, (glyph.index + 1) * stride)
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

  testWidgets('application creation stays active during gaps without a preview',
      (tester) async {
    const status = ActiveTurnStatusPresentation(
      phase: ActiveTurnStatusPhase.streamingResponse,
      text: '正在创建应用',
      toolName: 'create_application',
      turnId: 'turn',
      sourceKind: ActiveTurnStatusSourceKind.runtimePreview,
      allowFloating: true,
    );
    Widget scene({bool reduced = false}) => MaterialApp(
          theme: AppTheme.light(),
          home: MediaQuery(
            data: MediaQueryData(disableAnimations: reduced),
            child: const Center(
              child: RepaintBoundary(
                key: marks,
                child: UnifiedTurnStatusBar(status: status),
              ),
            ),
          ),
        );
    await tester.pumpWidget(scene());
    await tester.pump(const Duration(seconds: 1));
    final mark = tester.widget<ActionMark>(find.byType(ActionMark));
    expect(mark.glyph, ActionGlyph.artifact);
    expect(mark.running, isTrue);
    final before = await frame(tester);
    await tester.pump(const Duration(milliseconds: 540));
    final middle = await frame(tester);
    await tester.pump(const Duration(milliseconds: 730));
    expect(middle, isNot(orderedEquals(before)));
    expect(await frame(tester), isNot(orderedEquals(middle)));
    await tester.pumpWidget(scene(reduced: true));
    await tester.pumpAndSettle();
    expect(tester.widget<ActionMark>(find.byType(ActionMark)).running, isFalse);
    expect(find.bySemanticsLabel('正在创建应用'), findsOneWidget);
    final still = await frame(tester);
    await tester.pump(const Duration(seconds: 1));
    expect(await frame(tester), orderedEquals(still));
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
