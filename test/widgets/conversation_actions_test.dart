import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/providers/chat_list_placement_provider.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/providers/memory_providers.dart';
import 'package:ai_chat/storage/web_chat_storage.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/chat_drawer.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  Future<ProviderContainer> open(WidgetTester tester,
      {bool dark = false, bool reduced = false}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(355, 790);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final storage = WebChatStorage(prefs);
    for (final name in ['旅行笔记', '阅读计划', '外部对话']) {
      await storage.insertGroup(ChatGroup(
        title: name,
        lastMessageAt: DateTime.now().subtract(Duration(
          minutes: switch (name) { '旅行笔记' => 3, '阅读计划' => 2, _ => 1 },
        )),
        backendId: name == '外部对话' ? 'remote' : localAgentBackendId,
      ));
    }
    final scope = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      databaseProvider.overrideWithValue(storage),
      canPauseMemoryProvider.overrideWithValue(true),
    ]);
    addTearDown(scope.dispose);
    final groups = await storage.getAllGroups()
      ..sort((a, b) => a.id!.compareTo(b.id!));
    scope.read(groupsProvider.notifier).setGroups(groups);
    scope.read(currentGroupProvider.notifier).state = groups.first;
    await tester.pumpWidget(UncontrolledProviderScope(
      container: scope,
      child: MaterialApp(
        theme: dark ? AppTheme.dark() : AppTheme.light(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
          child: child!,
        ),
        home: const Scaffold(body: ChatDrawer()),
      ),
    ));
    return scope;
  }

  Future<void> select(WidgetTester tester, int id, String action) async {
    await tester.longPress(find.byKey(ValueKey('drawer-chat-$id')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(action));
    await tester.pumpAndSettle();
  }

  testWidgets(
      'pin, archive, search, restore without switching or erasing the draft',
      (tester) async {
    final scope = await open(tester);
    final prefs = scope.read(sharedPreferencesProvider);
    final draft = scope.read(textControllerProvider)..text = '还在写';
    final title = find.text('阅读计划');
    await tester.longPress(title);
    await tester.pumpAndSettle();
    await tester.tap(find.text('置顶'));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(title).dy,
        lessThan(tester.getTopLeft(find.text('旅行笔记')).dy));
    expect(ChatListPlacement(prefs).state[2], ChatPlacement.pinned);
    await select(tester, 2, '取消置顶');
    expect(ChatListPlacement(prefs).state[2], isNull);
    await select(tester, 2, '归档');
    expect(title, findsNothing);
    expect(ChatListPlacement(prefs).state[2], ChatPlacement.archived);
    await tester.tap(find.byKey(const ValueKey('drawer-search-button')));
    await tester.pumpAndSettle();
    final search = find.byKey(const ValueKey('chat-drawer-search'));
    await tester.enterText(search, '阅读');
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpAndSettle();
    expect(title, findsOneWidget);
    await tester.tap(find.byTooltip('清除搜索'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('关闭搜索').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('drawer-archive-filter')));
    await tester.pumpAndSettle();
    expect(title, findsOneWidget);
    expect(find.text('旅行笔记'), findsNothing);
    await select(tester, 2, '移回对话列表');
    expect(find.text('旅行笔记'), findsOneWidget);
    expect(ChatListPlacement(prefs).state, isEmpty);
    expect(scope.read(currentGroupProvider)?.id, 1);
    expect(draft.text, '还在写');
  });

  testWidgets(
      'rename validates text, pausing memory affects one local chat only',
      (tester) async {
    final scope = await open(tester, dark: true, reduced: true);
    await select(tester, 2, '重命名');
    final field = find.byKey(const ValueKey('conversation-rename'));
    await tester.enterText(field, '   ');
    await tester.pump();
    expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, '保存'))
            .onPressed,
        isNull);
    await tester.enterText(field, '  小说书单  ');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.text('小说书单'), findsOneWidget);
    expect((await scope.read(databaseProvider).getGroupById(2))?.title, '小说书单');
    await select(tester, 2, '暂停自动记忆');
    expect(scope.read(memoryPausedProvider(1)), isFalse);
    expect(scope.read(memoryPausedProvider(2)), isTrue);
    await select(tester, 2, '恢复自动记忆');
    expect(scope.read(memoryPausedProvider(2)), isFalse);
    await tester.longPress(find.text('外部对话'));
    await tester.pumpAndSettle();
    expect(find.text('暂停自动记忆'), findsNothing);
    expect(find.text('在本机重命名'), findsOneWidget);
    await tester.tap(find.text('从此设备移除对话'));
    await tester.pumpAndSettle();
    expect(find.textContaining('远端会话记录将保留'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(scope.read(groupsProvider), hasLength(3));
  });

  testWidgets('archive search applies the filter before limiting matches',
      (tester) async {
    final scope = await open(tester);
    final storage = scope.read(databaseProvider);
    for (var i = 0; i < 32; i++) {
      await storage.insertMessage(
          ChatMessage(
            role: MessageRole.user,
            timestamp: DateTime(2026).add(Duration(seconds: i)),
            text: '记录 $i',
            status: MessageStatus.completed,
          ),
          i == 0 ? 2 : 1);
    }
    await select(tester, 2, '归档');
    await tester.tap(find.byKey(const ValueKey('drawer-archive-filter')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('drawer-search-button')));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byKey(const ValueKey('chat-drawer-search')), '记录');
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpAndSettle();
    expect(find.text('记录 0'), findsOneWidget);
    expect(find.text('记录 31'), findsNothing);
  });
  testWidgets(
      'startup and deletion skip archived chats and clean up local state',
      (tester) async {
    final scope = await open(tester);
    final placement = scope.read(chatListPlacementProvider.notifier);
    final controller = scope.read(chatControllerProvider);
    await placement.move(3, ChatPlacement.archived);
    await controller.loadCurrentGroup();
    await tester.pumpAndSettle();
    expect(scope.read(currentGroupProvider)?.id, 2);
    await scope.read(memoryPausedProvider(2).notifier).setPaused(true);
    await placement.move(2, ChatPlacement.pinned);
    await controller.deleteGroup(2);
    await tester.pumpAndSettle();
    expect(scope.read(currentGroupProvider)?.id, 1);
    expect(scope.read(memoryPausedProvider(2)), isFalse);
    expect(scope.read(chatListPlacementProvider), {3: ChatPlacement.archived});
    expect(await scope.read(databaseProvider).getGroupById(2), isNull);
    await placement.move(1, ChatPlacement.archived);
    await controller.loadCurrentGroup();
    await tester.pumpAndSettle();
    expect(scope.read(currentGroupProvider)?.id, isNull);
    expect(scope.read(groupsProvider), hasLength(2));
  });
}
