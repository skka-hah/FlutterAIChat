import 'package:ai_chat/models/inline_components/inline_document.dart';
import 'package:ai_chat/services/prompt/prompt_builder_service.dart';
import 'package:ai_chat/services/prompt/prompt_locale.dart';
import 'package:ai_chat/services/prompt/prompt_stage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('PromptBuilderService', () {
    const service = PromptBuilderService();

    test('selects visuals by capability and scopes photo lookup to need', () {
      final english = service.buildSystemPrompt(stage: PromptStage.planner);
      final chinese = service.buildSystemPrompt(
        stage: PromptStage.planner,
        locale: PromptLocale.chinese,
      );
      for (final prompt in [english, chinese]) {
        final example =
            RegExp(r'```component\n([^\n]+)\n```').firstMatch(prompt);
        expect(example, isNotNull);
        expect(InlineDocument.parse(example![1]!), isNotNull);
        for (final kind in InlineKind.values) {
          expect(prompt, contains('${kind.name}(${kind.signature})'));
        }
        expect(prompt, contains('create_artifact__guideline'));
        expect(prompt, contains('image_search'));
        expect(prompt, contains('fetch_webpage'));
        expect(prompt, isNot(contains('includeImages=true')));
        expect(prompt, contains('photoId'));
        expect(
            prompt,
            isNot(matches(RegExp(
                'shifting territories|疆域变化|water levels in a cutaway|剖面图中观察水位'))));
      }
      expect(english, contains('deliver it in the answer whenever supported'));
      expect(english,
          contains('output capabilities beyond the native answer format'));
      expect(
          english, contains('the whole visual and any requested interaction'));
      expect(english, contains('beyond the catalog'));
      expect(english, contains('If external photos are needed'));
      expect(english, contains('Inside component JSON'));
      expect(chinese, contains('在能力范围内直接提供'));
      expect(chinese, contains('原生回答格式之外的输出能力'));
      expect(chinese, contains('完整表达画面和用户需要的操作'));
      expect(chinese, contains('需要目录以外'));
      expect(chinese, contains('若需要外部照片'));
      expect(chinese, contains('component JSON 内'));
    });

    test('the answer can stand on its own without prescribing an input', () {
      for (final locale in PromptLocale.values) {
        final prompt = service.buildSystemPrompt(
          stage: PromptStage.planner,
          locale: locale,
        );
        expect(
            prompt,
            contains(locale == PromptLocale.chinese
                ? '无需操作就能看懂'
                : 'readable without interaction'));
        // The catalog describes supported inputs. Examples should not prime
        // a particular interactive layout for unrelated questions.
        expect(prompt,
            isNot(matches(RegExp(r'"type"\s*:\s*"(slider|segmented|tabs)"'))));
      }
    });

    test('defaults to english chat prompt with base constraints', () {
      final result = service.buildSystemPrompt(
        stage: PromptStage.chat,
      );

      expect(result, contains("solve the user's problem"));
      expect(result, contains('Do not fabricate'));
      expect(
        result,
        contains(
          'When given an instruction that requires creating or modifying external artifacts',
        ),
      );
      expect(result, contains('Report outcomes faithfully'));
      expect(
          result, contains('Do not imply that an external action succeeded'));
      expect(result, isNot(contains('run the test')));
    });

    test('planner prompt is action-selection oriented instead of tool-first',
        () {
      final result = service.buildSystemPrompt(
        stage: PromptStage.planner,
      );

      expect(result, contains('selecting the next best action'));
      expect(result, contains('Answer directly'));
      expect(result, contains('Use a tool only'));
      expect(
        result,
        contains(
          'If the user request requires a real external action, do not end the turn with text that merely sounds like the action already happened.',
        ),
      );
    });

    test('planner prompt includes long-term memory storage guidance', () {
      final result = service.buildSystemPrompt(
        stage: PromptStage.planner,
      );

      expect(result, contains('/memories'));
      expect(result, contains('MEMORY.md'));
      expect(result, contains('type: {{user, feedback, project, reference}}'));
      expect(result, contains('What NOT to save in memory'));
      expect(result, contains('AGENTS.md'));
      expect(result, contains('Only relevant notes may appear'));
    });

    test('summary prompt stays lightweight and omits the main base block', () {
      final result = service.buildSystemPrompt(
        stage: PromptStage.summary,
        locale: PromptLocale.english,
      );

      expect(result, contains('Summarize and compress'));
      expect(result, isNot(contains("solve the user's problem")));
      expect(result, isNot(contains('Report outcomes faithfully')));
      expect(result, isNot(contains('To edit existing files use Edit')));
      expect(result, isNot(contains('/memories')));
      expect(result, isNot(contains('MEMORY.md')));
    });

    test('final answer prompt keeps faithful reporting constraints', () {
      final result = service.buildSystemPrompt(
        stage: PromptStage.finalAnswer,
      );

      expect(result, contains('Report outcomes faithfully'));
      expect(
        result,
        contains(
            'Do not imply that unexecuted or unverified work has already been completed.'),
      );
      expect(result, isNot(contains('execute the script')));
    });

    test('user system prompt is wrapped as runtime constraints', () {
      final result = service.buildSystemPrompt(
        stage: PromptStage.chat,
        userSystemPrompt: 'Use bullet points when helpful.',
      );

      expect(result, contains('Additional user preferences'));
      expect(result, contains('Use bullet points when helpful.'));
    });
  });
}
