import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Claude theme exposes reader-first typography roles', () {
    final theme = AppThemeSpec.claude();

    expect(theme.id, 'claude');
    expect(theme.displayName, 'Claude');
    expect(theme.brightness, Brightness.light);

    expect(theme.core.typography.documentFontFamily, isNotEmpty);
    expect(theme.core.typography.uiFontFamily, isNotEmpty);
    expect(theme.core.typography.codeFontFamily, isNotEmpty);
    expect(theme.core.typography.documentPackagedCjkFamily, isNotEmpty);
    expect(
      theme.core.typography.codeFontFamily,
      isNot(theme.core.typography.uiFontFamily),
    );
    expect(
      theme.core.typography.documentPackagedCjkFamily,
      isNot(theme.core.typography.uiFontFamily),
    );

    // Light theme surface hierarchy: elevated paper is at least as bright as
    // the reading canvas, which sits above inset user/tool surfaces.
    expect(
      theme.paper.computeLuminance(),
      greaterThanOrEqualTo(theme.chatBackground.computeLuminance()),
    );
    expect(
      theme.assistantSurface.computeLuminance(),
      greaterThan(theme.userBubbleSurface.computeLuminance()),
    );
    expect(
      theme.assistantSurface.computeLuminance(),
      greaterThan(theme.toolWorkflowSurface.computeLuminance()),
    );

    // Running workflow accent and primary text remain visually distinct from
    // the reading background.
    expect(theme.workflowRunning, isNot(theme.chatBackground));
    expect(
      _contrastRatio(theme.workflowRunning, theme.chatBackground),
      greaterThanOrEqualTo(3.0),
    );
    expect(
      _contrastRatio(theme.primaryText, theme.assistantSurface),
      greaterThanOrEqualTo(7.0),
    );
  });

  test('Claude theme keeps strong structural border contrast for table edges',
      () {
    final theme = AppThemeSpec.claude();

    expect(
      theme.semantic.interaction.border.computeLuminance(),
      lessThan(theme.assistantSurface.computeLuminance()),
    );
    expect(
      theme.semantic.interaction.border.computeLuminance(),
      lessThan(theme.semantic.interaction.subtleBorder.computeLuminance()),
    );
    expect(
      _contrastRatio(
        theme.semantic.interaction.border,
        theme.assistantSurface,
      ),
      greaterThan(1.3),
    );
  });
}

double _contrastRatio(Color foreground, Color background) {
  final l1 = foreground.computeLuminance();
  final l2 = background.computeLuminance();
  final lighter = l1 >= l2 ? l1 : l2;
  final darker = l1 >= l2 ? l2 : l1;
  return (lighter + 0.05) / (darker + 0.05);
}
