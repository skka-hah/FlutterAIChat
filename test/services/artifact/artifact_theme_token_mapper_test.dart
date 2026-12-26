import 'package:ai_chat/services/artifact/artifact_theme_token_mapper.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('ArtifactThemeTokenMapper', () {
    test('uses the same paper, action ink and motion as native controls', () {
      for (final spec in [AppThemeSpec.claude(), AppThemeSpec.olivePaper()]) {
        final css = ArtifactThemeTokenMapper.fromSpec(spec);
        for (final entry in {
          'control': spec.structuredSurface,
          'panel': spec.paper,
          'action': spec.actionInk,
          'on-action': spec.semantic.text.inverse,
        }.entries) {
          final rgb = entry.value.toARGB32().toRadixString(16).substring(2);
          expect(css['--app-artifact-${entry.key}'], '#$rgb');
        }
        expect(css['--app-artifact-quick'],
            '${spec.core.motion.quick.inMilliseconds}ms');
        expect(css['--app-artifact-ease-out'], startsWith('cubic-bezier('));
      }
    });

    test('maps app theme spec to stable artifact css variables', () {
      final spec = AppThemeSpec.claude();
      final variables = ArtifactThemeTokenMapper.fromSpec(spec);

      expect(variables['--app-artifact-page-bg'], isNotEmpty);
      expect(variables['--app-artifact-surface'], isNotEmpty);
      expect(variables['--app-artifact-surface-muted'], isNotEmpty);
      expect(variables['--app-artifact-text-primary'], isNotEmpty);
      expect(variables['--app-artifact-text-secondary'], isNotEmpty);
      expect(variables['--app-artifact-border-subtle'], isNotEmpty);
      expect(variables['--app-artifact-accent'], isNotEmpty);
      expect(variables['--app-artifact-chart-1'], isNotEmpty);
      expect(variables['--app-artifact-chart-grid'], isNotEmpty);
      expect(variables['--app-artifact-space-4'], '12px');
      expect(variables['--app-artifact-radius-md'],
          '${spec.core.radius.md.toStringAsFixed(0)}px');
      expect(variables['--app-artifact-font-ui'], isNotEmpty);
      expect(variables['--app-artifact-font-code'], isNotEmpty);
      expect(variables['--app-artifact-shadow-soft'], isNotEmpty);
      expect(
        variables.containsKey('--semantic.surfaces.pageBackground'),
        isFalse,
      );
    });
  });
}
