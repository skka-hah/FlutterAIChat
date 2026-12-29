import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Claude theme exposes reader-first typography roles', () {
    final theme = AppThemeSpec.claude();

    expect(theme.id, 'claude');
    expect(theme.displayName, 'Claude');
    expect(theme.brightness, Brightness.light);
    expect(theme.core.typography.documentFontFamily, 'SourceSerif4');
    expect(theme.core.typography.uiFontFamily, 'AnthropicSans');
    expect(theme.chatBackground, const Color(0xFFFCFBF9));
    expect(theme.assistantSurface, const Color(0xFFFCFBF9));
    expect(theme.paper, Colors.white);
    expect(theme.userBubbleSurface, const Color(0xFFF0EFEB));
    expect(theme.workflowRunning, const Color(0xFFB75132));
    expect(theme.toolWorkflowSurface, const Color(0xFFF1EFEA));
  });

  test('Claude theme keeps strong structural border contrast for table edges', () {
    final theme = AppThemeSpec.claude();

    expect(theme.semantic.interaction.border, const Color(0xFFDAD8D1));
    expect(theme.semantic.interaction.border.computeLuminance(),
        lessThan(theme.assistantSurface.computeLuminance()));
  });
}
