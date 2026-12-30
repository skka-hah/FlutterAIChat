import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/providers/chat_collection_providers.dart';
import 'package:ai_chat/providers/chat_dependency_providers.dart';
import 'package:ai_chat/providers/chat_reading_position_providers.dart';
import 'package:ai_chat/providers/task_notifications.dart';
import 'package:ai_chat/storage/web_chat_storage.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/task_notifications');
  late SharedPreferences preferences;
  late TaskNotifications notifications;
  late List<MethodCall> calls;
  var authorized = true;
  int? pending;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    preferences = await SharedPreferences.getInstance();
    notifications = TaskNotifications(preferences, channel: channel);
    calls = [];
    authorized = true;
    pending = null;
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel,
        (call) async {
      calls.add(call);
      if (call.method == 'authorize') return authorized;
      if (call.method == 'takeOpen') {
        final id = pending;
        pending = null;
        return id;
      }
      return null;
    });
    addTearDown(() {
      notifications.dispose();
      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    });
  });

  Future<void> report(ChatTurnStatus status,
          {AppLifecycleState state = AppLifecycleState.paused}) =>
      notifications.report(8, status, lifecycle: state);

  test('defaults off, denial does not enable, and foreground stays quiet',
      () async {
    await report(ChatTurnStatus.completed);
    expect(calls, isEmpty);
    authorized = false;
    expect(await notifications.enable(true), isFalse);
    await report(ChatTurnStatus.completed);
    expect(calls.map((call) => call.method), ['authorize']);
    authorized = true;
    expect(await notifications.enable(true), isTrue);
    await report(ChatTurnStatus.completed, state: AppLifecycleState.resumed);
    await report(ChatTurnStatus.awaitingToolConfirmation,
        state: AppLifecycleState.inactive);
    await report(ChatTurnStatus.cancelled);
    await report(ChatTurnStatus.failed);
    expect(calls.where((call) => call.method == 'show'), isEmpty);
  });

  test('only opaque session and checkpoint metadata cross the channel',
      () async {
    expect(await notifications.enable(true), isTrue);
    notifications.dispose();
    notifications = TaskNotifications(preferences, channel: channel);
    await report(ChatTurnStatus.completed);
    await report(ChatTurnStatus.awaitingUserInteraction,
        state: AppLifecycleState.hidden);
    await report(ChatTurnStatus.awaitingToolConfirmation);
    expect(
        calls
            .where((call) => call.method == 'show')
            .map((call) => call.arguments),
        [
          {'groupId': 8, 'kind': 'completed'},
          {'groupId': 8, 'kind': 'question'},
          {'groupId': 8, 'kind': 'confirmation'},
        ]);
    expect(await notifications.enable(false), isTrue);
    await report(ChatTurnStatus.completed);
    expect(calls.last.method, 'clear');
  });

  test('a tap after cold start is delivered once and only while opted in',
      () async {
    final opened = <int>[];
    await notifications.enable(true);
    pending = 3;
    await notifications.listenForTaps((id) async => opened.add(id));
    await notifications.listenForTaps((id) async => opened.add(id));
    expect(opened, [3]);
    await notifications.enable(false);
    pending = 8;
    await notifications.listenForTaps((id) async => opened.add(id));
    expect(opened, [3]);
  });

  group('in-app notices', () {
    ProviderContainer createContainer({WebChatStorage? storage}) {
      final container = ProviderContainer(overrides: [
        sharedPreferencesProvider.overrideWithValue(preferences),
        if (storage != null) databaseProvider.overrideWithValue(storage),
      ]);
      addTearDown(container.dispose);
      return container;
    }

    InAppTaskNotice receipt(int turnId,
            {int groupId = 8,
            int? messageId,
            InAppTaskNoticeKind kind = InAppTaskNoticeKind.chatCompleted}) =>
        InAppTaskNotice(
          groupId: groupId,
          turnId: turnId,
          kind: kind,
          createdAt: DateTime(2026, 12, 30, 12).add(Duration(minutes: turnId)),
          messageId: messageId,
        );

    test('collects distinct results and preserves per-notice read state',
        () async {
      final container = createContainer();
      container.read(currentGroupProvider.notifier).state =
          ChatGroup(id: 1, title: 'Foreground');
      final first = receipt(41, messageId: 10);
      final second = receipt(42,
          kind: InAppTaskNoticeKind.personalTaskCompleted, messageId: 11);
      final inbox = container.read(inAppTaskNoticesProvider.notifier);
      inbox.record(first);
      inbox.record(second);
      inbox.record(first);
      inbox.markResultRead(9, 10);
      expect(container.read(inAppTaskNoticesProvider).last.isRead, isFalse);
      inbox.markResultRead(8, 10);
      final current = container.read(inAppTaskNoticesProvider);
      expect(current.map((notice) => notice.messageId), [11, 10]);
      expect(current.map((notice) => notice.isRead), [false, true]);
      expect(calls, isEmpty);

      await Future<void>.delayed(Duration.zero);
      await preferences.reload();
      final restarted = createContainer();
      final stored = restarted.read(inAppTaskNoticesProvider);
      expect(stored.map((notice) => notice.key), [second.key, first.key]);
      expect(stored.map((notice) => notice.isRead), [false, true]);
      restarted.read(inAppTaskNoticesProvider.notifier).record(first);
      expect(restarted.read(inAppTaskNoticesProvider), hasLength(2));
    });

    test('suppresses a visible result and keeps one from a covered reader',
        () async {
      final container = createContainer();
      container.read(currentGroupProvider.notifier).state =
          ChatGroup(id: 8, title: 'Foreground');
      final inbox = container.read(inAppTaskNoticesProvider.notifier);
      inbox.record(receipt(1));
      expect(container.read(inAppTaskNoticesProvider), isEmpty);
      container.read(chatReaderForegroundProvider.notifier).state = false;
      inbox.record(receipt(1));
      inbox.record(receipt(2));
      expect(container.read(inAppTaskNoticesProvider).single.turnId, 2);
      await Future<void>.delayed(Duration.zero);
    });

    test('retires replaced or settled checkpoints while retaining results',
        () async {
      final store = WebChatStorage.inMemory();
      final group = await store.insertGroup(ChatGroup(title: 'Waiting'));
      final completedTurn = await store.insertTurn(ChatTurn(
        groupId: group,
        status: ChatTurnStatus.completed,
        userInput: 'Completed',
      ));
      final pendingTurn = await store.insertTurn(ChatTurn(
        groupId: group,
        status: ChatTurnStatus.awaitingUserInteraction,
        userInput: 'Waiting',
      ));
      final container = createContainer(storage: store);
      final inbox = container.read(inAppTaskNoticesProvider.notifier);
      final completed = receipt(completedTurn, groupId: group);
      final first = receipt(pendingTurn,
          groupId: group,
          kind: InAppTaskNoticeKind.awaitingAnswer,
          messageId: 101);
      final replacement = receipt(pendingTurn,
          groupId: group,
          kind: InAppTaskNoticeKind.awaitingAnswer,
          messageId: 102);
      inbox.record(completed);
      inbox.record(first);
      inbox.retainCurrentInteraction(group, replacement.key,
          throughTurnId: pendingTurn);
      inbox.record(replacement);
      expect(container.read(inAppTaskNoticesProvider).map((e) => e.key),
          [replacement.key, completed.key]);
      await inbox.reconcile();
      expect(
          container.read(inAppTaskNoticesProvider).single.key, completed.key);
      await Future<void>.delayed(Duration.zero);
    });

    test('bounds retained notices and remembers explicitly removed events',
        () async {
      final container = createContainer();
      final inbox = container.read(inAppTaskNoticesProvider.notifier);
      for (var i = 1; i <= 52; i++) {
        inbox.record(receipt(i));
      }
      expect(inbox.record(receipt(2, groupId: 9)), isFalse);
      final shown = container.read(inAppTaskNoticesProvider);
      expect(shown.map((notice) => notice.turnId),
          List<int>.generate(50, (index) => 52 - index));
      inbox.dismiss(shown.first);
      await Future<void>.delayed(Duration.zero);
      await preferences.reload();
      final restarted = createContainer();
      restarted.read(inAppTaskNoticesProvider.notifier).record(receipt(52));
      final restored = restarted.read(inAppTaskNoticesProvider);
      expect(restored, hasLength(49));
      expect(restored.first.turnId, 51);
    });
  });
}
