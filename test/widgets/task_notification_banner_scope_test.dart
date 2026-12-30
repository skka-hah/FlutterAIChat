import 'dart:async';

import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/pages/chat_page.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/providers/chat_reading_position_providers.dart';
import 'package:ai_chat/providers/task_notification_navigation_provider.dart';
import 'package:ai_chat/providers/task_notifications.dart';
import 'package:ai_chat/storage/web_chat_storage.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/task_notification_banner.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Previews extends TaskNotificationNavigation {
  _Previews(super.ref);

  final requested = <int>[];
  Completer<void>? holdFirst;

  @override
  Future<TaskNoticeSummary> loadSummary(InAppTaskNotice notice) async {
    requested.add(notice.groupId);
    if (notice.groupId == 1) await holdFirst?.future;
    return (notice: notice, title: '会话 ${notice.groupId}', subject: '已生成方案');
  }
}

void main() {
  late ProviderContainer scope;
  late _Previews previews;

  Future<void> mount(WidgetTester tester, {bool realChat = false}) async {
    SharedPreferences.setMockInitialValues({});
    final settings = await SharedPreferences.getInstance();
    final storage = WebChatStorage(settings);
    if (realChat) await storage.insertGroup(ChatGroup(title: '会话 1'));
    scope = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(storage),
        sharedPreferencesProvider.overrideWithValue(settings),
        taskNotificationNavigationProvider.overrideWith(_Previews.new),
      ],
    );
    previews = scope.read(taskNotificationNavigationProvider) as _Previews;
    final opacity = ValueNotifier<double>(1);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      opacity.dispose();
      scope.dispose();
    });
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: scope,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: realChat
              ? const ChatPage(title: '聊天')
              : Scaffold(
                  body: TaskNotificationBanner(controlsOpacity: opacity),
                ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  void select(int id) => scope.read(currentGroupProvider.notifier).state =
      ChatGroup(id: id, title: '会话 $id');

  void deliver(int id) {
    final notice = InAppTaskNotice(
      groupId: id,
      turnId: id,
      messageId: id,
      kind: InAppTaskNoticeKind.chatCompleted,
      createdAt: DateTime(2026, 12, 30, 10, id),
    );
    expect(
      scope.read(inAppTaskNoticesProvider.notifier).record(notice),
      isTrue,
    );
  }

  Iterable<int> unread() => scope
      .read(inAppTaskNoticesProvider)
      .where((entry) => !entry.isRead)
      .map((entry) => entry.groupId);

  testWidgets(
    'a long current answer stays unread without covering navigation',
    (tester) async {
      await mount(tester, realChat: true);
      select(1);
      final result = ChatMessage(
        id: 1,
        text: List.filled(42, '产品方案与平台选择').join('\n\n'),
        role: MessageRole.assistant,
        status: MessageStatus.completed,
        payloadJson: const {'agentTurnId': 1, 'isFinalAnswer': true},
      );
      scope.read(selectedMessagesNotifierProvider).setMessages([result]);
      await tester.pumpAndSettle();
      final scroll = scope.read(scrollControllerProvider);
      scroll.jumpTo(scroll.position.minScrollExtent);
      await tester.pumpAndSettle();
      final top = scroll.offset;
      final latest = find.byKey(const ValueKey('scroll-to-bottom-button'));
      expect(latest, findsOneWidget);

      scope.read(chatReadingPositionProvider).noteDeliveredResult(1, result);
      deliver(1);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('task-notification-banner')),
        findsNothing,
      );
      expect(previews.requested, isEmpty);
      expect(unread(), [1]);
      expect(scope.read(unreadConversationResultIdProvider(1)), 1);
      expect(scroll.offset, top);
      expect(latest.hitTestable(), findsOneWidget);
      await tester.tap(latest);
      await tester.pumpAndSettle();
      expect(scroll.position.extentAfter, lessThanOrEqualTo(56));
      expect(latest, findsNothing);
    },
  );

  testWidgets('switching clears shown and queued banners for visited chats', (
    tester,
  ) async {
    await mount(tester);
    select(9);
    deliver(1);
    deliver(2);
    deliver(3);
    await tester.pumpAndSettle();
    expect(find.text('会话 1'), findsOneWidget);
    select(2);
    await tester.pumpAndSettle();
    expect(find.text('会话 1'), findsOneWidget);
    select(1);
    await tester.pumpAndSettle();
    expect(find.text('会话 1'), findsNothing);
    expect(find.text('会话 2'), findsNothing);
    expect(find.text('会话 3'), findsOneWidget);
    expect(previews.requested, [1, 3]);
    expect(unread(), [3, 2, 1]);
  });

  testWidgets('a stale preview cannot block or replace the next conversation', (
    tester,
  ) async {
    await mount(tester);
    final gate = previews.holdFirst = Completer<void>();
    select(9);
    deliver(1);
    deliver(2);
    await tester.pump();
    expect(previews.requested, [1]);
    select(1);
    select(9);
    await tester.pumpAndSettle();
    expect(find.text('会话 2'), findsOneWidget);
    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('会话 1'), findsNothing);
    expect(find.text('会话 2'), findsOneWidget);
    expect(unread(), [2, 1]);
  });
}
