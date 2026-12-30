import 'dart:io';

import 'package:ai_chat/models/skill/skill_catalog_entry.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/skills/explicit_skill_invocation_parser.dart';
import 'package:ai_chat/services/skills/skill_runtime_service.dart';
import 'package:ai_chat/services/skills/skill_storage_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('SkillRuntimeService', () {
    late Directory tempDir;
    late SkillStorageService storageService;
    late AppSettingsRepository settingsRepository;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('skill-runtime-test-');
      storageService = SkillStorageService(
        rootDirectoryProvider: () async => tempDir,
      );
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      settingsRepository = AppSettingsRepository(
        preferences,
        localDefaultsLoader: () async => null,
      );

      final installedRoot = await storageService.installedSkillsDirectory();
      final skillDir = Directory('${installedRoot.path}/edge-to-edge');
      await skillDir.create(recursive: true);
      await File('${skillDir.path}/SKILL.md').writeAsString('''
---
name: edge-to-edge
description: Improve Android edge-to-edge handling.
---
# Workflow
Prefer Android edge-to-edge guidance for this task.
''');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('does not expose disabled skill in catalog list', () async {
      await settingsRepository.disableSkillId('edge-to-edge');
      final service = SkillRuntimeService(
        storageService: storageService,
        settingsRepository: settingsRepository,
      );

      final catalog = await service.listSkillCatalogEntries();

      expect(catalog, isEmpty);
    });

    test('lists enabled skills as lightweight catalog entries', () async {
      final service = SkillRuntimeService(
        storageService: storageService,
        settingsRepository: settingsRepository,
      );

      final catalog = await service.listSkillCatalogEntries();

      expect(catalog, hasLength(1));
      expect(catalog.single.id, 'edge-to-edge');
      expect(catalog.single.name, 'edge-to-edge');
      expect(
          catalog.single.description, contains('Improve Android edge-to-edge'));
    });

    test('reads full skill descriptor from filesystem by skill id', () async {
      final service = SkillRuntimeService(
        storageService: storageService,
        settingsRepository: settingsRepository,
      );

      final descriptor = await service.loadSkillById('edge-to-edge');

      expect(descriptor, isNotNull);
      expect(descriptor!.bodyText, contains('# Workflow'));
      expect(
          descriptor.entryFilePath, '/skills/installed/edge-to-edge/SKILL.md');
    });

    test('lists installed skills even when a skill is disabled', () async {
      await settingsRepository.disableSkillId('edge-to-edge');
      final service = SkillRuntimeService(
        storageService: storageService,
        settingsRepository: settingsRepository,
      );

      final installed = await service.listInstalledSkills();

      expect(installed, hasLength(1));
      expect(installed.single.id, 'edge-to-edge');
      expect(installed.single.isEnabled, isFalse);

      const id = 'edge-to-edge';
      final inspected = await service.inspectInstalledSkill(
          id: id, qualifiedPath: installed.single.qualifiedPath);
      expect(inspected?.bodyText, contains('# Workflow'));
      expect(inspected?.isEnabled, isFalse);
      expect(await service.loadSkillById(id), isNull);
      expect(
        await service.inspectInstalledSkill(
            id: id, qualifiedPath: '/skills/installed/another-package'),
        isNull,
      );
    });

    test('loads skill by declared name as well as normalized id', () async {
      final installedRoot = await storageService.installedSkillsDirectory();
      final skillDir = Directory('${installedRoot.path}/verify-workflow');
      await skillDir.create(recursive: true);
      await File('${skillDir.path}/SKILL.md').writeAsString('''
---
name: Verify Workflow
description: Run project verification after code changes.
---
# Workflow
Run tests before claiming success.
''');
      final service = SkillRuntimeService(
        storageService: storageService,
        settingsRepository: settingsRepository,
      );

      final descriptor = await service.loadSkillById('Verify Workflow');

      expect(descriptor, isNotNull);
      expect(descriptor!.id, 'verify-workflow');
    });

    test(
        'separates slash-only skills from model-only skills and respects disable',
        () async {
      for (final entry in {
        'manual-review': 'disable-model-invocation: true',
        'background-guide': 'user-invocable: false',
      }.entries) {
        final directory = await storageService.skillDirectory(entry.key);
        await directory.create();
        await File('${directory.path}/SKILL.md').writeAsString(
          '---\nname: ${entry.key}\ndescription: Workflow instructions\n${entry.value}'
          '\n---\nUse the documented workflow.',
        );
      }
      final service = SkillRuntimeService(
        storageService: storageService,
        settingsRepository: settingsRepository,
      );
      expect((await service.listSkillCatalogEntries()).map((entry) => entry.id),
          unorderedEquals(['edge-to-edge', 'background-guide']));
      expect((await service.listUserInvocableSkills()).map((entry) => entry.id),
          unorderedEquals(['edge-to-edge', 'manual-review']));
      expect(await service.loadSkillById('manual-review'), isNull);
      expect(await service.loadSkillById('background-guide'), isNotNull);
      expect(
          await service.loadSkillById('background-guide',
              source: SkillInvocationSource.user),
          isNull);

      final parser =
          ExplicitSkillInvocationParser(skillRuntimeService: service);
      const request =
          '/manual-review\nCheck the proposed changes\nFlag missing tests.';
      final parsed = await parser.parse(request);
      expect(parsed.invokedSkill?.skillId, 'manual-review');
      expect(parsed.cleanedUserText,
          'Check the proposed changes\nFlag missing tests.');
      const ordinary = '/workspaces/default/report.md\nReview this report';
      expect((await parser.parse(ordinary)).cleanedUserText, ordinary);
      expect((await parser.parse(ordinary)).invokedSkill, isNull);

      await settingsRepository.disableSkillId('manual-review');
      expect((await parser.parse(request)).invokedSkill, isNull);
    });
  });
}
