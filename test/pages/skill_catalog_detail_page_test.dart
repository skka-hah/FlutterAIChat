import 'dart:async';

import 'package:ai_chat/models/skill/bundled_skill.dart';
import 'package:ai_chat/pages/skill_catalog_detail_page.dart';
import 'package:ai_chat/services/skills/skill_installer_service.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/settings/skill_catalog_emblem.dart';
import 'package:ai_chat/widgets/shared/app_compact_switch.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _id = 'document-outline';
const _install = ValueKey('skill-catalog-install');
const _enabled = ValueKey('skill-catalog-enabled');
const _retryStatus = ValueKey('skill-catalog-retry-status');

void main() {
  testWidgets('reduced motion keeps installation status and an in-place switch',
      (tester) async {
    final reading = Completer<BundledSkillInstallState>();
    final installing = Completer<void>();
    final disabling = Completer<void>();
    var installed = false;
    var enabled = true;
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: SkillCatalogDetailPage(
          skill: bundledSkills.first,
          loadState: (_) => installed
              ? Future.value(BundledSkillInstallState.installed)
              : reading.future,
          onInstall: (_) async {
            await installing.future;
            installed = true;
          },
          loadEnabled: (_) async => enabled,
          onSetEnabled: (_, value) async {
            await disabling.future;
            enabled = value;
          },
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('正在读取 Skill 状态'), findsOneWidget);
    expect(find.byKey(_install), findsNothing);
    expect(tester.binding.hasScheduledFrame, isFalse);

    reading.complete(BundledSkillInstallState.available);
    await tester.pumpAndSettle();
    final install = find.byKey(_install);
    final buttonBounds = tester.getRect(install);
    await tester.tap(install);
    await tester.pumpAndSettle();
    expect(find.text('正在安装'), findsOneWidget);
    expect(tester.getRect(install), buttonBounds);
    expect(tester.widget<FilledButton>(install).onPressed, isNull);
    expect(tester.binding.hasScheduledFrame, isFalse);

    installing.complete();
    await tester.pumpAndSettle();
    final enabledLabelOrigin = tester.getTopLeft(find.text('已启用'));
    final toggle = find.byKey(_enabled);
    final switchBounds = tester.getRect(toggle);
    final commandBounds = tester.getRect(find.text('/document-outline'));
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(find.text('已停用'), findsOneWidget);
    expect(enabled, isTrue);
    expect(tester.getTopLeft(find.text('已停用')), enabledLabelOrigin);
    expect(tester.getRect(toggle), switchBounds);
    expect(tester.getRect(find.text('/document-outline')), commandBounds);
    expect(tester.widget<AppCompactSwitch>(toggle).value, isFalse);
    expect(tester.binding.hasScheduledFrame, isFalse);
    disabling.complete();
    await tester.pumpAndSettle();
    expect(find.text('已停用'), findsOneWidget);
    expect(tester.getRect(toggle), switchBounds);
  });

  testWidgets('detail assigns one explicit action and reports enable state',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var installed = false;
    var enabled = true;
    var installs = 0;
    await _open(tester,
        loadState: (id) async => installed
            ? BundledSkillInstallState.installed
            : BundledSkillInstallState.available,
        onInstall: (id) async {
          expect(id, _id);
          installed = true;
          installs++;
        },
        loadEnabled: (_) async => enabled,
        onSetEnabled: (_, value) async => enabled = value);
    expect(find.text('资料提纲'), findsOneWidget);
    expect(find.byType(SkillCatalogEmblem), findsOneWidget);
    final emblem = tester.getRect(find.byType(SkillCatalogEmblem));
    final category = tester.getRect(find.text(bundledSkills.first.category));
    final purpose = tester.getRect(find.text(bundledSkills.first.description));
    expect(emblem.right, lessThan(purpose.left));
    expect(emblem.top, lessThan(category.bottom));
    expect(emblem.bottom, greaterThan(purpose.top));
    expect(
        tester.getRect(find.byKey(_install)).top -
            tester.getRect(find.text('/document-outline')).bottom,
        lessThan(64));
    expect(find.text('版本 1.0.0'), findsOneWidget);
    expect(find.byTooltip('复制调用命令'), findsNothing);
    expect(installs, 0);
    final install = find.byKey(_install);
    expect(tester.getSize(install).height, greaterThanOrEqualTo(44));
    await tester.tap(install);
    await tester.pumpAndSettle();
    expect(installs, 1);
    expect(install, findsNothing);
    expect(find.text('已启用'), findsOneWidget);
    expect(find.byTooltip('复制调用命令'), findsOneWidget);
    await tester.tap(find.byKey(_enabled));
    await tester.pumpAndSettle();
    expect(enabled, isFalse);
    expect(find.text('已停用'), findsOneWidget);
    expect(find.byTooltip('复制调用命令'), findsNothing);
  });

  testWidgets('installed package is preserved when refreshing status fails',
      (tester) async {
    var installed = false;
    var reads = 0;
    var installs = 0;
    await _open(tester, loadState: (_) async {
      if (++reads == 2) throw StateError('temporary unavailable');
      return installed
          ? BundledSkillInstallState.installed
          : BundledSkillInstallState.available;
    }, onInstall: (_) async {
      installed = true;
      installs++;
    });
    await tester.tap(find.byKey(_install));
    await tester.pumpAndSettle();
    expect(find.byKey(_install), findsNothing);
    expect(find.text('暂时无法读取此 Skill 的状态。'), findsOneWidget);
    await tester.tap(find.byKey(_retryStatus));
    await tester.pumpAndSettle();
    expect(find.text('已启用'), findsOneWidget);
    expect(installs, 1);
  });

  testWidgets('existing same-name package cannot be overwritten',
      (tester) async {
    await _open(tester,
        loadState: (_) async => BundledSkillInstallState.conflict,
        onInstall: (_) async =>
            fail('An installation conflict cannot publish'));
    expect(find.textContaining('其他来源的同名 Skill'), findsOneWidget);
    expect(find.byKey(_install), findsNothing);
    expect(find.byKey(_enabled), findsNothing);
  });
}

Future<void> _open(
  WidgetTester tester, {
  required Future<BundledSkillInstallState> Function(String) loadState,
  required Future<void> Function(String) onInstall,
  Future<bool> Function(String)? loadEnabled,
  Future<void> Function(String, bool)? onSetEnabled,
}) async {
  await tester.pumpWidget(MaterialApp(
    theme: AppTheme.light(),
    home: SkillCatalogDetailPage(
        skill: bundledSkills.first,
        loadState: loadState,
        onInstall: onInstall,
        loadEnabled: loadEnabled,
        onSetEnabled: onSetEnabled),
  ));
  await tester.pumpAndSettle();
}
