import 'dart:io';

import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/models/skill/skill_catalog_entry.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/pages/application_page.dart';
import 'package:ai_chat/pages/artifact_library_page.dart';
import 'package:ai_chat/pages/settings_page.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/application/application_store.dart';
import 'package:ai_chat/services/file_tools/file_tool_root_service.dart';
import 'package:ai_chat/services/skills/skill_runtime_service.dart';
import 'package:ai_chat/storage/web_chat_storage.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/widgets/chat_drawer.dart';
import 'package:ai_chat/widgets/shared/app_chat_icons.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _EmptySkills extends Fake implements SkillRuntimeService {
  @override
  Future<List<SkillCatalogEntry>> listInstalledSkills() async => const [];
}

void main() {
  late WebChatStorage history;
  late int owner;
  late int appMessage;
  late ProviderContainer scope;
  const instance = '0123456789abcdef0123456789abcdef';
  const otherInstance = 'fedcba9876543210fedcba9876543210';
  final shortcut = find.byTooltip(AppChatIcon.library.label);

  Future<int> save(int index, {bool app = false}) => history.insertMessage(
      ChatMessage(
        role: MessageRole.assistant,
        text: 'Saved',
        timestamp: DateTime(2026, 10, 1).add(Duration(minutes: index)),
        contentType: MessageContentType.toolResult,
        status: MessageStatus.completed,
        payloadJson: ToolResult(
          toolName: app ? 'create_application' : 'create_visualization',
          status: ToolExecutionStatus.success,
          data: {
            'title': app ? '花费记录' : '第$index周的销售数据',
            'type': 'html',
            'artifactId': 'week-$index',
            'sourcePath': '/workspaces/private-id/artifacts/week-$index.html',
            if (app) 'instanceId': instance,
            if (app) 'uses': ['chat'],
          },
        ).toJson(),
      ),
      owner);

  Future<void> start(WidgetTester tester,
      {double scale = 1,
      int count = 1,
      bool fromSettings = false,
      FileToolRootService? root}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final settings = AppSettingsRepository(preferences,
        localDefaultsLoader: () async => null);
    // Verify host policy without executing a WebView or reading a real source.
    await settings.addBlockedToolName('create_application');
    history = WebChatStorage.inMemory();
    final original = ChatGroup(title: '原对话');
    original.id = await history.insertGroup(original);
    final team = ChatGroup(title: '运营复盘');
    owner = team.id = await history.insertGroup(team);
    for (var index = 1; index <= count; index++) {
      await save(index);
    }
    appMessage = await save(count + 1, app: true);
    scope = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(history),
      sharedPreferencesProvider.overrideWithValue(preferences),
      appSettingsRepositoryProvider.overrideWithValue(settings),
      skillRuntimeServiceProvider.overrideWithValue(_EmptySkills()),
      fileToolRootServiceProvider.overrideWithValue(
          root ?? FileToolRootService(rootDirectory: Directory('unused-root'))),
    ]);
    addTearDown(scope.dispose);
    scope.read(groupsProvider.notifier).setGroups([original, team]);
    scope.read(currentGroupProvider.notifier).state = original;
    await tester.pumpWidget(UncontrolledProviderScope(
      container: scope,
      child: MaterialApp(
        theme: AppTheme.fromSpec(
            scale == 1 ? AppThemeSpec.claude() : AppThemeSpec.olivePaper()),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: fromSettings
            ? const SettingsPage()
            : const Scaffold(body: ChatDrawer(persistent: true)),
      ),
    ));
    await tester.pumpAndSettle();
    if (fromSettings) {
      final row = find.text(AppChatIcon.library.label);
      await tester.ensureVisible(row);
      await tester.pumpAndSettle();
      await tester.tap(row);
    } else {
      expect(tester.getSize(shortcut).shortestSide, greaterThanOrEqualTo(44));
      await tester.tap(shortcut);
    }
    await tester.pumpAndSettle();
    expect(find.byType(ArtifactLibraryPage), findsOneWidget);
    expect(find.byType(ApplicationPage), findsNothing);
    expect(find.textContaining('private-id'), findsNothing);
  }

  Future<void> choose(WidgetTester tester, String menu, String option) async {
    await tester.tap(find.byTooltip(menu));
    await tester.pumpAndSettle();
    await tester.tap(find.text(option).last);
    await tester.pumpAndSettle();
  }

  Future<ApplicationStore> startWithData(WidgetTester tester) async {
    final directory = (await tester
        .runAsync(() => Directory.systemTemp.createTemp('library-data-')))!;
    addTearDown(() => directory.delete(recursive: true));
    // Private data is a sibling of the sandbox, so isolate both directories.
    final root = FileToolRootService(
        rootDirectory: Directory('${directory.path}/agent'));
    await start(tester, root: root);
    final store = ApplicationStore.forHost(root);
    await tester.runAsync(() async {
      for (final id in [instance, otherInstance]) {
        await store.invoke(
            owner, id, 'storage.set', {'key': 'total', 'value': 42},
            active: () => true);
      }
    });
    return store;
  }

  Future<Object?> total(WidgetTester tester, ApplicationStore store,
          [String id = instance]) =>
      tester.runAsync<Object?>(() => store.invoke(
          owner, id, 'storage.get', {'key': 'total'},
          active: () => true));

  Future<void> requestClear(WidgetTester tester) async {
    await tester.tap(find.byTooltip('花费记录的操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('清空数据'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('清空小应用数据'), findsOneWidget);
  }

  testWidgets(
      'only an explicit confirmation clears the selected application data',
      (tester) async {
    final store = await startWithData(tester);
    await tester.tap(find.byTooltip('第1周的销售数据的操作'));
    await tester.pumpAndSettle();
    expect(find.text('清空数据'), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    await requestClear(tester);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(await total(tester, store), 42);
    expect(find.text('已清空小应用数据'), findsNothing);

    await requestClear(tester);
    await tester.tap(find.text('清空'));
    final cleared = find.text('已清空小应用数据');
    // Alternate real filesystem completions with the widget's fake clock.
    for (var i = 0; i < 100 && cleared.evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
    }
    expect(cleared, findsOneWidget);
    expect(await total(tester, store), isNull);
    expect(await total(tester, store, otherInstance), 42);
    expect(find.text('花费记录'), findsOneWidget);
    expect(find.byType(ApplicationPage), findsNothing);
    expect(scope.read(currentGroupProvider)?.title, '原对话');
  });

  testWidgets(
      'removing the owner during confirmation invalidates the clear request',
      (tester) async {
    final store = await startWithData(tester);
    await requestClear(tester);
    await history.deleteGroup(owner);
    await tester.tap(find.text('清空'));
    await tester.pumpAndSettle();
    expect(find.text('无法清空，内容可能已更新或移除'), findsOneWidget);
    expect(find.text('已清空小应用数据'), findsNothing);
    expect(await total(tester, store), 42);
    expect(find.byType(ApplicationPage), findsNothing);
  });

  testWidgets(
      'search, clear, star, filter and revisit a 30-item catalog without opening code',
      (tester) async {
    await start(tester, count: 29);
    final visible = find.byType(ListTile).hitTestable().evaluate().length;
    expect(visible, greaterThanOrEqualTo(8));
    expect(find.text('第1周的销售数据'), findsNothing);
    final search = find.byType(TextField);
    await tester.enterText(search, '无结果');
    await tester.pumpAndSettle();
    expect(find.text('没有符合条件的结果'), findsOneWidget);
    await tester.enterText(search, '第1周的 运营复盘');
    await tester.pumpAndSettle();
    expect(find.text('第1周的销售数据'), findsOneWidget);
    await choose(tester, '第1周的销售数据的操作', '收藏');
    await tester.tap(find.byTooltip('清除搜索'));
    await tester.pumpAndSettle();
    await choose(tester, '筛选作品与小应用', '收藏');
    expect(find.text('第1周的销售数据'), findsOneWidget);
    expect(find.text('花费记录'), findsNothing);
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    await tester.tap(shortcut);
    await tester.pumpAndSettle();
    await choose(tester, '筛选作品与小应用', '收藏');
    await choose(tester, '第1周的销售数据的操作', '取消收藏');
    expect(find.text('还没有收藏'), findsOneWidget);
    expect(scope.read(currentGroupProvider)?.title, '原对话');
    expect(find.byType(ApplicationPage), findsNothing);
  });

  testWidgets(
      'return to the exact owning message at larger text without opening the application',
      (tester) async {
    await start(tester, scale: 1.4);
    await choose(tester, '筛选作品与小应用', '小应用');
    await choose(tester, '花费记录的操作', '回到原对话');
    expect(find.byType(ArtifactLibraryPage), findsNothing);
    expect(find.byType(ApplicationPage), findsNothing);
    expect(scope.read(currentGroupProvider)?.id, owner);
    expect(scope.read(chatHistoryTargetProvider)?.messageId, appMessage);
  });

  testWidgets(
      'explicit open binds the app to its owner and respects disabled capabilities',
      (tester) async {
    await start(tester);
    await tester.tap(find.text('花费记录'));
    await tester.pumpAndSettle();
    expect(scope.read(currentGroupProvider)?.id, owner);
    expect(find.byType(ApplicationPage), findsOneWidget);
    expect(find.text('应用功能已停用。'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(shortcut, findsOneWidget);
  });

  testWidgets('a stale settings catalog cannot launch a removed application',
      (tester) async {
    await start(tester, fromSettings: true);
    await history.deleteGroup(owner);
    await tester.tap(find.text('花费记录'));
    await tester.pumpAndSettle();
    expect(find.byType(ApplicationPage), findsNothing);
    expect(scope.read(currentGroupProvider)?.title, '原对话');
    expect(find.text('本地对话中还没有作品或小应用'), findsOneWidget);
    expect(find.text('无法打开，内容可能已更新或移除'), findsOneWidget);
  });
}
