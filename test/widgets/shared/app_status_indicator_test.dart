import 'dart:typed_data';

import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:ai_chat/widgets/shared/app_status_indicator.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const boundary = ValueKey('status');
  Widget scene(AppThemeSpec spec, AppStatusPhase phase,
          {bool reduced = false, Key? key}) =>
      MaterialApp(
        theme: AppTheme.fromSpec(spec),
        themeAnimationDuration: Duration.zero,
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: reduced),
          child: Center(
            child: RepaintBoundary(
              key: boundary,
              child:
                  AppStatusIndicator(key: key, phase: phase, label: phase.name),
            ),
          ),
        ),
      );

  Future<Uint8List> frame(WidgetTester tester) async {
    final render =
        tester.renderObject<RenderRepaintBoundary>(find.byKey(boundary));
    return (await tester.runAsync(() async {
      final image = await render.toImage();
      final data = await image.toByteData();
      image.dispose();
      return data!.buffer.asUint8List();
    }))!;
  }

  for (final spec in AppThemeSpec.builtInThemes()) {
    testWidgets('${spec.id} only live work loops, then settles once in place',
        (tester) async {
      await tester.pumpWidget(scene(spec, AppStatusPhase.running));
      await tester.pump();
      final start = await frame(tester);
      await tester.pump(spec.core.motion.sweep ~/ 4);
      expect(await frame(tester), isNot(orderedEquals(start)));
      await tester.pumpWidget(scene(spec, AppStatusPhase.success));
      expect(find.byType(ActionMark), findsNothing);
      final arrival = await frame(tester);
      final bounds = tester.getRect(find.byKey(boundary));
      await tester.pump(spec.core.motion.quick);
      final settled = await frame(tester);
      expect(settled, isNot(orderedEquals(arrival)));
      expect(tester.getRect(find.byKey(boundary)), bounds);
      await tester.pumpWidget(scene(spec, AppStatusPhase.success));
      expect(await frame(tester), orderedEquals(settled));
      await tester.pumpWidget(
          scene(spec, AppStatusPhase.success, key: const ValueKey('history')));
      expect(await frame(tester), orderedEquals(settled));
      expect(tester.binding.transientCallbackCount, 0);
    });
  }

  testWidgets(
      'waiting and interruption remove the loop immediately, including rapid changes',
      (tester) async {
    final spec = AppThemeSpec.light();
    for (final phase in [
      AppStatusPhase.queued,
      AppStatusPhase.waiting,
      AppStatusPhase.error,
      AppStatusPhase.interrupted,
      AppStatusPhase.idle
    ]) {
      await tester.pumpWidget(scene(spec, AppStatusPhase.running));
      await tester.pumpWidget(scene(spec, phase));
      expect(find.byType(ActionMark), findsNothing);
      expect(find.bySemanticsLabel(phase.name), findsOneWidget);
      expect(tester.binding.transientCallbackCount, 0);
    }
    await tester.pumpWidget(scene(spec, AppStatusPhase.running));
    await tester.pumpWidget(scene(spec, AppStatusPhase.success));
    await tester.pump(spec.core.motion.quick ~/ 2);
    await tester.pumpWidget(scene(spec, AppStatusPhase.running));
    await tester.pumpWidget(scene(spec, AppStatusPhase.waiting));
    expect(find.bySemanticsLabel('waiting'), findsOneWidget);
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets(
      'reduced motion keeps status readable with no loop or completion replay',
      (tester) async {
    final spec = AppThemeSpec.light();
    await tester.pumpWidget(scene(spec, AppStatusPhase.running));
    await tester.pumpWidget(scene(spec, AppStatusPhase.running, reduced: true));
    expect(find.bySemanticsLabel('running'), findsOneWidget);
    expect(tester.binding.transientCallbackCount, 0);
    await tester.pumpWidget(scene(spec, AppStatusPhase.success, reduced: true));
    final still = await frame(tester);
    expect(tester.binding.transientCallbackCount, 0);
    await tester.pumpWidget(scene(spec, AppStatusPhase.success));
    expect(await frame(tester), orderedEquals(still));
    expect(tester.binding.transientCallbackCount, 0);
  });
}
