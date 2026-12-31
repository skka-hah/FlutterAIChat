import 'dart:convert';

import 'package:ai_chat/services/prompt/prompt_builder_service.dart';
import 'package:ai_chat/services/prompt/prompt_catalog.dart';
import 'package:ai_chat/services/prompt/prompt_locale.dart';
import 'package:ai_chat/services/prompt/prompt_runtime_context_builder.dart';
import 'package:ai_chat/services/prompt/prompt_stage.dart';
import 'package:ai_chat/widgets/answer_ui/answer_ui_markdown_bridge.dart';
import 'package:answer_ui/answer_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown/markdown.dart' as md;

void main() {
  group('PromptBuilderService', () {
    const service = PromptBuilderService();
    const catalog = PromptCatalog();

    test('defaults to the English catalog at every stage', () {
      for (final stage in PromptStage.values) {
        final prompt = service.buildSystemPrompt(stage: stage);
        expect(
            prompt,
            service.buildSystemPrompt(
                stage: stage, locale: PromptLocale.english));
        expect(
            prompt,
            isNot(service.buildSystemPrompt(
                stage: stage, locale: PromptLocale.chinese)));
      }
    });

    for (final locale in PromptLocale.values) {
      test('${locale.name} uses its own stage delta and isolates summaries',
          () {
        final base = [
          catalog.identityAndCoreRules(locale),
          catalog.doingTasks(locale),
          catalog.usingTools(locale),
          catalog.longTermMemoryStorage(locale),
          catalog.faithfulReporting(locale),
          catalog.communication(locale),
        ];
        for (final stage in PromptStage.values) {
          final prompt =
              service.buildSystemPrompt(stage: stage, locale: locale);
          for (final delta in PromptStage.values) {
            final text = catalog.stageDelta(delta, locale).trim();
            expect(text.allMatches(prompt), hasLength(stage == delta ? 1 : 0),
                reason: '$stage must select only its own delta');
          }
          for (final section in base) {
            expect(section.trim().allMatches(prompt),
                hasLength(stage == PromptStage.summary ? 0 : 1),
                reason: 'Incorrect base composition for $stage');
          }
        }
      });

      test('${locale.name} planner examples parse with Answer UI engine', () {
        final prompt = service.buildSystemPrompt(
          stage: PromptStage.planner,
          locale: locale,
        );
        final document = md.Document(
          extensionSet: md.ExtensionSet.gitHubFlavored,
          blockSyntaxes: [AnswerUiFenceSyntax()],
        );
        final examples = document
            .parseLines(const LineSplitter().convert(prompt))
            .whereType<md.Element>()
            .where((element) => element.tag == 'answer-ui');
        expect(examples, isNotEmpty);
        const parser = UiStreamingParser();
        final evaluator = UiEvaluator(catalog: standardAnswerUiCatalog);
        for (final example in examples) {
          expect(example.attributes['closed'], 'true');
          final source = example.attributes['source']!;
          final program = parser.parse(source, streaming: false);
          expect(program.diagnostics, isEmpty, reason: source);
          final state = evaluator.evaluateInitialStates(program);
          final tree =
              evaluator.evaluate(program, state: state, streaming: false);
          expect(tree.diagnostics, isEmpty, reason: source);
          expect(tree.root, isNotNull, reason: source);
        }
        for (final spec in standardAnswerUiCatalog.specs) {
          expect(prompt, contains('${spec.name}('));
        }
        for (final identifier in [
          'create_visualization__guideline',
          'image_search',
          'fetch_webpage',
          'photoId'
        ]) {
          expect(prompt, contains(identifier));
        }

        // Verify presentation density toggle changes prompt guidance
        final simplePrompt = service.buildSystemPrompt(
          stage: PromptStage.planner,
          locale: locale,
          answerUiDensity: AnswerUiDensity.simpleText,
        );
        expect(simplePrompt, isNot(prompt));
      });

      test('${locale.name} adds wrapped preferences without replacing the base',
          () {
        const custom = PromptBuilderService(
          runtimeContextBuilder:
              PromptRuntimeContextBuilder(catalog: _PreferenceCatalog()),
        );
        const preference = 'Keep both versions.\n保留原始数据。';
        const runtime = 'runtime-42';
        final base = custom.buildSystemPrompt(
            stage: PromptStage.planner, locale: locale);
        final result = custom.buildSystemPrompt(
          stage: PromptStage.planner,
          locale: locale,
          userSystemPrompt: preference,
          runtimeSections: const ['', '  $runtime  '],
        );

        final standard = service.buildSystemPrompt(
          stage: PromptStage.planner,
          locale: locale,
          userSystemPrompt: preference,
        );
        expect(standard, startsWith(base));
        expect(standard,
            contains(catalog.wrapUserPrompt(locale, preference).trim()));
        expect(result, startsWith(base));
        expect(result, contains('[${locale.name}]$preference[/]'));
        expect(result, contains('runtime-42'));
      });
    }
  });
}

class _PreferenceCatalog extends PromptCatalog {
  const _PreferenceCatalog();

  @override
  String wrapUserPrompt(PromptLocale locale, String prompt) =>
      prompt.trim().isEmpty ? '' : '[${locale.name}]$prompt[/]';
}
