import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/widgets/shared/app_alert.dart';
import 'package:ai_chat/widgets/shared/app_empty.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final spec in AppThemeSpec.builtInThemes()) {
    testWidgets('${spec.id} alerts and empty results wrap on a narrow display',
        (tester) async {
      var calls = 0;
      const message = '暂时无法读取保存的任务';
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.fromSpec(spec),
        home: MediaQuery(
          data: const MediaQueryData(
              textScaler: TextScaler.linear(2), disableAnimations: true),
          child: Scaffold(
            body: SizedBox(
              width: 280,
              child: SingleChildScrollView(
                child: Column(children: [
                  AppEmpty(
                    title: '暂无助手任务',
                    icon: Icons.assignment_outlined,
                    description: '交给助手的任务会显示在这里。',
                    action: TextButton(
                        onPressed: () => calls++, child: const Text('返回')),
                  ),
                  AppAlert(
                    message: message,
                    action: TextButton(
                        onPressed: () => calls++, child: const Text('重试')),
                  ),
                ]),
              ),
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      expect(tester.binding.transientCallbackCount, 0);
      final error = find.text(message);
      expect(tester.getSemantics(error), containsSemantics(isLiveRegion: true));
      final ink = tester.widget<Text>(error).style!.color!.computeLuminance();
      final background = spec.toolExceptionSurface.computeLuminance();
      expect((background + .05) / (ink + .05), greaterThanOrEqualTo(4.5));
      expect(calls, 0);
      for (final label in ['返回', '重试']) {
        final button = find.widgetWithText(TextButton, label);
        await tester.ensureVisible(button);
        expect(tester.getSize(button).shortestSide, greaterThanOrEqualTo(44));
        await tester.tap(button);
        await tester.pumpAndSettle();
      }
      expect(calls, 2);
      expect(tester.takeException(), isNull);
    });
  }
}
