import 'dart:io';

import 'package:ai_chat/bootstrap/runtime_host_services.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/skill/skill_catalog_entry.dart';
import 'package:ai_chat/models/skill/skill_read_cursor.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/skills/explicit_skill_invocation_parser.dart';
import 'package:ai_chat/services/skills/skill_invocation_guard.dart';
import 'package:ai_chat/services/tool_result_context_projector.dart';
import 'package:ai_chat/storage/chat_storage.dart';
import 'package:ai_chat/tools/adapters/tool_host_adapters.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/handlers/grep_tool_handler.dart';
import 'package:ai_chat/tools/handlers/read_tool_handler.dart';
import 'package:ai_chat/tools/handlers/skill_tool_handler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test(
      'Skill continuation reads exact pages and honors the installation policy',
      () async {
    final root = await Directory.systemTemp.createTemp('skill-read-policy-');
    addTearDown(() => root.delete(recursive: true));
    SharedPreferences.setMockInitialValues({});
    final settings =
        AppSettingsRepository(await SharedPreferences.getInstance());
    final host = await buildRuntimeHostServices(
      isWeb: false,
      storage: _NoopChatStorage(),
      settingsRepository: settings,
      appSupportDirectoryProvider: () async => root,
    );
    const id = 'long-workflow';
    const packagePath = '/skills/installed/$id';
    const filePath = '$packagePath/SKILL.md';
    const frontmatter =
        '\uFEFF---\r\nname: $id\r\ndescription: Verification.\r\n---\r\n\r\n';
    final body = '${'a' * 5999}🦉${'b' * 5999}TAIL-SENTINEL';
    final folder = await host.skillStorageService.skillDirectory(id);
    await folder.create();
    final entry = File(path.join(folder.path, 'SKILL.md'));
    await entry.writeAsString('$frontmatter$body');

    ToolExecutionContext context(String tool, Map<String, dynamic> args,
            {List<ChatEvent> events = const []}) =>
        ToolExecutionContext(
          groupId: 1,
          toolName: tool,
          arguments: args,
          history: const [],
          currentTurnEvents: events,
          now: DateTime(2026, 12, 30),
          hostAdapters:
              ToolHostAdapters(fileTools: host.fileToolAdapters?.forSession()),
        );
    final skills = host.skillRuntimeService;
    final model = await SkillToolHandler(skillRuntimeService: skills)
        .execute(context('skill', {'skill': id}));
    final parser = ExplicitSkillInvocationParser(skillRuntimeService: skills);
    final user = (await parser.parse('/$id check')).invokedSkill!;
    final cursor =
        SkillReadCursor.tryFromJson(model.data[SkillReadCursor.payloadKey])!;
    expect(model.data['instructionBody'], body.substring(0, 5999));
    expect(cursor.toJson(), user.readContinuation!.toJson());
    expect(cursor.characterOffset, frontmatter.length - 1 + 5999);
    final read = ReadToolHandler();
    final result = StringBuffer(model.data['instructionBody'] as String);
    for (var next = cursor as SkillReadCursor?; next != null;) {
      final normalized = await read.normalizeArguments(
        rawArguments: next.toJson(),
        userMessage: 'continue',
        history: const [],
        now: DateTime(2026, 12, 30),
      );
      expect(normalized.isValid, isTrue);
      final page =
          await read.execute(context('Read', normalized.normalizedArguments));
      expect(page.status, ToolExecutionStatus.success);
      expect(page.data['characterOffset'], next.characterOffset);
      result.write(page.data['content']);
      next = SkillReadCursor.tryFromJson(page.data[SkillReadCursor.payloadKey]);
      final projected =
          const ToolResultContextProjector().projectToContextText(page)!;
      if (next != null) expect(projected, contains('${next.characterOffset}'));
    }
    expect(result.toString(), body);

    await entry.writeAsString(
        '${frontmatter.replaceFirst('description:', 'disable-model-invocation: true\r\ndescription:')}$body');
    expect(
      (await read.execute(context('Read', {'file_path': filePath})))
          .errorMessage,
      'skill_file_access_denied',
    );
    final explicit = (await parser.parse('/$id check')).invokedSkill!;
    final events = [
      ChatEvent(
        turnId: 1,
        groupId: 1,
        sequence: 1,
        eventType: ChatEventType.userMessage,
        payloadJson: {
          'userMessageKind': ChatEventUserMessageKind.systemReminder.name,
          'skillActivation': SkillInvocationGuard.reminderPayload(
            explicit,
            SkillInvocationSource.user,
          ),
        },
      ),
    ];
    expect(
        (await read.execute(context('Read', cursor.toJson(), events: events)))
            .errorMessage,
        'stale_skill_read_cursor');
    expect(
        (await read.execute(context('Read', explicit.readContinuation!.toJson(),
                events: events)))
            .status,
        ToolExecutionStatus.success);
    await settings.disableSkillId(id);
    expect(
        (await read.execute(context('Read', explicit.readContinuation!.toJson(),
                events: events)))
            .errorMessage,
        'skill_file_access_denied');
    final search = await GrepToolHandler().execute(context(
        'Grep',
        {
          'pattern': 'TAIL-SENTINEL',
          'path': packagePath,
          'output_mode': 'content',
        },
        events: events));
    expect(search.data['matches'], isEmpty);
    expect(
        (await skills.inspectInstalledSkill(id: id, qualifiedPath: packagePath))
            ?.bodyText,
        body);
  });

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
