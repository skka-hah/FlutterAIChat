import 'dart:io';

import 'package:ai_chat/models/skill/github_skill_source.dart';
import 'package:ai_chat/models/tool/tool_invocation.dart';
import 'package:ai_chat/pages/skill_catalog_detail_page.dart';
import 'package:ai_chat/pages/skill_catalog_page.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/skills/explicit_skill_invocation_parser.dart';
import 'package:ai_chat/services/skills/github_skill_source_resolver.dart';
import 'package:ai_chat/services/skills/skill_installer_service.dart';
import 'package:ai_chat/services/skills/skill_runtime_service.dart';
import 'package:ai_chat/services/skills/skill_storage_service.dart';
import 'package:ai_chat/services/tool_call_service.dart';
import 'package:ai_chat/services/tool_executor.dart';
import 'package:ai_chat/services/tool_policy_service.dart';
import 'package:ai_chat/storage/web_chat_storage.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/tools/core/tool_runtime_registry.dart';
import 'package:ai_chat/tools/handlers/skill_tool_handler.dart';
import 'package:ai_chat/widgets/shared/app_compact_switch.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
      'bundled skill installs, loads and stays disabled after reopening',
      (tester) async {
    final directory = await Directory.systemTemp.createTemp('skill-catalog-');
    addTearDown(() => directory.delete(recursive: true));
    SharedPreferences.setMockInitialValues({});
    final repository = AppSettingsRepository(
      await SharedPreferences.getInstance(),
      localDefaultsLoader: () async => null,
    );
    final storage =
        SkillStorageService(rootDirectoryProvider: () async => directory);
    final runtime = SkillRuntimeService(
        storageService: storage, settingsRepository: repository);
    final fetcher = _NoGitHubFetcher();
    final installer = SkillInstallerService(
      storageService: storage,
      sourceResolver: const GitHubSkillSourceResolver(),
      fetcher: fetcher,
    );
    final tool = ToolCallService(
      runtimeRegistry: ToolRuntimeRegistry(handlers: [
        SkillToolHandler(
            skillRuntimeService: runtime, settingsRepository: repository),
      ]),
      toolExecutor: ToolExecutor(chatStorage: WebChatStorage.inMemory()),
      toolPolicyService: ToolPolicyService(repository: repository),
    );
    const primary = 'document-outline';
    const control = 'source-checklist';
    const request = '/document-outline 整理本次调研资料';
    const instruction = '如果资料冲突，写出各自说法和出处';
    final explicit =
        ExplicitSkillInvocationParser(skillRuntimeService: runtime);

    Future<ToolResult> callSkill(String id) async {
      final execution = await tool.executeToolInvocation(
        groupId: 1,
        invocation: ToolInvocation(
          toolName: 'skill',
          arguments: {'skill': id},
          status: ToolInvocationStatus.running,
          summary: '加载技能',
          requiresConfirmation: false,
        ),
      );
      return execution.toolResult!;
    }

    final beforeInstall = await explicit.parse(request);
    expect(beforeInstall.cleanedUserText, request);
    expect(beforeInstall.invokedSkill, isNull);
    expect((await callSkill(primary)).errorMessage, 'skill_not_available');
    expect(await runtime.listSkillCatalogEntries(), isEmpty);

    final installs = <String>[];
    await tester.pumpWidget(ProviderScope(
      child: MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () => Navigator.of(context).push<void>(
                  MaterialPageRoute<void>(
                    builder: (_) => SkillCatalogPage(
                      loadState: installer.bundledState,
                      onInstall: (id) async {
                        installs.add(id);
                        await installer.installBundledSkill(id);
                      },
                      loadEnabled: (id) async =>
                          !(await repository.getDisabledSkillIds())
                              .contains(id),
                      onSetEnabled: (id, enabled) => enabled
                          ? repository.enableSkillId(id)
                          : repository.disableSkillId(id),
                    ),
                  ),
                ),
                child: const Text('打开技能目录'),
              ),
            ),
          ),
        ),
      ),
    ));
    final catalog = find.byType(SkillCatalogPage);
    final detail = find.byType(SkillCatalogDetailPage);
    final search = find.byKey(const ValueKey('skill-catalog-search'));
    final primaryRow =
        find.byKey(const ValueKey('skill-catalog-entry-$primary'));
    final controlRow =
        find.byKey(const ValueKey('skill-catalog-entry-$control'));
    final writingRow =
        find.byKey(const ValueKey('skill-catalog-entry-writing-review'));
    final install = find.byKey(const ValueKey('skill-catalog-install'));
    final toggle = find.byKey(const ValueKey('skill-catalog-enabled'));

    Future<void> tap(Finder finder) async {
      await tester.ensureVisible(finder);
      expect(finder.hitTestable(), findsOneWidget);
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    Future<void> enterSearch(String query) async {
      await tester.enterText(search, query);
      await tester.pumpAndSettle();
    }

    Future<void> goBack() async {
      final sharedBack = find.byTooltip('返回').hitTestable();
      if (sharedBack.evaluate().isNotEmpty) {
        await tap(sharedBack);
      } else {
        await tester.pageBack();
        await tester.pumpAndSettle();
      }
    }

    await tap(find.text('打开技能目录'));
    expect(catalog, findsOneWidget);
    expect(primaryRow, findsOneWidget);
    expect(controlRow, findsOneWidget);
    expect(writingRow, findsOneWidget);
    await enterSearch('无匹配的测试关键词');
    expect(search, findsOneWidget);
    expect(find.text('没有匹配的 Skill'), findsOneWidget);
    expect(primaryRow, findsNothing);
    expect(controlRow, findsNothing);
    expect(writingRow, findsNothing);

    await enterSearch('资料提纲');
    expect(primaryRow, findsOneWidget);
    expect(controlRow, findsNothing);
    await tap(primaryRow);
    expect(detail, findsOneWidget);
    expect(search, findsNothing);
    expect(install, findsOneWidget);
    expect(installs, isEmpty);
    expect(await runtime.listInstalledSkills(), isEmpty);
    await tap(install);
    expect(installs, [primary]);
    expect(install, findsNothing);
    expect(tester.widget<AppCompactSwitch>(toggle).value, isTrue);
    expect(find.descendant(of: detail, matching: find.text('已启用')),
        findsOneWidget);

    final activated = await explicit.parse(request);
    expect(activated.cleanedUserText, '整理本次调研资料');
    expect(activated.invokedSkill?.skillId, primary);
    expect(activated.invokedSkill?.instructionBody, contains(instruction));
    final modelLoad = await callSkill(primary);
    expect(modelLoad.status, ToolExecutionStatus.success);
    expect(modelLoad.data['skillId'], primary);
    expect(modelLoad.data['qualifiedPath'], '/skills/installed/$primary');
    expect(modelLoad.data['instructionBody'], contains(instruction));
    expect((await runtime.listSkillCatalogEntries()).map((entry) => entry.id),
        [primary]);
    expect((await callSkill(control)).errorMessage, 'skill_not_available');

    await tap(toggle);
    expect(tester.widget<AppCompactSwitch>(toggle).value, isFalse);
    expect(find.descendant(of: detail, matching: find.text('已停用')),
        findsOneWidget);
    expect(await repository.getDisabledSkillIds(), {primary});
    expect((await explicit.parse(request)).invokedSkill, isNull);
    expect((await callSkill(primary)).errorMessage, 'skill_not_available');
    expect(await runtime.listSkillCatalogEntries(), isEmpty);

    await goBack();
    expect(primaryRow, findsOneWidget);
    expect(controlRow, findsNothing);
    expect(detail, findsNothing);
    await goBack();
    expect(catalog, findsNothing);
    await tap(find.text('打开技能目录'));
    await enterSearch('来源核对');
    expect(primaryRow, findsNothing);
    await tap(controlRow);
    expect(install, findsOneWidget);
    expect(installs, [primary]);
    await goBack();
    await enterSearch('资料提纲');
    await tap(primaryRow);
    expect(install, findsNothing);
    expect(tester.widget<AppCompactSwitch>(toggle).value, isFalse);
    expect(find.descendant(of: detail, matching: find.text('已停用')),
        findsOneWidget);
    final installed = (await runtime.listInstalledSkills()).single;
    expect(installed.id, primary);
    expect(installed.isEnabled, isFalse);
    expect(installs, [primary]);
    expect(fetcher.requests, 0);
    debugPrint(
        'Skill catalog Android acceptance passed with an offline install and disabled reopening');
  });
}

class _NoGitHubFetcher implements SkillSourceFetcher {
  int requests = 0;

  @override
  Future<SkillSourceSnapshot> fetchSkillFiles(GitHubSkillSource source) async {
    requests++;
    throw StateError('Bundled skills must install without a GitHub request');
  }
}
