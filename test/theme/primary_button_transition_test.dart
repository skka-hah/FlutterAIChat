import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/widgets/shared/app_async_button.dart';
import 'package:ai_chat/widgets/shared/app_press_feedback.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show RenderParagraph, RenderPhysicalShape;
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final spec in AppThemeSpec.builtInThemes()) {
    for (final reduced in [false, true]) {
      testWidgets(
          '${spec.id} solid buttons paint foreground and background together '
          '(reduced motion: $reduced)', (tester) async {
        final theme = AppTheme.fromSpec(spec);
        Widget scene({required bool enabled, bool busy = false}) {
          final press = enabled ? () {} : null;
          return MaterialApp(
            theme: theme,
            home: MediaQuery(
              data: MediaQueryData(disableAnimations: reduced),
              child: Scaffold(
                body: Column(children: [
                  FilledButton(onPressed: press, child: const Text('提交并继续')),
                  ElevatedButton(onPressed: press, child: const Text('确认')),
                  AppAsyncButton(
                    label: '保存',
                    busyLabel: '正在保存',
                    busy: busy,
                    onPressed: press,
                  ),
                ]),
              ),
            ),
          );
        }

        void checkPaint(
            String label, Color foreground, Color background, int frame) {
          final text = find.text(label);
          final paragraph = tester.renderObject<RenderParagraph>(text);
          final surface = tester
              .element(text)
              .findAncestorRenderObjectOfType<RenderPhysicalShape>()!;
          final reason = '$label frame $frame';
          expect(surface.color.toARGB32(), background.toARGB32(),
              reason: reason);
          expect(paragraph.text.style!.color!.toARGB32(), foreground.toARGB32(),
              reason: reason);
        }

        Future<void> transition(
            {required bool enabled, bool busy = false}) async {
          await tester.pumpWidget(scene(enabled: enabled, busy: busy));
          final foreground =
              enabled ? spec.semantic.text.inverse : theme.disabledColor;
          final background = enabled ? spec.actionInk : spec.structuredSurface;
          const tick = Duration(milliseconds: 16);
          // Include the state change itself, before the first animation tick.
          final frames =
              spec.core.motion.quick.inMilliseconds ~/ tick.inMilliseconds + 1;
          for (var frame = 0; frame <= frames; frame++) {
            if (frame > 0) await tester.pump(tick);
            checkPaint('提交并继续', foreground, background, frame);
            checkPaint('确认', foreground, background, frame);
            checkPaint(
                busy ? '正在保存' : '保存',
                busy ? spec.secondaryText : foreground,
                busy ? spec.structuredSurface : background,
                frame);
          }
        }

        await tester.pumpWidget(scene(enabled: false));
        await tester.pumpAndSettle();
        await transition(enabled: true);
        await transition(enabled: false);
        await transition(enabled: true);
        await transition(enabled: true, busy: true);
        await transition(enabled: true);

        final press =
            await tester.startGesture(tester.getCenter(find.text('保存')));
        await tester.pump();
        await tester.pump(spec.core.motion.instant);
        final ink = tester.widget<InkWell>(find.descendant(
            of: find.byType(AppAsyncButton), matching: find.byType(InkWell)));
        final states = ink.statesController!.value;
        expect(states, contains(WidgetState.pressed));
        // Press tint belongs to AppPressFeedback so native ink cannot stack.
        expect(ink.overlayColor!.resolve(states), Colors.transparent);
        final feedback =
            tester.widget<AppPressFeedback>(find.byType(AppPressFeedback));
        expect(feedback.tintColor, spec.semantic.text.inverse);
        expect(
            FilledButtonTheme.of(tester.element(find.text('确认')))
                .style!
                .overlayColor!
                .resolve({WidgetState.pressed}),
            spec.semantic.text.inverse.withValues(alpha: .12));
        final scale = tester.widget<AnimatedScale>(find.byType(AnimatedScale));
        expect(scale.scale, reduced ? 1 : lessThan(1));
        await press.cancel();
        await tester.pumpAndSettle();
      });
    }
  }
}
