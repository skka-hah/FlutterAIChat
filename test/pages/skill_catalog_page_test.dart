import 'package:ai_chat/models/skill/bundled_skill.dart';
import 'package:ai_chat/pages/skill_catalog_detail_page.dart';
import 'package:ai_chat/pages/skill_catalog_page.dart';
import 'package:ai_chat/services/skills/skill_installer_service.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/settings/skill_catalog_emblem.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _writing = BundledSkill(
  id: 'letter-review',
  title: '书信校对',
  description: '检查收信人能否理解和跟进。',
  category: '写作',
  version: '1.2.3',
  contents: 'fixture',
);

const _learning = BundledSkill(
  id: 'lesson-outline',
  title: '课程提纲',
  description: '整理课程资料。',
  category: '资料整理',
  version: '1.0.0',
  contents: 'fixture',
);

Finder _key(String value) => find.byKey(ValueKey(value));

void main() {
  testWidgets('catalog opens a detail and refreshes only the returning row',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final reads = <String>[];
    var installed = false;
    await _open(
      tester,
      SkillCatalogPage(
        skills: const [_writing, _learning],
        loadState: (id) async {
          reads.add(id);
          if (id == _learning.id) throw StateError('Status unavailable');
          return installed
              ? BundledSkillInstallState.installed
              : BundledSkillInstallState.available;
        },
        onInstall: (_) async => fail('Browsing does not install'),
      ),
    );
    expect(find.text('精选 Skills'), findsOneWidget);
    expect(_key('skill-catalog-group'), findsOneWidget);
    expect(find.byType(SkillCatalogEmblem), findsNWidgets(2));
    expect(find.text('状态未知'), findsOneWidget);
    expect(find.text('可安装'), findsNothing);

    final search = _key('skill-catalog-search');
    await tester.enterText(search, '没有匹配');
    await tester.pumpAndSettle();
    expect(find.text('没有匹配的 Skill'), findsOneWidget);
    final clear = _key('skill-catalog-clear-search');
    expect(tester.getSize(clear).shortestSide, greaterThanOrEqualTo(44));
    await tester.tap(clear);
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isTrue);
    expect(find.byType(SkillCatalogEmblem), findsNWidgets(2));
    await tester.enterText(search, 'LETTER');
    await tester.pumpAndSettle();
    final item = _key('skill-catalog-entry-${_writing.id}');
    expect(_key('skill-catalog-entry-${_learning.id}'), findsNothing);
    expect(tester.getSize(item).height, greaterThanOrEqualTo(44));
    await tester.tap(item);
    await tester.pumpAndSettle();
    expect(find.byType(SkillCatalogDetailPage), findsOneWidget);
    expect(find.byType(SkillCatalogPage), findsNothing);
    installed = true;
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(search).controller?.text, 'LETTER');
    expect(tester.testTextInput.isVisible, isFalse);
    expect(find.text('已启用'), findsOneWidget);
    expect(reads.where((id) => id == _learning.id), hasLength(1));
    expect(reads.last, _writing.id);
  });

  testWidgets('catalog only shows status for an installed preinstalled Skill',
      (tester) async {
    final builtin = bundledSkills.firstWhere((skill) => skill.preinstalled);
    await _open(
        tester,
        SkillCatalogPage(
          skills: [builtin],
          loadState: (_) async => BundledSkillInstallState.installed,
          loadEnabled: (_) async =>
              fail('The preinstalled state does not use a switch preference'),
          onInstall: (_) async =>
              fail('Preinstalled Skills are provisioned by the app'),
          onSetEnabled: (id, enabled) async =>
              fail('Preinstalled Skills cannot be toggled'),
        ));

    expect(find.text('预装'), findsOneWidget);
    await tester.tap(_key('skill-catalog-entry-${builtin.id}'));
    await tester.pumpAndSettle();
    expect(find.text('已启用 · 由应用管理'), findsOneWidget);
    expect(_key('skill-catalog-enabled'), findsNothing);
    expect(_key('skill-catalog-install'), findsNothing);
  });

  testWidgets('returning from a routed detail restores the scrolled results',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _open(
      tester,
      SkillCatalogPage(
        skills: [
          for (var index = 0; index < 24; index++)
            BundledSkill(
              id: 'sample-$index',
              title: '目录样例 $index',
              description: '示例用途',
              category: '资料整理',
              version: '1.0.0',
              contents: 'fixture',
            ),
        ],
        loadState: (_) async => BundledSkillInstallState.available,
        onInstall: (_) async => fail('Browsing does not install'),
      ),
    );
    final search = _key('skill-catalog-search');
    await tester.enterText(search, 'sample');
    await tester.pumpAndSettle();
    final scrollable = find.descendant(
      of: find.byKey(const PageStorageKey('skill-catalog-directory')),
      matching: find.byType(Scrollable),
    );
    final entry = _key('skill-catalog-entry-sample-18');
    await tester.scrollUntilVisible(entry, 180, scrollable: scrollable);
    await tester.pumpAndSettle();
    final offset = tester.state<ScrollableState>(scrollable).position.pixels;
    expect(offset, greaterThan(200));
    expect(entry.hitTestable(), findsOneWidget);
    await tester.tap(entry);
    await tester.pumpAndSettle();
    expect(find.byType(SkillCatalogDetailPage), findsOneWidget);
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(search).controller?.text, 'sample');
    expect(tester.testTextInput.isVisible, isFalse);
    expect(tester.state<ScrollableState>(scrollable).position.pixels, offset);
    expect(entry.hitTestable(), findsOneWidget);
  });

  testWidgets('larger text leaves the detail and both main actions reachable',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _open(
      tester,
      SkillCatalogPage(
        skills: const [_writing, _learning],
        loadState: (_) async => BundledSkillInstallState.available,
        onInstall: (_) async => fail('Browsing does not install'),
      ),
      textScaler: const TextScaler.linear(1.5),
    );
    final item = _key('skill-catalog-entry-${_writing.id}');
    expect(item.hitTestable(), findsOneWidget);
    await tester.tap(item);
    await tester.pumpAndSettle();
    expect(find.byTooltip('返回').hitTestable(), findsOneWidget);
    expect(_key('skill-catalog-install').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('optional peer view does not reset the Skills filter',
      (tester) async {
    await _open(
      tester,
      SkillCatalogPage(
        skills: const [_writing, _learning],
        loadState: (_) async => BundledSkillInstallState.available,
        onInstall: (_) async => fail('Browsing does not install'),
        mcpPanel: const Center(child: Text('MCP 目录')),
      ),
    );
    final search = _key('skill-catalog-search');
    expect(find.text('精选组件'), findsOneWidget);
    await tester.enterText(search, 'LETTER');
    await tester.pumpAndSettle();
    await tester.tap(_key('skill-catalog-tab-mcp'));
    await tester.pumpAndSettle();
    expect(find.text('MCP 目录'), findsOneWidget);
    expect(search.hitTestable(), findsNothing);
    await tester.tap(_key('skill-catalog-tab-skills'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(search).controller?.text, 'LETTER');
    expect(_key('skill-catalog-entry-${_writing.id}').hitTestable(),
        findsOneWidget);
    expect(_key('skill-catalog-entry-${_learning.id}'), findsNothing);
  });
}

Future<void> _open(
  WidgetTester tester,
  SkillCatalogPage page, {
  TextScaler textScaler = TextScaler.noScaling,
}) async {
  await tester.pumpWidget(MaterialApp(
    theme: AppTheme.light(),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: textScaler),
      child: child!,
    ),
    home: Scaffold(
      body: Builder(
        builder: (context) => TextButton(
          onPressed: () => Navigator.of(context).push<void>(
            MaterialPageRoute(builder: (_) => page),
          ),
          child: const Text('打开目录'),
        ),
      ),
    ),
  ));
  await tester.tap(find.text('打开目录'));
  await tester.pumpAndSettle();
}
