import 'dart:async';

import 'package:ai_chat/providers/chat_dependency_providers.dart';
import 'package:ai_chat/providers/memory_providers.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/memory/memory_store.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:ai_chat/widgets/settings/memory_settings_sheet.dart';
import 'package:ai_chat/widgets/shared/app_compact_switch.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _EmptyStore extends Fake implements MemoryStore {
  @override
  Future<List<MemoryTopic>> list() async => [];
}

class _Topic extends Fake implements MemoryTopic {
  @override
  String get name => '阅读偏好';

  @override
  String get description => '推荐书目时';

  @override
  String get text => '喜欢独立书店，尤其是有旅行和摄影区的书店。';
}

class _RetryStore extends Fake implements MemoryStore {
  final _topic = _Topic();
  final pendingDelete = Completer<void>();
  int attempts = 0;
  int deletes = 0;

  @override
  Future<List<MemoryTopic>> list() async {
    if (attempts++ == 0) throw StateError('temporary read failure');
    return pendingDelete.isCompleted ? [] : [_topic];
  }

  @override
  Future<void> delete(MemoryTopic topic) async {
    expect(topic, same(_topic));
    deletes++;
    await pendingDelete.future;
  }
}

void main() {
  for (final spec in AppThemeSpec.builtInThemes()) {
    testWidgets('memory controls remain independent on ${spec.id}',
        (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final repository = AppSettingsRepository(prefs);
      await tester.pumpWidget(ProviderScope(
        overrides: [
          appSettingsRepositoryProvider.overrideWithValue(repository),
          memoryStoreProvider.overrideWithValue(_EmptyStore()),
        ],
        child: MaterialApp(
          theme: AppTheme.fromSpec(spec),
          home: const Scaffold(body: SafeArea(child: MemorySettingsRow())),
        ),
      ));
      expect(find.text('手动管理'), findsOneWidget);
      await tester.tap(find.text('长期记忆'));
      await tester.pumpAndSettle();
      final disclosure = find.textContaining('辅助模型');
      expect(disclosure, findsOneWidget);
      expect(find.textContaining('可能收费'), findsOneWidget);
      expect(find.textContaining('关闭开关'), findsNothing);
      expect(find.text('还没有保存的记忆'), findsOneWidget);
      await tester.tap(disclosure);
      await tester.pumpAndSettle();
      expect(find.textContaining('关闭开关'), findsOneWidget);
      await tester.tap(disclosure);
      await tester.pumpAndSettle();
      expect(find.textContaining('关闭开关'), findsNothing);
      expect(repository.useSavedMemory, isFalse);
      expect(repository.saveMemoryAutomatically, isFalse);
      expect(find.byType(AppCompactSwitch), findsNWidgets(2));
      await tester.tap(find.byType(AppCompactSwitch).last);
      await tester.pumpAndSettle();
      expect(repository.saveMemoryAutomatically, isTrue);
      expect(repository.useSavedMemory, isFalse);
      expect(tester.takeException(), isNull);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(find.text('仅整理'), findsOneWidget);
    });
  }

  testWidgets(
      'narrow reduced-motion sheet supports retry and confirmed deletion',
      (tester) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final repository =
        AppSettingsRepository(await SharedPreferences.getInstance());
    final store = _RetryStore();
    await tester.pumpWidget(ProviderScope(
      overrides: [
        appSettingsRepositoryProvider.overrideWithValue(repository),
        memoryStoreProvider.overrideWithValue(store),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            disableAnimations: true,
            textScaler: const TextScaler.linear(2),
          ),
          child: child!,
        ),
        home: const Scaffold(body: SafeArea(child: MemorySettingsRow())),
      ),
    ));
    Future<void> tap(Finder target) async {
      await tester.ensureVisible(target);
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    await tap(find.text('长期记忆'));
    expect(find.text('暂时无法读取记忆。'), findsOneWidget);
    await tap(find.text('重试'));
    expect(find.text('1 条'), findsOneWidget);
    await tap(find.textContaining('辅助模型'));
    expect(find.textContaining('关闭开关'), findsOneWidget);
    await tap(find.textContaining('辅助模型'));
    expect(tester.takeException(), isNull);
    await tap(find.text('跨对话使用'));
    expect(repository.useSavedMemory, isTrue);
    expect(repository.saveMemoryAutomatically, isFalse);
    await tap(find.text('阅读偏好'));
    expect(find.text('编辑记忆'), findsOneWidget);
    await tap(find.text('删除记忆'));
    expect(store.deletes, 0);
    await tap(find.text('取消'));
    expect(store.deletes, 0);
    await tap(find.text('删除记忆'));
    await tap(find.text('确认删除'));
    expect(store.deletes, 1);
    expect(find.text('正在删除…'), findsOneWidget);
    expect(find.byType(ActionMark), findsOneWidget);
    store.pendingDelete.complete();
    await tester.pumpAndSettle();
    expect(find.byType(ActionMark), findsNothing);
    expect(find.text('还没有保存的记忆'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
