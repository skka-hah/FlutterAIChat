import 'package:ai_chat/services/prompt/prompt_catalog.dart';
import 'package:ai_chat/services/prompt/prompt_locale.dart';
import 'package:ai_chat/services/prompt/prompt_stage.dart';
import 'package:ai_chat/tools/handlers/edit_tool_handler.dart';
import 'package:ai_chat/tools/handlers/read_tool_handler.dart';
import 'package:ai_chat/tools/handlers/write_tool_handler.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('PromptCatalog', () {
    const catalog = PromptCatalog();

    test('both catalogs supply distinct base sections and stage instructions',
        () {
      for (final section in [
        catalog.identityAndCoreRules,
        catalog.doingTasks,
        catalog.usingTools,
        catalog.faithfulReporting,
        catalog.communication,
        catalog.longTermMemoryStorage,
        for (final stage in PromptStage.values)
          (PromptLocale locale) => catalog.stageDelta(stage, locale),
      ]) {
        final en = section(PromptLocale.english).trim();
        final zh = section(PromptLocale.chinese).trim();
        expect(en, isNotEmpty);
        expect(zh, isNotEmpty);
        expect(zh, isNot(en));
      }
    });

    test('localized wrappers preserve multiline preferences and omit blanks',
        () {
      const preference = 'Use `Read` only if needed.\n保留链接和格式。';
      for (final locale in PromptLocale.values) {
        expect(catalog.wrapUserPrompt(locale, ' \n '), isEmpty);
        final wrapped = catalog.wrapUserPrompt(locale, '  $preference\n');
        expect(preference.allMatches(wrapped), hasLength(1));
        expect(wrapped.trim(), isNot(preference));
        expect(wrapped.replaceFirst(preference, 'Second preference'),
            catalog.wrapUserPrompt(locale, 'Second preference'));
      }
      expect(catalog.wrapUserPrompt(PromptLocale.chinese, preference),
          isNot(catalog.wrapUserPrompt(PromptLocale.english, preference)));
    });

    test('both catalogs reference executable file tools and the memory format',
        () {
      final fileTools = [
        ReadToolHandler(),
        EditToolHandler(),
        WriteToolHandler()
      ];
      for (final locale in PromptLocale.values) {
        final tools = catalog.usingTools(locale);
        for (final handler in fileTools) {
          expect(tools, matches(RegExp('\\b${handler.definition.name}\\b')));
        }

        final memory = catalog.longTermMemoryStorage(locale);
        expect(memory, contains('/memories/MEMORY.md'));
        final header = RegExp(r'^---\s*\n([\s\S]*?)\n---\s*$', multiLine: true)
            .firstMatch(memory);
        expect(header, isNotNull);
        final fields = {
          for (final line in header![1]!.split('\n'))
            if (line.contains(':'))
              line.split(':').first.trim():
                  line.substring(line.indexOf(':') + 1).trim(),
        };
        expect(fields.keys, containsAll(['name', 'description', 'type']));
        for (final type in ['user', 'feedback', 'project', 'reference']) {
          expect(fields['type'], matches(RegExp('\\b$type\\b')));
        }
      }
    });
  });
}
