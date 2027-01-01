import 'dart:async';

import 'package:ai_chat/theme/app_motion.dart';
import 'package:ai_chat/theme/app_radius.dart';
import 'package:ai_chat/theme/app_spacing.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/theme/app_typography.dart';
import 'package:ai_chat/theme/document_font_preview_scope.dart';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart' show SpringSimulation;
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('panel motion preserves release velocity and settles without recoil',
      () {
    for (final spec in AppThemeSpec.builtInThemes()) {
      final motion = spec.core.motion;
      for (final speed in [-180.0, 0.0, 180.0]) {
        final spring = SpringSimulation(motion.panelSpring, 24, 0, speed);
        expect(spring.x(0), 24);
        expect(spring.dx(0), closeTo(speed, .01));
        final duration = motion.standard.inMilliseconds / 1000;
        expect(spring.x(duration / 2), inExclusiveRange(0, 24));
        expect(spring.x(duration), inInclusiveRange(0, .5));
        expect(spring.x(2 * duration), closeTo(0, .01));
      }
    }
  });

  testWidgets('opaque page transitions separate outgoing and incoming text',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light().copyWith(platform: TargetPlatform.android),
      home: const Scaffold(body: Text('Provider 列表')),
    ));
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    final route = MaterialPageRoute<void>(
      builder: (_) => const Scaffold(body: Text('新增 Provider')),
    );
    unawaited(navigator.push(route));
    await tester.pump();

    void checkTransition() {
      final fades = tester
          .widgetList<FadeTransition>(
            find.ancestor(
                of: find.text('新增 Provider'),
                matching: find.byType(FadeTransition)),
          )
          .toList();
      final content = fades.first.opacity.value;
      final cover = fades.last.opacity.value;
      expect(content == 0 || cover == 1, isTrue);
    }

    for (var i = 0; i < 5; i++) {
      await tester.pump(route.transitionDuration ~/ 5);
      checkTransition();
    }
    await tester.pumpAndSettle();
    navigator.pop();
    for (var i = 0; i < 4; i++) {
      await tester.pump(route.reverseTransitionDuration ~/ 5);
      checkTransition();
    }
    await tester.pumpAndSettle();
    expect(find.text('Provider 列表'), findsOneWidget);
  });

  test('light theme exposes theme spec extensions', () {
    final theme = AppTheme.light();

    expect(theme.extension<AppThemeSpec>(), isNotNull);
    expect(theme.extension<AppSpacing>(), isNotNull);
    expect(theme.extension<AppRadius>(), isNotNull);
    expect(theme.extension<AppMotion>(), isNotNull);
  });

  test('light theme exposes calm light chat semantics', () {
    final theme = AppTheme.light();
    final spec = AppTheme.light().extension<AppThemeSpec>();

    expect(theme.colorScheme.brightness, Brightness.light);
    expect(theme.scaffoldBackgroundColor, const Color(0xFFFCFBF9));
    expect(spec, isNotNull);
    expect(spec!.id, 'claude');
    expect(spec.chatBackground, const Color(0xFFFCFBF9));
    expect(spec.settingsPanelBackground, const Color(0xFFFFFFFF));
    expect(spec.toolWorkflowSurface, const Color(0xFFF1EFEA));
    expect(
      theme.inputDecorationTheme.hintStyle?.color,
      spec.semantic.text.tertiary,
    );
  });

  test('claude theme exposes the semantic tokens that drive the UI', () {
    final spec = AppThemeSpec.claude();

    expect(spec.semantic.surfaces.pageBackground, const Color(0xFFFCFBF9));
    expect(spec.semantic.surfaces.readingSurface, const Color(0xFFFCFBF9));
    expect(spec.semantic.surfaces.toolResultSurface, const Color(0xFFEAE8E2));
    expect(spec.semantic.text.primary, const Color(0xFF22221F));
    expect(spec.semantic.text.secondary, const Color(0xFF585752));
    expect(spec.semantic.text.tertiary, const Color(0xFF6C6A64));
    expect(spec.semantic.interaction.subtleBorder, const Color(0xFFEAE8E2));
    expect(spec.semantic.interaction.border, const Color(0xFFDAD8D1));
    expect(spec.semantic.interaction.focus, const Color(0xFFAC4C30));
  });

  test('olive paper theme exposes the semantic tokens that drive the UI', () {
    final spec = AppThemeSpec.olivePaper();

    expect(spec.semantic.surfaces.pageBackground, const Color(0xFFF5F7F4));
    expect(spec.semantic.surfaces.readingSurface, const Color(0xFFF5F7F4));
    expect(spec.semantic.surfaces.toolResultSurface, const Color(0xFFE1EAE2));
    expect(spec.semantic.text.primary, const Color(0xFF1E2924));
    expect(spec.semantic.text.secondary, const Color(0xFF4C5B54));
    expect(spec.semantic.text.tertiary, const Color(0xFF606E65));
    expect(spec.semantic.interaction.subtleBorder, const Color(0xFFE2E8E2));
    expect(spec.semantic.interaction.border, const Color(0xFFCED9D0));
    expect(spec.semantic.interaction.focus, const Color(0xFF326750));
  });

  testWidgets(
      'AppTypography attaches wght FontVariation only for AnthropicSans',
      (tester) async {
    late TextStyle defaultUiStyle;
    late TextStyle defaultDocStyle;
    late TextStyle customUiStyle;
    late TextStyle customDocStyle;

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Column(
          children: [
            Builder(builder: (context) {
              defaultUiStyle = AppTypography.uiStyle(
                context: context,
                color: Colors.black,
                fontSize: 15,
                height: 1.4,
                fontWeight: FontWeight.w600,
              );
              defaultDocStyle = AppTypography.documentStyle(
                context: context,
                color: Colors.black,
                fontSize: 16,
                height: 1.5,
                fontWeight: FontWeight.w500,
              );
              return const SizedBox.shrink();
            }),
            DocumentFontPreviewScope(
              config: const DocumentFontPreviewConfig(
                uiFontFamily: 'AIChatSansManrope',
                documentFontFamily: 'AIChatSansManrope',
                documentFontFallback: AppTypography.documentFontFallback,
              ),
              child: Builder(builder: (context) {
                customUiStyle = AppTypography.uiStyle(
                  context: context,
                  color: Colors.black,
                  fontSize: 15,
                  height: 1.4,
                  fontWeight: FontWeight.w600,
                );
                customDocStyle = AppTypography.documentStyle(
                  context: context,
                  color: Colors.black,
                  fontSize: 16,
                  height: 1.5,
                  fontWeight: FontWeight.w500,
                );
                return const SizedBox.shrink();
              }),
            ),
          ],
        ),
      ),
    );

    expect(defaultUiStyle.fontVariations, const [FontVariation('wght', 600)]);
    expect(defaultDocStyle.fontVariations, const [FontVariation('wght', 500)]);
    expect(customUiStyle.fontVariations, isNull);
    expect(customDocStyle.fontVariations, isNull);
  });
}
