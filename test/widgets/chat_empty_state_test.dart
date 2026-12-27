import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/chat_empty_state.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final dark in [false, true]) {
    testWidgets(
        'starters fit a narrow phone in ${dark ? "dark" : "light"} mode',
        (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 440));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final prompts = <String>[];
      await tester.pumpWidget(MaterialApp(
        theme: dark ? AppTheme.dark() : AppTheme.light(),
        home: Scaffold(
          body: MediaQuery(
            data: const MediaQueryData(
              disableAnimations: true,
              textScaler: TextScaler.linear(1.25),
            ),
            child: ChatEmptyState(onSuggestionSelected: prompts.add),
          ),
        ),
      ));

      for (final label in ['解释', '润色', '比较', '计划']) {
        final chip = find.text(label);
        final button =
            find.ancestor(of: chip, matching: find.byType(TextButton));
        expect(tester.getSize(button).shortestSide, greaterThanOrEqualTo(44));
        await tester.ensureVisible(chip);
        await tester.tap(chip);
        await tester.pump();
      }
      expect(prompts.toSet(), hasLength(4));
      expect(prompts.every((text) => text.trim().isNotEmpty), isTrue);
      expect(tester.takeException(), isNull);
    });
  }
}
