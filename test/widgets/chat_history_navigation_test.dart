import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/providers/chat_history_providers.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/providers/chat_reading_position_providers.dart';
import 'package:ai_chat/storage/web_chat_storage.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/chat_drawer.dart';
import 'package:ai_chat/widgets/chat_message_list.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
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
}
