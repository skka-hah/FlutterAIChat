import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/shared/app_fields.dart';
import 'package:ai_chat/widgets/shared/app_press_feedback.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
      'press follows one pointer, clears on drag and respects reduced motion',
      (tester) async {
    var taps = 0;
    Future<void> pump({bool reduced = false, bool enabled = true}) =>
        tester.pumpWidget(MaterialApp(
          theme: AppTheme.light(),
          home: MediaQuery(
              data: MediaQueryData(disableAnimations: reduced),
              child: Scaffold(
                  body: Center(
                      child: AppPressFeedback(
                enabled: enabled,
                child: TextButton(
                    onPressed: enabled ? () => taps++ : null,
                    child: const Text('预览')),
              )))),
        ));
    double scale() =>
        tester.widget<AnimatedScale>(find.byType(AnimatedScale)).scale;
    await pump();
    final center = tester.getCenter(find.byType(AppPressFeedback));
    final first = await tester.startGesture(center);
    await tester.pump();
    expect(scale(), lessThan(1));
    final second = await tester.startGesture(center);
    await second.cancel();
    await tester.pump();
    expect(scale(), lessThan(1));
    await first.moveBy(const Offset(0, 90));
    await tester.pump();
    expect(scale(), 1);
    await first.up();
    await tester.pumpAndSettle();
    expect(taps, 0);
    final held = await tester.startGesture(center);
    await pump(enabled: false);
    await pump();
    expect(scale(), 1);
    await held.cancel();
    await pump(reduced: true);
    final reduced = await tester.startGesture(center);
    await tester.pump();
    expect(scale(), 1);
    await reduced.up();
    await tester.pumpAndSettle();
    expect(taps, 1);
  });

  testWidgets(
      'configuration fields keep labels, credentials hidden and readable validation',
      (tester) async {
    final controller = TextEditingController(text: 'test-only-key');
    addTearDown(controller.dispose);
    await tester.pumpWidget(MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
            body: SizedBox(
                width: 280,
                child: MediaQuery(
                    data:
                        const MediaQueryData(textScaler: TextScaler.linear(2)),
                    child: ListView(children: [
                      AppTextInputField(
                          label: '访问密钥',
                          hintText: '请输入',
                          controller: controller,
                          obscureText: true,
                          errorText: '密钥不可用，请检查后再试'),
                      AppSelectField(
                          label: '模型',
                          placeholder: '选择',
                          valueText: '示例',
                          onTap: () {}),
                    ]))))));
    final field = tester.getSemantics(find.byType(TextField));
    expect(field.label, contains('访问密钥'));
    expect(field.value, isNot(contains('test-only-key')));
    final picker = tester.getSemantics(find.byType(InkWell).last);
    expect(picker.label, contains('模型'));
    expect(picker.label, contains('示例'));
    final message = find.text('密钥不可用，请检查后再试');
    expect(tester.getSize(message).height, greaterThan(40));
    expect(tester.takeException(), isNull);
  });
}
