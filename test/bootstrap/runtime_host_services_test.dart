import 'dart:io';

import 'package:ai_chat/bootstrap/runtime_host_services.dart';
import 'package:ai_chat/models/skill/skill_catalog_entry.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/storage/chat_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('native bootstrap keeps supported preinstalled Skills enabled',
      () async {
    final root = await Directory.systemTemp.createTemp('builtin-skills-');
    addTearDown(() => root.delete(recursive: true));
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final settings = AppSettingsRepository(preferences);
    final original = File(path.join(root.path, 'agent', 'skills', 'installed',
        'Skill_Creator', 'SKILL.md'));
    await original.create(recursive: true);
    const originalText =
        '---\nname: skill-creator\ndescription: Third-party package.\n---\nTest';
    await original.writeAsString(originalText);
    Future<RuntimeHostServices> start({required bool supportsScheduling}) =>
        buildRuntimeHostServices(
          isWeb: false,
          storage: _NoopChatStorage(),
          settingsRepository: settings,
          appSupportDirectoryProvider: () async => root,
          supportsPersonalTaskScheduling: supportsScheduling,
        );

    final coldStart = await start(supportsScheduling: true);
    final catalog =
        await coldStart.skillRuntimeService.listSkillCatalogEntries();
    expect(catalog.map((skill) => skill.id),
        unorderedEquals(['create-personal-task', 'skill-creator']));
    expect(catalog.every((skill) => skill.isPreinstalled), isTrue);
    final creator =
        await coldStart.skillRuntimeService.loadSkillById('skill-creator');
    expect(creator?.entryFilePath, '/skills/builtin/skill-creator/SKILL.md');
    expect(await original.readAsString(), originalText);
    await preferences.setStringList('skills.disabled_ids', [
      'skill-creator',
      'create-personal-task',
    ]);

    final reopened = await start(supportsScheduling: true);
    final installed = await reopened.skillRuntimeService.listInstalledSkills();
    expect(
        installed.singleWhere((skill) => skill.id == 'skill-creator').isEnabled,
        isTrue);
    expect(
        (await reopened.skillRuntimeService.loadSkillById('skill-creator'))
            ?.entryFilePath,
        '/skills/builtin/skill-creator/SKILL.md');
    expect(
      (await reopened.skillRuntimeService.listUserInvocableSkills())
          .map((skill) => skill.id),
      unorderedEquals(['create-personal-task', 'skill-creator']),
    );

    final withoutScheduler = await start(supportsScheduling: false);
    expect(
        (await withoutScheduler.skillRuntimeService.listInstalledSkills())
            .single
            .id,
        'skill-creator');
    expect(
        withoutScheduler.skillInstallerService.bundledCatalog
            .map((item) => item.id),
        isNot(contains('create-personal-task')));
    expect(
        await withoutScheduler.skillRuntimeService
            .loadSkillById('create-personal-task'),
        isNull);
  });

  test('web host services avoid filesystem-backed runtime dependencies',
      () async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final settingsRepository = AppSettingsRepository(preferences);

    final services = await buildRuntimeHostServices(
      isWeb: true,
      storage: _NoopChatStorage(),
      settingsRepository: settingsRepository,
    );

    expect(services.fileToolAdapters, isNull);
    expect(services.artifactFileStorageService, isNull);
    expect(services.chatAttachmentStorageService, isNull);
    expect(await services.skillRuntimeService.listInstalledSkills(), isEmpty);
    expect(
      await services.skillRuntimeService.listSkillCatalogEntries(),
      <SkillCatalogEntry>[],
    );
  });
}

class _NoopChatStorage implements ChatStorage {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
