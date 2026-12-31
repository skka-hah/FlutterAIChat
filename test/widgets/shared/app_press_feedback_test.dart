import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/shared/app_press_feedback.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/press_feedback.dart';

void main() {
  const target = ValueKey('target');

  Future<void> pump(
    WidgetTester tester, {
    bool reduced = false,
    bool enabled = true,
    double scale = .97,
    VoidCallback? onTap,
  }) =>
      tester.pumpWidget(MaterialApp(
        theme: AppTheme.light(),
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: reduced),
          child: Scaffold(
            body: ListView(children: [
              const SizedBox(height: 40),
              Center(
                child: AppPressFeedback(
                  key: target,
                  enabled: enabled,
                  pressedScale: scale,
                  shape: const CircleBorder(),
                  child: GestureDetector(
                    onTap: enabled ? onTap : null,
                    // An opaque disc must not hide the feedback.
                    child: Container(
                      width: 44,
                      height: 44,
                      decoration: const BoxDecoration(
                          color: Color(0xFFE8E4DC), shape: BoxShape.circle),
                    ),
                  ),
                ),
              ),
            ]),
          ),
        ),
      ));

  double scaleOf(WidgetTester tester) =>
      tester.widget<AnimatedScale>(find.byType(AnimatedScale)).scale;

  testWidgets('tint shows above opaque content from pointer down in a list',
      (tester) async {
    var taps = 0;
    await pump(tester, onTap: () => taps++);
    await expectVisiblePressFeedback(tester, find.byKey(target));
    expect(taps, 1);
  });

  testWidgets('reduced motion keeps a static tint without scaling',
      (tester) async {
    await pump(tester, reduced: true);
    await expectVisiblePressFeedback(tester, find.byKey(target));
    final press =
        await tester.startGesture(tester.getCenter(find.byKey(target)));
    await tester.pump();
    expect(scaleOf(tester), 1);
    await press.cancel();
  });

  testWidgets('rows tint without scaling and disabled controls stay still',
      (tester) async {
    await pump(tester, scale: 1);
    final press =
        await tester.startGesture(tester.getCenter(find.byKey(target)));
    await tester.pump(const Duration(milliseconds: 50));
    expect(scaleOf(tester), 1);
    await press.cancel();
    await tester.pumpAndSettle();
    await pump(tester, enabled: false);
    await expectNoPressFeedback(tester, find.byKey(target));
  });

  testWidgets('button overlay keeps hover and focus but leaves press',
      (tester) async {
    final overlay = AppPressFeedback.inklessOverlay(Colors.black);
    expect(overlay.resolve({WidgetState.pressed}), Colors.transparent);
    expect(overlay.resolve({WidgetState.hovered}), isNotNull);
    expect(overlay.resolve({}), isNull);
  });
}
