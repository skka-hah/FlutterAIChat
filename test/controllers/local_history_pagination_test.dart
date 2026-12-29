import 'dart:async';

import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/providers/chat_history_providers.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/providers/chat_reading_position_providers.dart';
import 'package:ai_chat/storage/local_chat_history.dart';
import 'package:ai_chat/storage/web_chat_storage.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum _Navigation { send, locate, latest }

/// Pause one read without changing selection, ordering or turn boundaries.
class _HistoryStorage extends WebChatStorage {
  _HistoryStorage(super.preferences);

  final started = Completer<void>();
  final resume = Completer<void>();
  bool delayNextRead = false;
  bool delayWindow = false;

  @override
  Future<HistoryWindow?> historyWindow(int groupId,
      {required int aroundMessageId, int limit = 20}) async {
    if (delayWindow) {
      started.complete();
      await resume.future;
    }
    return super
        .historyWindow(groupId, aroundMessageId: aroundMessageId, limit: limit);
  }

  @override
  Stream<Map<String, dynamic>> historyRows({
    int? groupId,
    ChatMessage? before,
  }) async* {
    if (delayNextRead) {
      delayNextRead = false;
      started.complete();
      await resume.future;
    }
    yield* super.historyRows(groupId: groupId, before: before);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _HistoryStorage storage;
  late ChatGroup group;
  late ProviderContainer scope;
  late ChatSessionCoordinator session;
  late List<int> ids;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    storage = _HistoryStorage(preferences);
    group = ChatGroup(title: 'History');
    group.id = await storage.insertGroup(group);
    scope = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(storage),
      sharedPreferencesProvider.overrideWithValue(preferences),
    ]);
    addTearDown(scope.dispose);
    session = scope.read(chatSessionCoordinatorProvider);
    ids = [];
  });

  Future<void> turns(int count, {int replies = 1}) async {
    for (var i = 0; i < count; i++) {
      for (var row = 0; row <= replies; row++) {
        ids.add(await storage.insertMessage(
          ChatMessage(
            text: 'row ${ids.length}',
            role: row == 0 ? MessageRole.user : MessageRole.assistant,
            timestamp: DateTime(2026).add(Duration(seconds: ids.length)),
            status: MessageStatus.completed,
          ),
          group.id!,
        ));
      }
    }
  }

  List<int?> visibleIds() =>
      scope.read(visibleMessagesProvider).map((m) => m.id).toList();

  for (final newer in [false, true]) {
    test(
        'loading a long turn ${newer ? 'after' : 'before'} a page keeps the adjoining turn',
        () async {
      await turns(10);
      await turns(1, replies: 99);
      await turns(10);
      await session.selectGroup(group);
      if (newer) {
        expect(
            await scope
                .read(chatHistoryLocatorProvider)
                .openMessage(group, ids.first),
            isTrue);
        scope.read(chatHistoryTargetProvider.notifier).state = null;
      }
      final original = visibleIds();
      final adjoining =
          newer ? original.sublist(original.length - 2) : original.take(2);
      final longTurn = ids.sublist(20, 120);
      expect(original, isNot(contains(longTurn.first)));
      await session.loadMoreMessages(newer: newer);
      final rows = visibleIds();
      expect(rows, containsAll(adjoining));
      expect(rows, containsAll(longTurn));
      expect(rows, ids.skip(ids.indexOf(rows.first!)).take(rows.length));
    });
  }

  test(
      'a search window reaching the latest answer follows subsequent live updates',
      () async {
    await turns(10);
    final hit = ids.last;
    await turns(1, replies: 24);
    await session.selectGroup(group);
    expect(visibleIds(), isNot(contains(hit)));
    expect(await scope.read(chatHistoryLocatorProvider).openMessage(group, hit),
        isTrue);
    expect(visibleIds(), contains(hit));
    expect(visibleIds().last, ids.last);
    final update = ChatMessage(
      text: 'live update',
      role: MessageRole.assistant,
      timestamp: DateTime(2027),
    );
    scope.read(selectedMessagesNotifierProvider).addMessage(update);
    expect(scope.read(visibleMessagesProvider).last.text, update.text);
    expect(scope.read(readingWindowProvider), isNull);
  });

  for (final nearby in [true, false]) {
    test(
        'returning to latest supersedes restoring a ${nearby ? 'nearby' : 'distant'} saved position',
        () async {
      await turns(30);
      await session.selectGroup(group);
      final position = scope.read(chatReadingPositionProvider);
      position.save(group.id!, nearby ? ids[50] : ids.first);
      storage.delayNextRead = nearby;
      storage.delayWindow = !nearby;
      final restoring = session.selectGroup(group);
      await storage.started.future;
      scope.read(scrollToLatestRequestProvider.notifier).state++;
      storage.resume.complete();
      await restoring;
      expect(scope.read(isInitializingProvider), isFalse);
      expect(position.get(group.id!), isNull);
      expect(visibleIds().last, ids.last);
      expect(scope.read(readingWindowProvider), isNull);
      expect(scope.read(chatHistoryTargetProvider), isNull);
    });
  }

  test('a background update leaves a detached reader and their paging intact',
      () async {
    await turns(50);
    await session.selectGroup(group);
    expect(
        await scope
            .read(chatHistoryLocatorProvider)
            .openMessage(group, ids[40]),
        isTrue);
    scope.read(chatHistoryTargetProvider.notifier).state = null;
    final original = visibleIds();
    storage.delayNextRead = true;
    final pending = session.loadMoreMessages();
    await storage.started.future;
    final update = ChatMessage(
      text: 'background result',
      role: MessageRole.assistant,
      timestamp: DateTime(2027),
    );
    scope.read(selectedMessagesNotifierProvider).addMessage(update);
    storage.resume.complete();
    await pending;
    expect(scope.read(messagesProvider).last.text, update.text);
    expect(visibleIds(), containsAll(original));
    expect(visibleIds().first, lessThan(original.first!));
    expect(scope.read(visibleMessagesProvider).last.id, original.last);
  });

  for (final action in _Navigation.values) {
    test('a delayed older page cannot displace ${action.name}', () async {
      await turns(50);
      await session.selectGroup(group);
      // Fill the live window. Another prepend would detach the reader.
      await session.loadMoreMessages();
      expect(scope.read(readingWindowProvider), isNull);
      final last = scope.read(visibleMessagesProvider).last;
      storage.delayNextRead = true;
      final pending = session.loadMoreMessages();
      await storage.started.future;
      final question = ChatMessage(
        text: 'new input',
        role: MessageRole.user,
        timestamp: DateTime(2027),
      );
      if (action == _Navigation.send) {
        scope.read(pendingPinnedUserMessageStableKeyProvider.notifier).state =
            'user-${question.timestamp.microsecondsSinceEpoch}';
        scope.read(selectedMessagesNotifierProvider).addMessage(question);
      } else if (action == _Navigation.latest) {
        scope.read(scrollToLatestRequestProvider.notifier).state++;
      } else {
        final opened = await scope
            .read(chatHistoryLocatorProvider)
            .openMessage(group, last.id!);
        expect(opened, isTrue);
        // The timeline has already consumed the jump when the I/O finishes.
        scope.read(chatHistoryTargetProvider.notifier).state = null;
      }
      storage.resume.complete();
      await pending;
      expect(scope.read(isLoadingMoreProvider), isFalse);
      expect(scope.read(visibleMessagesProvider).last.text,
          action == _Navigation.send ? question.text : last.text);
      expect(scope.read(readingWindowProvider), isNull);
    });
  }
}
