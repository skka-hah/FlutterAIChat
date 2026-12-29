import 'dart:async';

import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/providers/chat_history_providers.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/providers/chat_reading_position_providers.dart';
import 'package:ai_chat/storage/web_chat_storage.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/chat_blocks/final_response_block.dart';
import 'package:ai_chat/widgets/chat_message_list.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Pause delivery after either directional cursor has read a complete page.
class _Storage extends WebChatStorage {
  _Storage(super.preferences);

  Completer<void>? hold;

  @override
  Future<List<Map<String, dynamic>>> historyAttachmentRows(Set<int> ids) async {
    await hold?.future;
    return super.historyAttachmentRows(ids);
  }
}

void main() {
  testWidgets(
      'a distant reading window stays anchored through both page trims and a live reply',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 780);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final storage = _Storage(preferences);
    final group = ChatGroup(title: 'History');
    group.id = await storage.insertGroup(group);
    final history = <ChatMessage>[];
    Future<ChatMessage> add(int turn, {bool question = false}) async {
      final message = ChatMessage(
        text: question
            ? 'Question $turn'
            : 'Answer $turn${'\n\nMore detail.' * (turn % 3)}',
        role: question ? MessageRole.user : MessageRole.assistant,
        status: MessageStatus.completed,
        timestamp: DateTime.utc(2026, 1, 1, 0, turn),
        payloadJson:
            question ? null : {'isFinalAnswer': true, 'agentTurnId': turn + 1},
      );
      message.id = await storage.insertMessage(message, group.id!);
      history.add(message);
      return message;
    }

    const pending = 110;
    for (var i = 0; i < pending; i++) {
      await add(i, question: true);
      await add(i);
    }
    await add(pending, question: true);

    final scope = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(preferences),
      databaseProvider.overrideWithValue(storage),
    ]);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      scope.dispose();
    });
    scope.read(groupsProvider.notifier).setGroups([group]);
    scope.read(chatBottomOverlayHeightProvider.notifier).state = 92;
    await tester.pumpWidget(UncontrolledProviderScope(
      container: scope,
      child: MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(body: ChatMessageList()),
      ),
    ));
    await scope.read(chatControllerProvider).selectGroup(group);
    await tester.pumpAndSettle();

    final scroll = scope.read(scrollControllerProvider);
    List<ChatMessage> visible() => scope.read(visibleMessagesProvider);
    final hit = history[2 * 55];
    expect(visible().map((m) => m.id), isNot(contains(hit.id)));
    expect(
        await scope
            .read(chatHistoryLocatorProvider)
            .openMessage(group, hit.id!),
        isTrue);
    await tester.pumpAndSettle();
    expect(
        tester.getTopLeft(find.text(hit.text)).dy, inInclusiveRange(56, 100));
    expect(scope.read(readingWindowProvider)?.hasNewer, isTrue);
    expect(scope.read(readingWindowProvider)?.hasOlder, isTrue);

    Future<void> page({required bool newer, bool deliver = false}) async {
      final before = visible();
      // Approach the edge in partial viewports so the sliver can measure
      // variable-height paragraphs before the final move triggers paging.
      for (var i = 0; i < 60; i++) {
        final remaining =
            newer ? scroll.position.extentAfter : scroll.position.extentBefore;
        if (remaining <= 250) break;
        final distance = (remaining - 165).clamp(0.0, 400.0).toDouble();
        scroll.jumpTo(scroll.offset + (newer ? distance : -distance));
        await tester.pump();
      }
      final gate = storage.hold = Completer<void>();
      scroll.jumpTo(newer ? scroll.position.maxScrollExtent - 36 : 36);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      expect(scope.read(isLoadingMoreProvider), isTrue);

      // These questions are a short distance inside the page, clear of the
      // header and bottom overlay. Sample the same row on both sides of I/O.
      final anchor = find.text(before[newer ? before.length - 2 : 2].text);
      final top = tester.getTopLeft(anchor).dy;
      expect(top, inInclusiveRange(56, 660));
      if (deliver) {
        final reply = await add(pending);
        scope.read(selectedMessagesNotifierProvider).addMessage(reply);
        await tester.pump(const Duration(milliseconds: 120));
        expect(scope.read(messagesProvider).last, same(reply));
        expect(visible().map((m) => m.id), before.map((m) => m.id));
        expect(tester.getTopLeft(anchor).dy, closeTo(top, 1));
      }

      storage.hold = null;
      gate.complete();
      await tester.idle();
      for (var i = 0; i < 3; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(tester.getTopLeft(anchor).dy, closeTo(top, 1),
            reason: 'newer=$newer, frame=$i, oldest=${before.first.id}');
      }
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(anchor).dy, closeTo(top, 1));
      final after = visible();
      final start = history.indexWhere((m) => m.id == after.first.id);
      expect(after.map((m) => m.id),
          history.skip(start).take(after.length).map((m) => m.id));
      expect(after.length, lessThanOrEqualTo(40));
      if (newer) {
        expect(after.last.id, greaterThan(before.last.id!));
      } else {
        expect(after.first.id, lessThan(before.first.id!));
      }
      expect(scope.read(chatReadingPositionProvider).get(group.id!), isNotNull);
    }

    final firstWindow = visible();
    for (var i = 0; i < 4; i++) {
      await page(newer: false, deliver: i == 3);
    }
    final oldestWindow = visible();
    expect(oldestWindow.last.id, lessThan(firstWindow.last.id!));
    for (var i = 0; i < 4; i++) {
      await page(newer: true);
    }
    expect(visible().first.id, greaterThan(oldestWindow.first.id!));
    expect(visible().last.id, lessThan(history.last.id!));
    expect(scope.read(readingWindowProvider), isNotNull);
    expect(scope.read(scrollToBottomButtonVisibleProvider), isTrue);

    scope.read(scrollToLatestRequestProvider.notifier).state++;
    await tester.pumpAndSettle();
    expect(scope.read(readingWindowProvider), isNull);
    expect(scope.read(chatReadingPositionProvider).get(group.id!), isNull);
    expect(visible().last, same(history.last));
    final reply = find.byWidgetPredicate(
        (w) => w is FinalResponseBlock && w.text == history.last.text);
    expect(tester.getRect(reply).bottom, inInclusiveRange(633, 688));
    expect(scroll.position.extentAfter, closeTo(0, 1));
  });
}
