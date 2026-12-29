import 'package:ai_chat/models/artifact/artifact_guideline_contract.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/services/artifact/artifact_guideline_contract_builder.dart';
import 'package:ai_chat/services/artifact/artifact_icons.dart';
import 'package:ai_chat/services/artifact/artifact_theme_token_mapper.dart';
import 'package:ai_chat/services/prompt/prompt_locale.dart';
import 'package:ai_chat/services/tool_result_context_projector.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/handlers/create_artifact_guideline_tool_handler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart' as html;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('CreateArtifactGuidelineToolHandler', () {
    final context = ToolExecutionContext(
      groupId: 1,
      toolName: 'create_visualization__guideline',
      arguments: const {},
      history: const [],
      now: DateTime(2026, 5, 26),
    );
    const projector = ToolResultContextProjector();

    test('the projected host markup follows the active theme on each call',
        () async {
      var active = AppThemeSpec.claude();
      final handler = CreateArtifactGuidelineToolHandler(
        activeThemeSpecProvider: () => active,
      );
      for (final theme in [AppThemeSpec.claude(), AppThemeSpec.olivePaper()]) {
        active = theme;
        final result = await handler.execute(context);
        expect(result.status, ToolExecutionStatus.success);
        expect(result.data, isNot(contains('raw_guideline_markdown')));
        final markup = result.data['host_markup_contract'] as String;
        final text = projector.projectToContextText(result)!;
        expect(text, contains(markup.trim()));

        final host = html.parse(markup);
        expect(host.body!.querySelectorAll('#artifact-root'), hasLength(1));
        expect(host.querySelectorAll('script[src], link[rel=stylesheet]'),
            isEmpty);
        final css =
            host.querySelectorAll('style').map((e) => e.text).join('\n');
        final tokens = ArtifactThemeTokenMapper.fromSpec(theme);
        final declarations = {
          for (final match
              in RegExp(r'(--[\w-]+)\s*:\s*([^;}]+)').allMatches(css))
            match[1]!: match[2]!.trim(),
        };
        for (final token in tokens.entries) {
          expect(declarations, containsPair(token.key, token.value));
        }
        for (final match in RegExp(r'var\(\s*(--[\w-]+)').allMatches(css)) {
          expect(tokens, contains(match[1]));
        }

        final rules = (result.data['rendering_rules'] as List).cast<String>();
        expect(text, contains(ArtifactIcons.guide));
        final photos = html
            .parseFragment(rules.join('\n'))
            .querySelectorAll('img[data-photo-id]');
        expect(photos, isNotEmpty);
        for (final image in photos) {
          expect(image.attributes['data-photo-id'], isNotEmpty);
          expect(image.attributes, isNot(contains('src')));
          expect(image.attributes, isNot(contains('srcset')));
        }
        for (final identifier in [
          'window.artifactMotion',
          'image_search',
          'fetch_webpage',
          'photoId'
        ]) {
          expect(text, contains(identifier));
        }
      }
    });

    test('both locales allow the full guide with or without icon discovery',
        () {
      final definition = CreateArtifactGuidelineToolHandler(
        activeThemeSpecProvider: () => AppThemeSpec.claude(),
      ).definition;
      expect(definition.name, context.toolName);
      for (final locale in PromptLocale.values) {
        final description = definition.resolveDescriptionForModel(locale);
        expect(description, contains('create_visualization'));
        expect(description, contains('#artifact-root'));
        final schema = definition.toPlannerJsonSchema(locale: locale);
        expect(schema['required'], isEmpty);
        expect(schema['properties']['icon_queries']['items']['type'], 'string');
      }
    });

    test('all supplied guidance survives tool replay without UI or trace data',
        () async {
      final handler = CreateArtifactGuidelineToolHandler(
        activeThemeSpecProvider: () => AppThemeSpec.claude(),
        contractBuilder: const _CustomGuidance(),
      );
      final result = await handler.execute(context);
      expect(result.toolName, context.toolName);
      expect(result.data['usage'], _CustomGuidance.contract.usage);
      expect(result.data['layout_constraints'],
          _CustomGuidance.contract.layoutConstraints);
      expect(result.data['rendering_rules'],
          _CustomGuidance.contract.renderingRules);
      expect(result.data['host_markup_contract'],
          _CustomGuidance.contract.hostMarkupContract);
      final replay = ToolResult.fromJson({
        ...result.toJson(),
        'summary': 'UI-only message',
        'data': {...result.data, 'trace': 'debug-only'},
      });
      final text = projector.projectToContextText(replay)!;
      for (final part in [
        _CustomGuidance.contract.usage,
        _CustomGuidance.contract.hostMarkupContract,
        ..._CustomGuidance.contract.layoutConstraints,
        ..._CustomGuidance.contract.renderingRules,
      ]) {
        expect(part.allMatches(text), hasLength(1));
      }
      expect(text, isNot(contains('UI-only message')));
      expect(text, isNot(contains('debug-only')));
    });
  });
}

class _CustomGuidance extends ArtifactGuidelineContractBuilder {
  const _CustomGuidance();

  static const contract = ArtifactGuidelineContract(
    usage: 'Use the updated contract.',
    hostMarkupContract: '<main id="artifact-root"></main>',
    layoutConstraints: ['按可用宽度排列。', 'Keep labels inside the frame.'],
    renderingRules: ['Preserve fractions.', '检查对比度。'],
  );

  @override
  ArtifactGuidelineContract build({required AppThemeSpec spec}) => contract;
}
