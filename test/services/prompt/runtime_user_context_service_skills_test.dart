import 'package:ai_chat/models/skill/skill_catalog_entry.dart';
import 'package:ai_chat/services/prompt/runtime_user_context_service.dart';
import 'package:ai_chat/services/skills/skill_context_formatter.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('RuntimeUserContextService skills', () {
    const alpha = SkillCatalogEntry(
      id: 'alpha',
      name: 'Alpha',
      description: '检查表格中的公式。',
      qualifiedPath: '/skills/installed/alpha',
      isEnabled: true,
    );
    const beta = SkillCatalogEntry(
      id: 'beta',
      name: 'Beta',
      description: 'Run verification after code changes.',
      qualifiedPath: '/skills/installed/beta',
      isEnabled: true,
    );
    const zeta = SkillCatalogEntry(
      id: 'zeta',
      name: 'Zeta',
      description: 'Draw a contour map.',
      qualifiedPath: '/skills/installed/zeta',
      isEnabled: true,
    );
    const disabled = SkillCatalogEntry(
      id: 'archived',
      name: 'Archived',
      description: 'Disabled instructions.',
      qualifiedPath: '/skills/installed/archived',
      isEnabled: false,
    );

    Future<String> reminder(List<SkillCatalogEntry> entries) async {
      final service = RuntimeUserContextService(
        skillContextFormatter: const SkillContextFormatter(maxCatalogItems: 2),
        skillCatalogProvider: () async => entries,
      );
      return (await service.buildSnapshot()).skillsSectionText;
    }

    test('only enabled skill names and descriptions reach the reminder',
        () async {
      final text = await reminder([disabled, alpha, beta]);
      for (final entry in [alpha, beta]) {
        expect(text, contains(entry.name));
        expect(text, contains(entry.description));
      }
      expect(text, await reminder([alpha, beta]));
      expect(await reminder([disabled]), isEmpty);
      expect(await reminder([]), isEmpty);
    });

    test('applies the catalog budget after filtering and stable sorting',
        () async {
      final text = await reminder([zeta, disabled, beta, alpha]);
      expect(text, await reminder([alpha, beta, zeta]));
      expect(text, contains(alpha.description));
      expect(text, contains(beta.description));
      expect(text.indexOf(alpha.description),
          lessThan(text.indexOf(beta.description)));
      expect(text, isNot(contains(zeta.name)));
      expect(text, isNot(contains(zeta.description)));
      // A clipped catalog must be distinguishable from an exhausted catalog.
      expect(text, isNot(await reminder([alpha, beta])));
    });
  });
}
