import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/widgets/shared/app_fields.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final spec in AppThemeSpec.builtInThemes()) {
    testWidgets('multiline draft survives validation and save on ${spec.id}',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);
      final draft = TextEditingController();
      final focus = FocusNode();
      addTearDown(draft.dispose);
      addTearDown(focus.dispose);
      const input = ValueKey('editor');
      Future<void> render({String? error, bool saving = false}) =>
          tester.pumpWidget(MaterialApp(
            theme: AppTheme.fromSpec(spec),
            home: Scaffold(
                body: AppTextArea(
              label: '内容',
              inputKey: input,
              controller: draft,
              focusNode: focus,
              helperText: '按回车换行',
              maxLength: 20,
              errorText: error,
              readOnly: saving,
            )),
          ));
      await render();
      expect(find.semantics.byLabel(RegExp('内容')), findsOneWidget);
      await tester.enterText(find.byKey(input), '第一行\n第二行');
      draft.selection = const TextSelection.collapsed(offset: 2);
      await render(error: '请检查内容');
      await tester.pumpAndSettle();
      expect(find.text('请检查内容'), findsOneWidget);
      expect(focus.hasFocus, isTrue);
      expect(draft.selection.baseOffset, 2);
      await render(saving: true);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(find.byKey(input)).readOnly, isTrue);
      expect(draft.text, '第一行\n第二行');
      expect(find.text('按回车换行'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
