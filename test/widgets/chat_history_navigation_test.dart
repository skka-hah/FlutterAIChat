import 'package:ai_chat/bootstrap/app_bootstrap_state.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/pages/chat_page.dart';
import 'package:ai_chat/providers/chat_history_providers.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/providers/chat_reading_position_providers.dart';
import 'package:ai_chat/providers/task_notifications.dart';
import 'package:ai_chat/storage/web_chat_storage.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/chat_drawer.dart';
import 'package:ai_chat/widgets/chat_message_list.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('a result delivered during a drag stays unread', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final storage = WebChatStorage(prefs);
    final group = ChatGroup(title: 'Reading');
    final groupId = await storage.insertGroup(group);
    group.id = groupId;
    final container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(storage),
      sharedPreferencesProvider.overrideWithValue(prefs),
    ]);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
    });
    final start = DateTime(2026);
    for (var i = 0; i < 20; i++) {
      await storage.insertMessage(
        ChatMessage(
          text: 'Earlier request $i',
          role: MessageRole.user,
          timestamp: start.add(Duration(seconds: i)),
        ),
        groupId,
      );
    }
    container.read(groupsProvider.notifier).setGroups([group]);
    await container.read(chatControllerProvider).selectGroup(group);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(body: ChatMessageList()),
      ),
    ));
    await tester.pumpAndSettle();
    final reader = container.read(chatReadingPositionProvider);
    expect(reader.isFollowingLatest(groupId), isTrue);
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(CustomScrollView)),
    );
    await gesture.moveBy(const Offset(0, 180));
    await tester.pump();
    expect(reader.get(groupId), isNull);
    expect(container.read(scrollToBottomButtonVisibleProvider), isTrue);

    final answer = ChatMessage(
      text: 'Delivered while reading older messages',
      role: MessageRole.assistant,
      status: MessageStatus.completed,
      payloadJson: {'isFinalAnswer': true},
    );
    final answerId = await storage.insertMessage(answer, groupId);
    reader.noteDeliveredResult(groupId, answer.copyWith(id: answerId));
    final added = container.read(inAppTaskNoticesProvider.notifier).record(
          InAppTaskNotice(
            groupId: groupId,
            turnId: 1,
            kind: InAppTaskNoticeKind.chatCompleted,
            messageId: answerId,
            createdAt: answer.timestamp,
          ),
        );
    expect(added, isTrue);
    expect(
        container.read(unreadConversationResultIdProvider(groupId)), answerId);
    await gesture.up();
    await tester.pumpAndSettle();
  });

  testWidgets('search opens an old answer at its own row and restores reading',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final storage = WebChatStorage(prefs);
    final a = ChatGroup(title: 'Current');
    a.id = await storage.insertGroup(a);
    final b = ChatGroup(title: 'Research');
    b.id = await storage.insertGroup(b);
    const answer = 'Exact answer 2026';
    final time = DateTime(2026);
    Future<int> add(int i, String text, {bool question = false}) =>
        storage.insertMessage(
            ChatMessage(
              text: text,
              role: question ? MessageRole.user : MessageRole.assistant,
              status: MessageStatus.completed,
              timestamp: time.add(Duration(seconds: i)),
              payloadJson: question ? null : {'isFinalAnswer': true},
            ),
            b.id!);
    await add(0, 'Same timestamp question', question: true);
    final hit = await add(0, answer);
    for (var i = 1; i <= 16; i++) {
      await add(i, 'Next question $i', question: true);
      await add(i, 'More information $i');
    }
    final container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(storage),
      sharedPreferencesProvider.overrideWithValue(prefs),
    ]);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
    });
    container.read(groupsProvider.notifier).setGroups([a, b]);
    container.read(currentGroupProvider.notifier).state = a;
    final scaffold = GlobalKey<ScaffoldState>();
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
            key: scaffold,
            drawer: const ChatDrawer(),
            body: const ChatMessageList()),
      ),
    ));
    scaffold.currentState!.openDrawer();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('drawer-search-button')));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byKey(const ValueKey('chat-drawer-search')), 'exact');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();
    await tester.tap(find.byKey(ValueKey('history-hit-$hit')));
    await tester.pumpAndSettle();
    expect(container.read(currentGroupProvider)?.id, b.id);
    expect(container.read(chatHistoryTargetProvider), isNull);
    final page = container.read(visibleMessagesProvider);
    expect(page.map((m) => m.id), contains(hit));
    expect(page.length, lessThan(34));
    expect(container.read(readingWindowProvider)?.hasNewer, isTrue);
    expect(container.read(messagesProvider).last.text, 'More information 16');
    expect(container.read(chatReadingPositionProvider).get(b.id!), hit);
    expect(container.read(scrollControllerProvider).offset, greaterThan(0));
    final locator = container.read(chatHistoryLocatorProvider);
    expect(
        await locator.openMessage(
            ChatGroup(id: 100, title: 'Other', backendId: 'remote'), hit),
        isFalse);
    expect(container.read(currentGroupProvider)?.id, b.id);
    await container.read(chatControllerProvider).selectGroup(a);
    await tester.pumpAndSettle();
    await container.read(chatControllerProvider).selectGroup(b);
    await tester.pumpAndSettle();
    expect(container.read(visibleMessagesProvider).map((m) => m.id),
        page.map((m) => m.id));
    expect(container.read(chatReadingPositionProvider).get(b.id!), hit);
    final scroll = container.read(scrollControllerProvider);
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(container.read(readingWindowProvider), isNull);
    expect(container.read(visibleMessagesProvider).last.text,
        'More information 16');
    expect(container.read(chatReadingPositionProvider).get(b.id!), isNotNull);
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(container.read(chatReadingPositionProvider).get(b.id!), isNull);
    // Same-group jump from a distant, already rendered page.
    expect(await locator.openMessage(b, hit), isTrue);
    await tester.pumpAndSettle();
    expect(container.read(chatReadingPositionProvider).get(b.id!), hit);
    // A later selection wins over an outstanding search navigation.
    await container.read(chatControllerProvider).selectGroup(a);
    final pending = locator.openMessage(b, hit);
    await container.read(chatControllerProvider).selectGroup(a);
    expect(await pending, isFalse);
    await tester.pumpAndSettle();
    expect(container.read(currentGroupProvider)?.id, a.id);
    expect(container.read(chatHistoryTargetProvider), isNull);
  });

  testWidgets(
      'wide sidebar deduplicates top new-chat button and responds to search shortcut',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 800);
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final storage = WebChatStorage(prefs);
    final group = ChatGroup(title: '桌面会话');
    group.id = await storage.insertGroup(group);
    final container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(storage),
      sharedPreferencesProvider.overrideWithValue(prefs),
    ]);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
    });
    container
        .read(appBootstrapStateNotifierProvider.notifier)
        .update(const AppBootstrapState<Object?>.ready(null));
    container.read(groupsProvider.notifier).setGroups([group]);
    container.read(currentGroupProvider.notifier).state = group;
    container.read(isInitializingProvider.notifier).state = false;

    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: AppTheme.light().copyWith(platform: TargetPlatform.linux),
        home: const ChatPage(title: 'AI Chat'),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('drawer-new-chat')), findsOneWidget);
    expect(find.byKey(const ValueKey('header-new-chat-button')), findsNothing);
    expect(find.byKey(const ValueKey('chat-drawer-search')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('header-menu-button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('drawer-new-chat')), findsNothing);
    expect(find.byKey(const ValueKey('header-new-chat-button')), findsOneWidget);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('drawer-new-chat')), findsOneWidget);
    expect(find.byKey(const ValueKey('chat-drawer-search')), findsOneWidget);
    expect(find.byKey(const ValueKey('header-new-chat-button')), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
