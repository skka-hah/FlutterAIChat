import 'dart:async';

import 'package:ai_chat/models/skill/bundled_skill.dart';
import 'package:ai_chat/services/skills/skill_installer_service.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/settings/skill_catalog_sheet.dart';
import 'package:ai_chat/widgets/shared/app_compact_switch.dart';
import 'package:ai_chat/widgets/shared/app_bottom_sheet.dart';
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
  category: '学习',
  version: '1.0.0',
  contents: 'fixture',
);

Finder _key(String value) => find.byKey(ValueKey(value));

void main() {
  testWidgets('search, explicit install retry and disable keep the same entry',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final failed = Completer<void>();
    var installs = 0;
    var installed = false;
    var enabled = true;
    final sheet = SkillCatalogSheet(
      skills: const [_writing, _learning],
      loadState: (id) async => id == _writing.id && installed
          ? BundledSkillInstallState.installed
          : BundledSkillInstallState.available,
      loadEnabled: (_) async => enabled,
      onInstall: (id) async {
        expect(id, _writing.id);
        if (++installs == 1) await failed.future;
        installed = true;
      },
      onSetEnabled: (id, value) async {
        expect(id, _writing.id);
        enabled = value;
      },
    );
    await _open(tester, sheet);
    final search = _key('skill-catalog-search');
    final item = _key('skill-catalog-entry-${_writing.id}');
    final install = _key('skill-catalog-install');
    final status = _key('skill-catalog-installed-state');

    await tester.enterText(search, '无匹配');
    await tester.pumpAndSettle();
    expect(find.text('没有匹配的 Skill'), findsOneWidget);
    final clear = _key('skill-catalog-clear-search');
    expect(tester.getSize(clear).shortestSide, greaterThanOrEqualTo(44));
    await tester.tap(clear);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(search).controller?.text, isEmpty);
    expect(tester.testTextInput.isVisible, isTrue);
    expect(_key('skill-catalog-entry-${_learning.id}'), findsOneWidget);
    expect(find.text('可安装'), findsNothing);
    await tester.enterText(search, 'LETTER');
    await tester.pumpAndSettle();
    expect(_key('skill-catalog-entry-${_learning.id}'), findsNothing);
    expect(tester.getSize(item).height, greaterThanOrEqualTo(44));
    expect(install, findsNothing);
    await tester.tap(item);
    await tester.pumpAndSettle();
    expect(installs, 0);
    expect(find.text('精选 Skills'), findsNothing);
    expect(find.text(_writing.title), findsOneWidget);
    expect(tester.getSize(_key('skill-catalog-back')).shortestSide,
        greaterThanOrEqualTo(44));
    expect(find.text('应用内置 · 免费安装'), findsOneWidget);
    expect(find.text('版本 1.2.3'), findsOneWidget);
    expect(find.text('安装后可在聊天输入 /letter-review 调用。'), findsOneWidget);

    await tester.tap(install);
    await tester.pump();
    expect(tester.widget<FilledButton>(install).onPressed, isNull);
    await tester.tap(install, warnIfMissed: false);
    expect(installs, 1);
    failed.completeError(StateError('disk unavailable'));
    await tester.pumpAndSettle();
    expect(find.text('安装失败，请重试。'), findsOneWidget);
    expect(find.text('重试安装'), findsOneWidget);
    expect(find.textContaining('disk unavailable'), findsNothing);

    await tester.tap(install);
    await tester.pumpAndSettle();
    expect(installs, 2);
    expect(install, findsNothing);
    expect(find.descendant(of: status, matching: find.text('已启用')),
        findsOneWidget);
    expect(find.text('在聊天输入 /letter-review 调用，也可以直接描述任务。'), findsOneWidget);
    final toggle = _key('skill-catalog-enabled');
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(tester.widget<AppCompactSwitch>(toggle).value, isFalse);
    expect(find.descendant(of: status, matching: find.text('已停用')),
        findsOneWidget);
    expect(find.text('启用后可在聊天输入 /letter-review 调用。'), findsOneWidget);

    await tester.tap(_key('skill-catalog-back'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(search).controller?.text, 'LETTER');
    expect(tester.testTextInput.isVisible, isFalse);
    expect(item, findsOneWidget);
    expect(find.text('已停用'), findsOneWidget);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(find.byType(SkillCatalogSheet), findsNothing);
    await tester.tap(find.text('打开目录'));
    await tester.pumpAndSettle();
    expect(find.text('已停用'), findsOneWidget);
  });

  testWidgets(
      'status failure keeps browsing available and retry respects source conflict',
      (tester) async {
    var reads = 0;
    await _open(
      tester,
      SkillCatalogSheet(
        skills: const [_writing, _learning],
        loadState: (id) async {
          if (id == _learning.id) return BundledSkillInstallState.available;
          if (++reads == 1) throw StateError('unavailable');
          return BundledSkillInstallState.conflict;
        },
        onInstall: (_) async => fail('Conflict must never install'),
      ),
    );
    expect(find.text('状态未知'), findsOneWidget);
    expect(_key('skill-catalog-entry-${_learning.id}'), findsOneWidget);
    await tester.tap(_key('skill-catalog-entry-${_writing.id}'));
    await tester.pumpAndSettle();
    expect(find.text('暂时无法读取此 Skill 的状态。'), findsOneWidget);
    expect(_key('skill-catalog-install'), findsNothing);
    await tester.tap(_key('skill-catalog-retry-status'));
    await tester.pumpAndSettle();
    expect(find.textContaining('已安装其他来源的同名 Skill'), findsOneWidget);
    expect(_key('skill-catalog-install'), findsNothing);
    expect(_key('skill-catalog-enabled'), findsNothing);
  });

  testWidgets('post-install read retry does not repeat a successful install',
      (tester) async {
    var installs = 0;
    var failRead = false;
    await _open(
      tester,
      SkillCatalogSheet(
        skills: const [_writing],
        loadState: (_) async {
          if (failRead) {
            failRead = false;
            throw StateError('temporarily unreadable');
          }
          return installs == 0
              ? BundledSkillInstallState.available
              : BundledSkillInstallState.installed;
        },
        onInstall: (_) async {
          installs++;
          failRead = true;
        },
      ),
    );
    await tester.tap(_key('skill-catalog-entry-${_writing.id}'));
    await tester.pumpAndSettle();
    await tester.tap(_key('skill-catalog-install'));
    await tester.pumpAndSettle();
    expect(find.text('安装失败，请重试。'), findsNothing);
    expect(_key('skill-catalog-install'), findsNothing);
    await tester.tap(_key('skill-catalog-retry-status'));
    await tester.pumpAndSettle();
    expect(find.text('已启用'), findsOneWidget);
    expect(installs, 1);
  });

  testWidgets('returning from detail restores a scrolled search result',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _open(
      tester,
      SkillCatalogSheet(
        skills: [
          for (var index = 0; index < 24; index++)
            BundledSkill(
              id: 'sample-$index',
              title: '目录样例 $index',
              description: '示例用途',
              category: '学习',
              version: '1.0.0',
              contents: 'fixture',
            ),
        ],
        loadState: (_) async => BundledSkillInstallState.available,
        onInstall: (_) async => fail('Browsing must not install'),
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
    final offset = tester.state<ScrollableState>(scrollable).position.pixels;
    expect(offset, greaterThan(200));
    await tester.tap(entry);
    await tester.pumpAndSettle();
    expect(find.text('目录样例 18'), findsOneWidget);

    await tester.tap(_key('skill-catalog-back'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(search).controller?.text, 'sample');
    expect(tester.testTextInput.isVisible, isFalse);
    expect(tester.state<ScrollableState>(scrollable).position.pixels, offset);
    expect(entry.hitTestable(), findsOneWidget);
  });
}

Future<void> _open(WidgetTester tester, SkillCatalogSheet sheet) async {
  await tester.pumpWidget(MaterialApp(
    theme: AppTheme.light(),
    home: Scaffold(
      body: Builder(
        builder: (context) => TextButton(
          onPressed: () => showAppBottomSheet<void>(
            context: context,
            mode: AppBottomSheetMode.adaptive,
            body: sheet,
          ),
          child: const Text('打开目录'),
        ),
      ),
    ),
  ));
  await tester.tap(find.text('打开目录'));
  await tester.pumpAndSettle();
}
