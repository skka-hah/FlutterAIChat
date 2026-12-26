import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/services/artifact/artifact_theme_token_mapper.dart';
import 'package:ai_chat/services/tool_result_context_projector.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/handlers/create_artifact_guideline_tool_handler.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('CreateArtifactGuidelineToolHandler', () {
    test('mobile capabilities reach both themes without visual templates',
        () async {
      for (final theme in [AppThemeSpec.claude(), AppThemeSpec.olivePaper()]) {
        final handler = CreateArtifactGuidelineToolHandler(
          activeThemeSpecProvider: () => theme,
        );
        final result = await handler.execute(
          ToolExecutionContext(
            groupId: 1,
            toolName: handler.definition.name,
            arguments: const {},
            history: const [],
            now: DateTime(2026, 5, 26),
          ),
        );
        final text =
            const ToolResultContextProjector().projectToContextText(result)!;
        expect(text, contains('320 CSS px'));
        expect(text, contains('one drawing unit correspond to one CSS pixel'));
        expect(text, contains('available width / viewBox width'));
        expect(text, contains('13 CSS px after scaling'));
        expect(text, contains('44 × 44'));
        expect(text, contains('vertical swipes'));
        expect(text, contains('complete visual'));
        expect(text, contains('start the motion automatically'));
        expect(text, contains('respecting reduced motion'));
        expect(text, contains('Canvas'));
        expect(text, contains('first meaningful part'));
        expect(text, contains('sibling <g> elements'));
        expect(text, contains('#artifact-root > svg[viewBox]'));
        expect(text, contains('Put all scripts last'));
        expect(text, contains('non-overlapping touch targets'));
        expect(text, contains('visual content inside each target'));
        expect(text, isNot(contains('Close any SVG before')));
        expect(text, contains('positions, transforms and values'));
        expect(text, contains('same initial state'));
        expect(text, contains('skip placeholders'));
        expect(text, contains('getComputedStyle(document.documentElement)'));
        expect(text, contains('getPropertyValue("--app-artifact-accent")'));
        expect(text,
            contains('window.artifactMotion(durationMs, paint, onFinish)'));
        expect(text, contains('script syntax and references'));
        expect(text, contains('intended target before use'));
        expect(text, contains('image_search'));
        expect(text, contains('fetch_webpage'));
        expect(text, contains('this turn'));
        expect(text, contains('data-photo-id="exact photoId"'));
        expect(text, contains('without src'));
        expect(text, contains('without any action'));
        expect(text, contains('direct manipulation'));
        expect(text, contains('omit secondary ways to set the same state'));
        expect(text, contains('If touch is needed'));
        // Verify the projected contract, including the model-visible CSS.
        expect(
            text,
            isNot(matches(RegExp(
                r'\bbuttons?\b|data-variant|aria-pressed|aria-checked|radiogroup',
                caseSensitive: false))));
        expect(text, isNot(contains('Draw adjacent regions')));
        expect(text, isNot(contains('let a front advance')));
        expect(text, isNot(contains('.viz')));
        expect(text, isNot(contains('<input')));
        expect(text, isNot(contains('<button')));
        expect(text, isNot(contains('one fluid column')));
        expect(text, isNot(contains('sendPrompt(')));
        expect(text, isNot(contains('<script src=')));
        expect(text, isNot(contains('--color-')));
        final tokens = ArtifactThemeTokenMapper.fromSpec(theme);
        for (final match in RegExp(r'var\((--[\w-]+)').allMatches(text)) {
          final key = match[1]!;
          expect(tokens, contains(key));
          expect(text, contains('$key: ${tokens[key]};'));
        }
      }
    });

    test(
        'guideline tool description enforces next-call contract and root scope',
        () {
      final handler = CreateArtifactGuidelineToolHandler(
        activeThemeSpecProvider: () => AppThemeSpec.claude(),
      );

      expect(handler.definition.name, 'create_artifact__guideline');
      expect(
        handler.definition.descriptionForModel,
        contains('required prerequisite for the first version'),
      );
      expect(
        handler.definition.descriptionForModel,
        contains(
            'required authoring contract for the next `create_artifact` call'),
      );
      expect(
        handler.definition.descriptionForModel,
        contains(
            'always authored for placement inside the host-provided `#artifact-root`'),
      );
    });

    test('returns host markup contract and rendering guidance', () async {
      final handler = CreateArtifactGuidelineToolHandler(
        activeThemeSpecProvider: () => AppThemeSpec.claude(),
      );

      final result = await handler.execute(
        ToolExecutionContext(
          groupId: 1,
          toolName: 'create_artifact__guideline',
          arguments: const <String, dynamic>{},
          history: const [],
          now: DateTime(2026, 5, 26, 12),
        ),
      );

      expect(result.status, ToolExecutionStatus.success);
      expect(result.data['usage'], isNotEmpty);
      expect(
        result.data['usage'],
        contains('only the content of #artifact-root'),
      );
      expect(
        result.data['host_markup_contract'],
        contains('<html>'),
      );
      expect(result.data['host_markup_contract'], contains('<body>'));
      expect(result.data['host_markup_contract'], contains(':root'));
      expect(result.data['host_markup_contract'], contains('#artifact-root'));
      expect(result.data['layout_constraints'], isA<List<dynamic>>());
      expect(result.data['rendering_rules'], isA<List<dynamic>>());
      expect(result.data, isNot(contains('raw_guideline_markdown')));
    });
  });
}
