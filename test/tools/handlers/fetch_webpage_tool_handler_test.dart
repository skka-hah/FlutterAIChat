import 'package:ai_chat/models/llm/llm_config.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/services/prompt/prompt_locale.dart';
import 'package:ai_chat/services/tool_result_context_projector.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/handlers/fetch_webpage_tool_handler.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('FetchWebpageToolHandler', () {
    const url = 'https://example.org/guide';
    const side = LLMConfig(
      apiUrl: 'https://example.org/side',
      apiKey: 'private-test-key',
      model: 'test-side-model',
    );
    final now = DateTime(2026);
    final calls = <(int, String, String, LLMConfig?)>[];
    final handler = FetchWebpageToolHandler(
      webpageFetcher: ({
        required groupId,
        required url,
        required prompt,
        sideRuntimeConfigOverride,
      }) async {
        calls.add((groupId, url, prompt, sideRuntimeConfigOverride));
        return ToolResult(
          toolName: 'fetch_webpage',
          status: ToolExecutionStatus.success,
          summary: 'display-only',
          data: {
            'url': url,
            'processedContent': 'A dated entry',
            'processedByModel': true,
          },
        );
      },
    );
    setUp(calls.clear);

    test(
        'the planner supplies the URL and instructions, the host supplies the side model',
        () {
      for (final locale in PromptLocale.values) {
        final schema = handler.definition.toPlannerJsonSchema(locale: locale);
        final fields = schema['properties'] as Map;
        expect(fields.keys, containsAll(['url', 'prompt']));
        for (final privateField in [
          'apiKey',
          'baseUrl',
          'sideRuntimeConfigOverride'
        ]) {
          expect(fields, isNot(contains(privateField)));
        }
        expect(schema['required'], unorderedEquals(['url']));
        expect(fields['url']['format'], 'uri');
        expect(fields['prompt']['type'], 'string');
        expect(fields['extendedResearch']['type'], 'boolean');
        final localized = handler.definition.argumentSchema!
            .properties['extendedResearch']!.localizedDescription!;
        expect(localized.chinese, isNot(localized.english));
        expect(
            fields['extendedResearch']['description'],
            locale == PromptLocale.english
                ? localized.english
                : localized.chinese);
      }
    });

    test('only an explicit boolean true opts into extended research', () async {
      const base = {'url': url, 'prompt': 'Check dates.'};
      for (final value in [true, false, 'true', 1, null]) {
        final args = await handler.normalizeArguments(
          rawArguments: {...base, 'extendedResearch': value},
          userMessage: 'Read the page.',
          history: const [],
          now: now,
        );
        if (value is! bool) {
          expect(args.isValid, isFalse);
          expect(args.errorCode, 'invalid_extended_research');
          continue;
        }
        expect(args.isValid, isTrue);
        expect(args.normalizedArguments,
            {...base, if (value) 'extendedResearch': true});
      }
    });

    test('a URL alone requests direct text without an extraction instruction',
        () async {
      final args = await handler.normalizeArguments(
          rawArguments: const {'url': url},
          userMessage: 'Read this page.',
          history: const [],
          now: now);
      expect(args.isValid, isTrue);
      await handler.execute(ToolExecutionContext(
          groupId: 17,
          toolName: 'fetch_webpage',
          arguments: args.normalizedArguments,
          history: const [],
          now: now,
          sideRuntimeConfigOverride: side));
      expect(calls.removeLast(), (17, url, '', side));
    });

    test('rejects blank arguments before invoking the fetcher', () async {
      for (final field in ['url', 'prompt']) {
        final invalid = await handler.normalizeArguments(
          rawArguments: {'url': url, 'prompt': 'Check prices.'}..[field] =
              '   ',
          userMessage: 'read it',
          history: const [],
          now: now,
        );
        expect(invalid.isValid, isFalse);
        expect(invalid.errorCode, 'invalid_$field');
      }
      expect(calls, isEmpty);
    });

    test('forwards the full instruction and projects only the page evidence',
        () async {
      for (final prompt in ['核对作者和出处。\n保留页码。', 'Compare all opening times.']) {
        final args = await handler.normalizeArguments(
          rawArguments: {'url': url, 'prompt': ' $prompt '},
          userMessage: 'Read the linked page.',
          history: const [],
          now: now,
        );
        expect(args.normalizedArguments, {'url': url, 'prompt': prompt});
        final result = await handler.execute(ToolExecutionContext(
          groupId: 17,
          toolName: 'fetch_webpage',
          arguments: args.normalizedArguments,
          sideRuntimeConfigOverride: side,
          history: const [],
          now: now,
        ));
        expect(calls.removeLast(), (17, url, prompt, side));
        expect(calls, isEmpty);
        final text =
            const ToolResultContextProjector().projectToContextText(result);
        expect(text, contains(url));
        expect(text, contains('A dated entry'));
        expect(text, isNot(contains('display-only')));
        expect(text, isNot(contains(side.apiKey)));
      }
    });
  });
}
