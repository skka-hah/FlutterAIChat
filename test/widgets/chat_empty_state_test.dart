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

      for (final label in ['解释概念', '润色文字', '比较选项', '制定计划']) {
        final chip = find.text(label);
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
