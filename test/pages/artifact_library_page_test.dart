import 'dart:async';
import 'dart:io';

import 'package:ai_chat/models/artifact/application_display.dart';
import 'package:ai_chat/models/artifact/application_runtime.dart';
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
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:ai_chat/widgets/chat_drawer.dart';
import 'package:ai_chat/widgets/shared/app_chat_icons.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _EmptySkills extends Fake implements SkillRuntimeService {
  @override
  Future<List<SkillCatalogEntry>> listInstalledSkills() async => const [];
}

class _RetryHistory extends Fake implements WebChatStorage {
  final next = Completer<List<ChatGroup>>();
  var reads = 0;

  @override
  Future<Set<int>> groupsWithToolResults({
    required Set<String> toolNames,
    bool successOnly = true,
  }) async {
    if (++reads == 1) throw StateError('private storage error');
    return const <int>{};
  }

  @override
  Future<List<ChatGroup>> getAllGroups() => next.future;
}

void main() {
  late WebChatStorage history;
  late int owner;
  late int appMessage;
  late ProviderContainer scope;
  const instance = '0123456789abcdef0123456789abcdef';
  const otherInstance = 'fedcba9876543210fedcba9876543210';
  final shortcut = find.byKey(const ValueKey('drawer-artifact-library'));

  Future<int> save(int index,
          {bool app = false,
          String appInstance = instance,
          String? name,
          int? recordedMinute,
          ApplicationRuntime runtime = ApplicationRuntime.html,
          ApplicationDisplayMode displayMode =
              ApplicationDisplayMode.utility}) =>
      history.insertMessage(
          ChatMessage(
            role: MessageRole.assistant,
            text: 'Saved',
            timestamp: DateTime(2026, 10, 1)
                .add(Duration(minutes: recordedMinute ?? index)),
            contentType: MessageContentType.toolResult,
            status: MessageStatus.completed,
            payloadJson: ToolResult(
              toolName: app ? 'create_application' : 'create_visualization',
              status: ToolExecutionStatus.success,
              data: {
                'title': name ?? (app ? '花费记录' : '第$index周的销售数据'),
                'type': 'html',
                'artifactId': 'week-$index',
                'sourcePath':
                    '/workspaces/private-id/artifacts/week-$index${app ? runtime.extension : '.html'}',
                if (app) 'instanceId': appInstance,
                if (app) 'runtime': runtime.wireValue,
                if (app) 'display': displayMode.wireValue,
                if (app) 'uses': ['chat'],
              },
            ).toJson(),
          ),
          owner);

  Future<void> start(WidgetTester tester,
      {double scale = 1,
      int count = 1,
      int appCount = 1,
      bool duplicateApp = false,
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
    if (duplicateApp) {
      await save(count + 2,
          app: true, appInstance: otherInstance, recordedMinute: count + 1);
    }
    for (var index = 1; index < appCount; index++) {
      await save(count + 2 + index,
          app: true,
          appInstance: index.toRadixString(16).padLeft(32, '0'),
          name: '运营应用 $index');
    }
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

  Future<ApplicationStore> startWithData(WidgetTester tester,
      {bool duplicateApp = false}) async {
    final directory = (await tester
        .runAsync(() => Directory.systemTemp.createTemp('library-data-')))!;
    addTearDown(() => directory.delete(recursive: true));
    // Private data is a sibling of the sandbox, so isolate both directories.
    final root = FileToolRootService(
        rootDirectory: Directory('${directory.path}/agent'));
    await start(tester, root: root, duplicateApp: duplicateApp);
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

  Future<void> requestClear(WidgetTester tester,
      {String actionLabel = '花费记录的操作'}) async {
    await tester.tap(find.byTooltip(actionLabel));
    await tester.pumpAndSettle();
    await tester.tap(find.text('清空数据'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('清空小应用数据'), findsOneWidget);
  }

  Future<void> confirmClear(WidgetTester tester) async {
    await tester.tap(find.text('清空'));
    final cleared = find.text('已清空小应用数据');
    // Alternate real filesystem completions with the widget's fake clock.
    for (var i = 0; i < 100 && cleared.evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
    }
    expect(cleared, findsOneWidget);
  }

  testWidgets(
      'retry preserves the library query and keeps a single loading mark',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final storage = _RetryHistory();
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(ProviderScope(
      overrides: [
        databaseProvider.overrideWithValue(storage),
        sharedPreferencesProvider.overrideWithValue(prefs),
      ],
      child: MaterialApp(
          theme: AppTheme.dark(), home: const ArtifactLibraryPage()),
    ));
    await tester.pumpAndSettle();
    expect(find.text('目录读取失败'), findsOneWidget);
    expect(find.textContaining('private storage error'), findsNothing);
    final search = find.byType(TextField);
    await tester.enterText(search, '日程');
    await tester.tap(find.text('重试'));
    await tester.pump();
    expect(find.byType(ActionMark), findsOneWidget);
    expect(find.text('正在读取目录'), findsOneWidget);
    expect(storage.reads, 2);
    storage.next.complete([]);
    await tester.pumpAndSettle();
    expect(find.byType(ActionMark), findsNothing);
    expect(find.text('没有符合条件的结果'), findsOneWidget);
    expect(tester.widget<TextField>(search).controller!.text, '日程');
    await tester.tap(find.byTooltip('清除搜索'));
    await tester.pumpAndSettle();
    expect(find.text('本地对话中还没有作品或小应用'), findsOneWidget);
  });

  testWidgets('same-name apps stay distinct in the list and before clearing',
      (tester) async {
    final store = await startWithData(tester, duplicateApp: true);
    expect(find.text('花费记录'), findsNWidgets(2));
    final newest = find.textContaining('同名第 1 项');
    final oldest = find.textContaining('同名第 2 项');
    expect(newest, findsOneWidget);
    expect(oldest, findsOneWidget);
    const second = '花费记录的操作（同名第 2 项 · 10月1日 00:02）';
    await choose(tester, second, '收藏');
    await choose(tester, '筛选作品与小应用', '收藏');
    expect(newest, findsNothing);
    expect(oldest, findsOneWidget);
    await requestClear(tester, actionLabel: second);
    expect(find.textContaining('同名第 2 项 · 10月1日 00:02'), findsNWidgets(2));
    expect(find.byType(ActionMark, skipOffstage: false), findsNothing);
    await tester.pumpAndSettle();
    await confirmClear(tester);
    expect(await total(tester, store), isNull);
    expect(await total(tester, store, otherInstance), 42);
  });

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
    await confirmClear(tester);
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
    final visible = find
        .byWidgetPredicate(
            (w) => w.key is ValueKey<String> &&
                (w.key! as ValueKey<String>).value.startsWith('library-item-'))
        .hitTestable()
        .evaluate()
        .length;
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
      'opening binds the app to its owner and back restores the library search',
      (tester) async {
    await start(tester, appCount: 18);
    await choose(tester, '筛选作品与小应用', '小应用');
    final search = find.byType(TextField);
    await tester.enterText(search, '运营复盘');
    await tester.pumpAndSettle();
    final scrollable = find.descendant(
        of: find.byType(ListView), matching: find.byType(Scrollable));
    await tester.scrollUntilVisible(find.text('花费记录'), 280,
        scrollable: scrollable);
    await tester.pumpAndSettle();
    final offset = tester.state<ScrollableState>(scrollable).position.pixels;
    expect(offset, greaterThan(0));
    await tester.tap(find.text('花费记录'));
    await tester.pumpAndSettle();
    expect(scope.read(currentGroupProvider)?.id, owner);
    expect(find.byType(ApplicationPage), findsOneWidget);
    expect(find.text('应用功能已停用。'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byType(ArtifactLibraryPage), findsOneWidget);
    expect(find.text('小应用'), findsOneWidget);
    expect(tester.widget<TextField>(search).controller!.text, '运营复盘');
    expect(tester.state<ScrollableState>(scrollable).position.pixels, offset);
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

  testWidgets('only an opened search keyboard resumes after ordinary back',
      (tester) async {
    await start(tester);
    final search = find.byType(TextField);
    await tester.enterText(search, '花费');
    tester.view.viewInsets = const FakeViewPadding(bottom: 260);
    await tester.pumpAndSettle();
    await tester.tap(find.text('花费记录'));
    await tester.pumpAndSettle();
    tester.view.resetViewInsets();
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(search).focusNode!.hasFocus, isTrue);
    expect(tester.widget<TextField>(search).controller!.text, '花费');

    await tester.tap(find.text('花费记录'));
    await tester.pumpAndSettle();
    final page = tester.widget<ApplicationPage>(find.byType(ApplicationPage));
    // Exercise only the route callback that a successful SDK attachment uses.
    page.onDraftAttached!();
    await tester.pumpAndSettle();
    expect(find.byType(ArtifactLibraryPage), findsNothing);
    expect(scope.read(currentGroupProvider)?.id, owner);
    expect(shortcut, findsOneWidget);
  });

  testWidgets(
      'library distinguishes 3D, React and immersive applications with icons and labels',
      (tester) async {
    await start(tester, scale: 1.4, count: 0);
    await save(
      10,
      app: true,
      appInstance: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
      name: '行星沙盒',
      runtime: ApplicationRuntime.reactThree180,
      displayMode: ApplicationDisplayMode.immersive,
    );
    await save(
      11,
      app: true,
      appInstance: 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
      name: '机械结构预览',
      runtime: ApplicationRuntime.three180,
      displayMode: ApplicationDisplayMode.utility,
    );
    await save(
      12,
      app: true,
      appInstance: 'cccccccccccccccccccccccccccccccc',
      name: '像素迷宫',
      runtime: ApplicationRuntime.html,
      displayMode: ApplicationDisplayMode.immersive,
    );

    await tester.tap(find.byTooltip('刷新目录'));
    await tester.pumpAndSettle();

    expect(find.byIcon(LucideIcons.box), findsNWidgets(2));
    expect(find.byIcon(LucideIcons.circlePlay), findsOneWidget);
    expect(find.textContaining('3D 沉浸小应用'), findsOneWidget);
    expect(find.textContaining('3D 小应用'), findsOneWidget);
    expect(find.textContaining('沉浸小应用'), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });
}
