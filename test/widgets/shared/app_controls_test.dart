import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/widgets/shared/app_choice_group.dart';
import 'package:ai_chat/widgets/shared/app_fields.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final spec in AppThemeSpec.builtInThemes()) {
    test('${spec.id} uses one surface and state system', () {
      final theme = AppTheme.fromSpec(spec);
      final style = theme.filledButtonTheme.style!;
      expect(style.backgroundColor!.resolve({}), spec.actionInk);
      expect(style.backgroundColor!.resolve({WidgetState.disabled}),
          spec.structuredSurface);
      expect(theme.cardTheme.color, spec.paper);
      expect(theme.dialogTheme.backgroundColor, spec.paper);
      expect(theme.bottomSheetTheme.backgroundColor, spec.paper);
      expect(theme.inputDecorationTheme.focusedBorder!.borderSide.color,
          spec.semantic.interaction.focus);
      expect(theme.inputDecorationTheme.errorBorder!.borderSide.color,
          spec.semantic.state.error);
      final ink = spec.actionInk.computeLuminance();
      expect(
          (spec.semantic.text.inverse.computeLuminance() + .05) / (ink + .05),
          greaterThanOrEqualTo(4.5));
    });
  }
  testWidgets('fields retain native validation, privacy and disabled semantics',
      (tester) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
            body: Column(children: [
          AppTextInputField(
              label: '凭证',
              controller: controller,
              hintText: '输入',
              obscureText: true,
              errorText: '必填'),
          AppSelectField(
              label: '模型',
              placeholder: '选择',
              enabled: false,
              onTap: () => fail('disabled')),
        ]))));
    expect(find.text('必填'), findsOneWidget);
    expect(tester.widget<EditableText>(find.byType(EditableText)).obscureText,
        isTrue);
    await tester.tap(find.text('选择'));
    expect(tester.takeException(), isNull);
  });
  for (final reduce in [false, true]) {
    testWidgets(
        'choice marker slides without a layout jump, reduced motion $reduce',
        (tester) async {
      int choice = 0;
      await tester.pumpWidget(MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
              body: MediaQuery(
                  data: MediaQueryData(disableAnimations: reduce),
                  child: StatefulBuilder(
                      builder: (context, update) => SizedBox(
                          width: 320,
                          child: AppChoiceGroup(
                              value: choice,
                              options: const {0: '按周', 1: '按月'},
                              onChanged: (int i) =>
                                  update(() => choice = i))))))));
      final marker = find
          .descendant(
              of: find.byType(AnimatedAlign),
              matching: find.byType(DecoratedBox))
          .first;
      final start = tester.getCenter(marker);
      final target = tester.getCenter(find.text('按月'));
      await tester.tap(find.text('按月'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      final mid = tester.getCenter(marker);
      expect(mid.dx, greaterThan(start.dx));
      if (reduce) {
        expect(mid.dx, closeTo(target.dx, 1));
      } else {
        expect(mid.dx, lessThan(target.dx));
      }
      await tester.pumpAndSettle();
      expect(tester.getCenter(marker).dx, closeTo(target.dx, 1));
      expect(tester.getCenter(find.text('按月')), target);
    });
  }
}
