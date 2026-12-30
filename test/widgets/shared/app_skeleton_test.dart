import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:ai_chat/widgets/chat_message_list_skeleton.dart';
import 'package:ai_chat/widgets/shared/app_skeleton.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final spec in AppThemeSpec.builtInThemes()) {
    testWidgets(
        '${spec.id} history has one live mark and stationary message shapes',
        (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 660));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      Widget scene(bool reduced) => MaterialApp(
            theme: AppTheme.fromSpec(spec),
            themeAnimationDuration: Duration.zero,
            home: MediaQuery(
              data: MediaQueryData(
                  disableAnimations: reduced,
                  textScaler: const TextScaler.linear(2)),
              child: const Scaffold(body: ChatMessageListSkeleton()),
            ),
          );
      await tester.pumpWidget(scene(false));
      await tester.pump();
      final shapes = find.descendant(
          of: find.byType(AppSkeleton), matching: find.byType(DecoratedBox));
      final bounds = [
        for (final shape in shapes.evaluate())
          tester.getRect(find.byWidget(shape.widget))
      ];
      expect(bounds.length, greaterThan(2));
      expect(bounds.first.left, spec.core.spacing.md);
      expect(bounds.any((shape) => shape.right == 320 - spec.core.spacing.md),
          isTrue);
      expect(find.bySemanticsLabel('正在加载会话'), findsOneWidget);
      final mark = tester.widget<ActionMark>(find.byType(ActionMark));
      expect(mark.glyph, ActionGlyph.history);
      expect(mark.running, isTrue);
      await tester.pump(spec.core.motion.ambient ~/ 4);
      expect(tester.binding.transientCallbackCount, 1);
      await tester.pumpWidget(scene(true));
      await tester.pumpAndSettle();
      expect(tester.binding.transientCallbackCount, 0);
      expect(find.bySemanticsLabel('正在加载会话'), findsOneWidget);
      expect([
        for (final shape in shapes.evaluate())
          tester.getRect(find.byWidget(shape.widget))
      ], equals(bounds));
      expect(tester.takeException(), isNull);
    });
  }
}
