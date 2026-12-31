import 'dart:async';

import 'package:ai_chat/constants/route_constant.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/pages/chat_page.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/providers/chat_reading_position_providers.dart';
import 'package:ai_chat/providers/task_notifications.dart';
import 'package:ai_chat/storage/web_chat_storage.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/chat_message_list.dart';
import 'package:ai_chat/widgets/task_notification_entry.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _oldRequest = '整理首批材料';
const _oldAnswer = '首批材料已核对';
const _newRequest = '整理补充材料';
const _newAnswer = '补充材料已核对';

void main() {
  testWidgets(
      'opening an older notice from settings reveals its exact answer and leaves the newer notice unread',
      (tester) async {
    final fixture = await _openFixture(tester);
    final scope = fixture.scope;
    final targetEvents = <ChatHistoryTarget>[];
    final subscription = scope.listen(chatHistoryTargetProvider, (_, target) {
      if (target != null) targetEvents.add(target);
    });
    addTearDown(subscription.close);

    await tester.tap(find.byTooltip('未读通知，2 条'));
    await tester.pumpAndSettle();
    final newerPreview = find.textContaining('个人任务 · $_newRequest');
    expect(newerPreview, findsOneWidget);
    expect(
      tester.getTopLeft(newerPreview).dy,
      lessThan(tester.getTopLeft(find.textContaining(_oldRequest)).dy),
    );
    expect(scope.read(currentGroupProvider)?.id, fixture.groupB);
    expect(
        scope.read(inAppTaskNoticesProvider).every((notice) => !notice.isRead),
        isTrue);

    await tester.tap(find.textContaining(_oldRequest));
    await tester.pumpAndSettle();

    expect(find.text('设置覆盖层'), findsNothing);
    expect(scope.read(currentGroupProvider)?.id, fixture.groupA);
    expect(find.text(_oldAnswer), findsOneWidget);
    expect(find.text(_newAnswer), findsNothing);
    expect(
      targetEvents
          .where((target) => target.ready)
          .map((target) => target.messageId),
      [fixture.older.messageId],
    );
    expect(scope.read(chatReadingPositionProvider).get(fixture.groupA),
        fixture.older.messageId);
    expect(scope.read(unreadConversationResultIdProvider(fixture.groupA)),
        fixture.newer.messageId);
    expect(
      scope.read(inAppTaskNoticesProvider).map((notice) => notice.messageId),
      [fixture.newer.messageId],
    );
    expect(find.byTooltip('未读通知，1 条'), findsOneWidget);

    await tester.tap(find.byTooltip('未读通知，1 条'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining(_newRequest));
    await tester.pumpAndSettle();
    expect(scope.read(inAppTaskNoticesProvider), isEmpty);
    expect(find.byTooltip(RegExp(r'^未读通知')), findsNothing);
  });

  testWidgets(
      'a result deleted while its notice is visible keeps settings and the current conversation',
      (tester) async {
    final fixture = await _openFixture(tester);
    final scope = fixture.scope;
    final visitedGroups = <int?>[];
    final subscription = scope.listen(currentGroupProvider, (_, group) {
      visitedGroups.add(group?.id);
    });
    addTearDown(subscription.close);

    await tester.tap(find.byTooltip('未读通知，2 条'));
    await tester.pumpAndSettle();
    expect(find.textContaining(_oldRequest), findsOneWidget);
    await fixture.storage.deleteMessage(fixture.older.messageId!);
    // The turn still exists; the exact destination disappeared after the
    // notification sheet opened.
    expect((await fixture.storage.getTurn(fixture.older.turnId))?.status,
        ChatTurnStatus.completed);

    await tester.tap(find.textContaining(_oldRequest));
    await tester.pumpAndSettle();

    expect(find.text('设置覆盖层'), findsOneWidget);
    expect(find.textContaining(_oldRequest), findsNothing);
    expect(find.text('这条通知暂时无法打开'), findsOneWidget);
    expect(scope.read(currentGroupProvider)?.id, fixture.groupB);
    expect(visitedGroups, isEmpty);
    expect(scope.read(chatHistoryTargetProvider), isNull);
    final remaining = scope.read(inAppTaskNoticesProvider).single;
    expect(remaining.key, fixture.newer.key);
    expect(remaining.isRead, isFalse);
  });

  testWidgets('a newer selection wins while a notification target is loading',
      (tester) async {
    final fixture = await _openFixture(tester, openSettings: false);
    final scope = fixture.scope;
    await tester.tap(find.byTooltip('未读通知，2 条'));
    await tester.pumpAndSettle();

    final delayedRead = fixture.storage.delayTurnRead(fixture.older.turnId);
    await tester.tap(find.textContaining(_oldRequest));
    await tester.pumpAndSettle();
    expect(delayedRead.started.isCompleted, isTrue);
    expect(find.textContaining(_oldRequest), findsNothing);
    expect(scope.read(currentGroupProvider)?.id, fixture.groupB);

    await tester.tap(find.text('选择第三个会话'));
    await tester.pumpAndSettle();
    expect(scope.read(currentGroupProvider)?.id, fixture.groupC);

    delayedRead.release.complete();
    await tester.pumpAndSettle();
    expect(scope.read(currentGroupProvider)?.id, fixture.groupC);
    expect(scope.read(chatHistoryTargetProvider), isNull);
    expect(find.text('这条通知暂时无法打开'), findsNothing);
    expect(
        scope.read(inAppTaskNoticesProvider).every((notice) => !notice.isRead),
        isTrue);
  });

  testWidgets('a settings route covering ChatPage leaves a new answer unread',
      (tester) async {
    _phoneSurface(tester);
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final storage = WebChatStorage(preferences);
    final group = ChatGroup(title: '正在跟读的会话');
    final groupId = await storage.insertGroup(group);
    group.id = groupId;
    final scope = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(storage),
      sharedPreferencesProvider.overrideWithValue(preferences),
    ]);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      scope.dispose();
    });
    scope.read(groupsProvider.notifier).setGroups([group]);
    scope.read(currentGroupProvider.notifier).state = group;
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(UncontrolledProviderScope(
      container: scope,
      child: MaterialApp(
        navigatorKey: navigator,
        theme: AppTheme.light(),
        home: const ChatPage(title: '聊天'),
      ),
    ));
    await tester.pumpAndSettle();
    final reader = scope.read(chatReadingPositionProvider);
    final unread = unreadConversationResultIdProvider(groupId);
    expect(reader.isFollowingLatest(groupId), isTrue);
    expect(scope.read(unread), isNull);

    unawaited(navigator.currentState!.push<void>(MaterialPageRoute(
      settings: const RouteSettings(name: RouteConstant.settingsPage),
      builder: (_) => const Scaffold(body: Text('设置覆盖层')),
    )));
    // The mounted route reports coverage immediately, before any new frame.
    expect(reader.isFollowingLatest(groupId), isFalse);
    await tester.pumpAndSettle();
    expect(find.text('设置覆盖层'), findsOneWidget);
    expect(scope.read(currentGroupProvider)?.id, groupId);

    final result = ChatMessage(
      text: '设置打开期间交付的回答',
      role: MessageRole.assistant,
      status: MessageStatus.completed,
      payloadJson: {'isFinalAnswer': true},
    );
    final id = await storage.insertMessage(result, groupId);
    reader.noteDeliveredResult(groupId, result.copyWith(id: id));
    expect(scope.read(unread), id);
    expect(find.text(result.text), findsNothing);
  });
}

Future<
    ({
      ProviderContainer scope,
      _NotificationStorage storage,
      int groupA,
      int groupB,
      int groupC,
      InAppTaskNotice older,
      InAppTaskNotice newer,
    })> _openFixture(WidgetTester tester, {bool openSettings = true}) async {
  _phoneSurface(tester);
  SharedPreferences.setMockInitialValues({});
  final preferences = await SharedPreferences.getInstance();
  final storage = _NotificationStorage(preferences);
  final conversationA = ChatGroup(title: '资料汇总');
  conversationA.id = await storage.insertGroup(conversationA);
  final conversationB = ChatGroup(title: '正在阅读的会话');
  conversationB.id = await storage.insertGroup(conversationB);
  final conversationC = ChatGroup(title: '新选中的会话');
  conversationC.id = await storage.insertGroup(conversationC);
  final date = DateTime(2026, 12, 30, 10);
  final groupA = conversationA.id!;
  final groupB = conversationB.id!;

  Future<InAppTaskNotice> completedAnswer({
    required String request,
    required String answer,
    required DateTime at,
    required InAppTaskNoticeKind kind,
  }) async {
    final turnId = await storage.insertTurn(ChatTurn(
      groupId: groupA,
      status: ChatTurnStatus.completed,
      userInput: request,
      createdAt: at,
      completedAt: at,
    ));
    final messageId = await storage.insertMessage(
      ChatMessage(
        text: answer,
        role: MessageRole.assistant,
        status: MessageStatus.completed,
        timestamp: at,
        payloadJson: {'agentTurnId': turnId, 'isFinalAnswer': true},
      ),
      groupA,
    );
    return InAppTaskNotice(
      groupId: groupA,
      turnId: turnId,
      kind: kind,
      messageId: messageId,
      createdAt: at,
    );
  }

  final older = await completedAnswer(
    request: _oldRequest,
    answer: _oldAnswer,
    at: date,
    kind: InAppTaskNoticeKind.chatCompleted,
  );
  for (var i = 1; i <= 32; i++) {
    await storage.insertMessage(
      ChatMessage(
        text: '中间消息 $i',
        role: MessageRole.user,
        status: MessageStatus.completed,
        timestamp: date.add(Duration(minutes: i)),
      ),
      groupA,
    );
  }
  final newer = await completedAnswer(
    request: _newRequest,
    answer: _newAnswer,
    at: date.add(const Duration(hours: 1)),
    kind: InAppTaskNoticeKind.personalTaskCompleted,
  );

  final scope = ProviderContainer(overrides: [
    databaseProvider.overrideWithValue(storage),
    sharedPreferencesProvider.overrideWithValue(preferences),
  ]);
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    scope.dispose();
  });
  scope
      .read(groupsProvider.notifier)
      .setGroups([conversationA, conversationB, conversationC]);
  scope.read(currentGroupProvider.notifier).state = conversationB;
  final window = await storage.historyWindow(
    groupA,
    aroundMessageId: newer.messageId!,
    limit: 1,
  );
  final liveResult =
      window!.messages.singleWhere((row) => row.id == newer.messageId);
  scope
      .read(chatReadingPositionProvider)
      .noteDeliveredResult(groupA, liveResult);
  scope.read(inAppTaskNoticesProvider.notifier)
    ..record(older)
    ..record(newer);
  await tester.pumpWidget(UncontrolledProviderScope(
    container: scope,
    child: MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        appBar: AppBar(actions: [
          if (!openSettings)
            TextButton(
              onPressed: () =>
                  scope.read(chatControllerProvider).selectGroup(conversationC),
              child: const Text('选择第三个会话'),
            ),
          Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.of(context).push<void>(
                MaterialPageRoute(
                  settings:
                      const RouteSettings(name: RouteConstant.settingsPage),
                  builder: (_) => Scaffold(
                    appBar: AppBar(
                      title: const Text('设置覆盖层'),
                      actions: const [TaskNotificationEntry()],
                    ),
                  ),
                ),
              ),
              child: const Text('打开设置'),
            ),
          ),
          const TaskNotificationEntry(),
        ]),
        body: const ChatMessageList(),
      ),
    ),
  ));
  await tester.pumpAndSettle();
  if (openSettings) {
    await tester.tap(find.text('打开设置'));
    await tester.pumpAndSettle();
  }

  return (
    scope: scope,
    storage: storage,
    groupA: groupA,
    groupB: groupB,
    groupC: conversationC.id!,
    older: older,
    newer: newer,
  );
}

class _NotificationStorage extends WebChatStorage {
  _NotificationStorage(super.preferences);

  ({int turnId, Completer<void> started, Completer<void> release})? _nextRead;

  ({Completer<void> started, Completer<void> release}) delayTurnRead(
      int turnId) {
    final started = Completer<void>();
    final release = Completer<void>();
    _nextRead = (turnId: turnId, started: started, release: release);
    return (started: started, release: release);
  }

  @override
  Future<ChatTurn?> getTurn(int turnId) async {
    final pending = _nextRead;
    if (pending != null && pending.turnId == turnId) {
      _nextRead = null;
      pending.started.complete();
      await pending.release.future;
    }
    return super.getTurn(turnId);
  }
}

void _phoneSurface(WidgetTester tester) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 844);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
}
