import 'dart:async';

import 'package:ai_chat/models/skill/skill_catalog_entry.dart';
import 'package:ai_chat/models/skill/skill_descriptor.dart';
import 'package:ai_chat/pages/settings_page.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/skills/github_skill_source_resolver.dart';
import 'package:ai_chat/services/skills/skill_installer_service.dart';
import 'package:ai_chat/services/skills/skill_runtime_service.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:ai_chat/widgets/settings/skill_install_sheet.dart';
import 'package:ai_chat/widgets/shared/app_compact_switch.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Skills extends Fake implements SkillRuntimeService {
  _Skills(this.repository);
  final AppSettingsRepository repository;
  @override
  Future<List<SkillDescriptor>> listInstalledSkills() async {
    final disabled = await repository.getDisabledSkillIds();
    return [
      SkillDescriptor(
        id: 'papers',
        name: '论文阅读',
        description: '按主题归档本地文献',
        bodyText: '',
        entryFilePath: '/skills/papers/SKILL.md',
        skillRootPath: '/skills/papers',
        sourceType: SkillSourceType.localInstalled,
        isEnabled: !disabled.contains('papers'),
      )
    ];
  }
}

class _Installer extends Fake implements SkillInstallerService {
  final requests = <String>[];
  final result = Completer<SkillInstallResult>();
  @override
  Future<SkillInstallResult> installFromGitHubUrl(String input) {
    requests.add(input);
    return result.future;
  }
}

void main() {
  late AppSettingsRepository repository;
  late _Installer installer;
  final sheet = find.byType(SkillInstallSheet);
  final install = find.text('从 GitHub 安装');
  Future<void> open(WidgetTester tester, {double scale = 1}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 740);
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    repository = AppSettingsRepository(await SharedPreferences.getInstance(),
        localDefaultsLoader: () async => null);
    installer = _Installer();
    await tester.pumpWidget(ProviderScope(
      overrides: [
        appSettingsRepositoryProvider.overrideWithValue(repository),
        skillInstallerServiceProvider.overrideWithValue(installer),
        skillRuntimeServiceProvider.overrideWithValue(_Skills(repository)),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: const SettingsPage(),
      ),
    ));
    await tester.pumpAndSettle();
    final manage = find.text('管理 Skills');
    await tester.ensureVisible(manage);
    await tester.tap(manage);
    await tester.pumpAndSettle();
    expect(sheet, findsOneWidget);
  }

  testWidgets('skill switches refresh both the modal and overview in place',
      (tester) async {
    await open(tester);
    expect(find.byType(Switch), findsNothing);
    final toggle = find.byKey(const ValueKey('skill-toggle-papers'));
    expect(tester.widget<AppCompactSwitch>(toggle).value, isTrue);
    await tester.tap(find.text('论文阅读'));
    await tester.pumpAndSettle();
    expect(await repository.getDisabledSkillIds(), {'papers'});
    expect(tester.widget<AppCompactSwitch>(toggle).value, isFalse);
    expect(find.text('已启用 0 / 1'), findsOneWidget);
    expect(find.text('0/1 已启用'), findsOneWidget);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(await repository.getDisabledSkillIds(), isEmpty);
    expect(tester.widget<AppCompactSwitch>(toggle).value, isTrue);
  });

  testWidgets('preinstalled Skill is fixed and a pending switch stays in place',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 740));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const builtin = SkillCatalogEntry(
      id: 'skill-creator',
      name: '技能制作',
      description: '整理流程',
      qualifiedPath: '/skills/builtin/skill-creator',
      isEnabled: true,
      isPreinstalled: true,
    );
    const papers = SkillCatalogEntry(
      id: 'papers',
      name: '论文阅读',
      description: '按主题归档本地文献',
      qualifiedPath: '/skills/installed/papers',
      isEnabled: false,
    );
    const notes = SkillCatalogEntry(
      id: 'notes',
      name: '笔记整理',
      description: '整理每日笔记',
      qualifiedPath: '/skills/installed/notes',
      isEnabled: true,
    );
    final saved = Completer<List<SkillCatalogEntry>>();
    final writes = <(String, bool)>[];
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
          body: SkillInstallSheet(
        skills: const [builtin, papers, notes],
        resolver: const GitHubSkillSourceResolver(),
        onToggle: (id, value) {
          writes.add((id, value));
          return saved.future;
        },
      )),
    ));
    final title = find.text('已安装');
    final summary = find.text('已启用 2 / 3');
    expect(tester.getTopLeft(summary).dx - tester.getTopRight(title).dx,
        lessThan(24));
    expect(find.text('预装'), findsOneWidget);
    expect(
        find.byKey(const ValueKey('skill-toggle-skill-creator')), findsNothing);
    await tester.tap(find.text('技能制作'));
    expect(writes, isEmpty);

    final toggle = find.byKey(const ValueKey('skill-toggle-papers'));
    final neighbor = find.byKey(const ValueKey('skill-toggle-notes'));
    final label = find.text('论文阅读');
    final textOrigin = tester.getTopLeft(label);
    final switchOrigin = tester.getTopLeft(toggle);
    await tester.tap(toggle);
    for (final delta in [
      Duration.zero,
      const Duration(milliseconds: 16),
      const Duration(milliseconds: 200)
    ]) {
      await tester.pump(delta);
      expect(tester.getTopLeft(label), textOrigin);
      expect(tester.getTopLeft(toggle), switchOrigin);
      expect(tester.widget<AppCompactSwitch>(toggle).value, isTrue);
      expect(tester.widget<AppCompactSwitch>(neighbor).onChanged, isNotNull);
    }
    expect(writes, [('papers', true)]);
    expect(find.text('已启用 3 / 3'), findsOneWidget);
    saved.complete([builtin, papers.withEnabled(true), notes]);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(label), textOrigin);
    expect(tester.getTopLeft(toggle), switchOrigin);
    expect(tester.widget<AppCompactSwitch>(toggle).value, isTrue);
  });

  if (kIsWeb) {
    testWidgets('web keeps installed toggles and hides local installation',
        (tester) async {
      await open(tester);
      expect(install, findsNothing);
      expect(find.textContaining('网页版暂不支持'), findsOneWidget);
      expect(find.byKey(const ValueKey('skill-toggle-papers')), findsOneWidget);
      expect(installer.requests, isEmpty);
    });
    return;
  }

  testWidgets(
      'skill install validates, submits once and records only a public address',
      (tester) async {
    await open(tester);
    await tester.tap(install);
    await tester.pumpAndSettle();
    final action = find.text('安装');
    await tester.enterText(
        find.byType(TextField), 'https://secret@github.com/demo/repo');
    await tester.tap(action);
    await tester.pumpAndSettle();
    expect(find.textContaining('请填写公开'), findsOneWidget);
    expect(installer.requests, isEmpty);
    const url = 'https://github.com/demo/repo/tree/main/papers';
    await tester.enterText(find.byType(TextField), '$url?key=sample#readme');
    expect(installer.requests, isEmpty);
    final location = tester.getCenter(action);
    await tester.tap(action);
    // A second physical tap during dismissal must not reach the page behind it.
    await tester.tapAt(location);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    expect(installer.requests, [url]);
    expect(await repository.getLatestSkillInstallUrl(), isNull);
    expect(find.text('安装中'), findsOneWidget);
    expect(find.byType(ActionMark), findsOneWidget);
    installer.result.complete(const SkillInstallResult(
        skillId: 'papers', installedPath: '/skills/papers'));
    await tester.pumpAndSettle();
    expect(await repository.getLatestSkillInstallUrl(), url);
    expect(find.text('Skill 安装成功'), findsOneWidget);
    expect(find.byType(ActionMark), findsNothing);
  });

  testWidgets('failed install keeps previous address and allows retry',
      (tester) async {
    await open(tester);
    const previous = 'https://github.com/demo/earlier';
    await repository.saveLatestSkillInstallUrl(previous);
    await tester.tap(install);
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byType(TextField), 'https://github.com/demo/test');
    await tester.tap(find.text('安装'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(installer.requests, hasLength(1));
    installer.result
        .completeError(StateError('error?credential=private-value'));
    await tester.pumpAndSettle();
    expect(await repository.getLatestSkillInstallUrl(), previous);
    expect(find.textContaining('安装失败'), findsOneWidget);
    expect(find.textContaining('private-value'), findsNothing);
    await tester.tap(find.text('管理 Skills'));
    await tester.pumpAndSettle();
    expect(install, findsOneWidget);
    expect(installer.requests, hasLength(1));
  });

  testWidgets(
      'cancel a draft with the keyboard up at double scale without installing',
      (tester) async {
    await open(tester, scale: 2);
    await tester.tap(install);
    await tester.pumpAndSettle();
    tester.view.viewInsets = const FakeViewPadding(bottom: 310);
    await tester.enterText(
        find.byType(TextField), 'https://github.com/demo/repo');
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(sheet, findsOneWidget);
    expect(install, findsOneWidget);
    expect(installer.requests, isEmpty);
    expect(await repository.getLatestSkillInstallUrl(), isNull);
  });
}
