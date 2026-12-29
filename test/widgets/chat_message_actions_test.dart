import 'dart:async';

import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/providers/chat_reading_position_providers.dart';
import 'package:ai_chat/storage/web_chat_storage.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/chat_message_list.dart';
import 'package:ai_chat/widgets/confirm_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Storage extends WebChatStorage {
  _Storage(super.preferences);
  final deleted = <int>[];
  Completer<bool>? pending;
  bool fail = false;

  @override
  Future<bool> deletePlainQuestionAndAnswer({
    required int groupId,
    required int questionId,
    required int answerId,
    required bool Function() canDelete,
  }) async {
    if (fail) throw StateError('Write failed');
    if (pending != null && !await pending!.future) return false;
    if (!canDelete()) return false;
    deleted.addAll([questionId, answerId]);
    return true;
  }
}

ChatMessage _message(int id, {bool answer = false}) => ChatMessage(
      id: id,
      text: answer ? '回答 $id' : '问题 $id',
      timestamp: DateTime.utc(2026, 1, 1, 0, id),
      role: answer ? MessageRole.assistant : MessageRole.user,
      status: MessageStatus.completed,
    );

void main() {
  late _Storage storage;
  late ProviderContainer scope;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    storage = _Storage(preferences);
    scope = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(storage),
      sharedPreferencesProvider.overrideWithValue(preferences),
      hasMoreMessagesProvider.overrideWith((ref) => false),
    ]);
    addTearDown(scope.dispose);
    scope.read(currentGroupProvider.notifier).state =
        ChatGroup(id: 1, title: '测试');
    scope
        .read(selectedMessagesNotifierProvider)
        .setMessages([_message(1), _message(2, answer: true)]);
  });

  Future<void> mount(WidgetTester tester) async {
    await tester.pumpWidget(UncontrolledProviderScope(
        container: scope,
        child: MaterialApp(
            theme: AppTheme.light(),
            home: const Scaffold(body: ChatMessageList()))));
    await tester.pumpAndSettle();
  }

  Future<void> menu(WidgetTester tester) async {
    await tester.longPress(find.text('问题 1').first);
    await tester.pumpAndSettle();
  }

  Future<void> confirm(WidgetTester tester) async {
    await menu(tester);
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    expect(find.byType(ConfirmDialog), findsOneWidget);
    expect(find.textContaining('对应的回答'), findsOneWidget);
    expect(storage.deleted, isEmpty);
  }

  testWidgets(
      'removing a question explains both records and respects cancellation',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 568);
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await mount(tester);
    final delivered = scope
        .read(messagesProvider)
        .last
        .copyWith(payloadJson: const {'isFinalAnswer': true});
    scope.read(chatReaderForegroundProvider.notifier).state = false;
    scope.read(chatReadingPositionProvider).noteDeliveredResult(1, delivered);
    await confirm(tester);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(storage.deleted, isEmpty);
    expect(scope.read(unreadConversationResultIdProvider(1)), 2);
    await confirm(tester);
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    expect(storage.deleted, [1, 2]);
    expect(scope.read(messagesProvider), isEmpty);
    expect(scope.read(unreadConversationResultIdProvider(1)), isNull);
    expect(tester.takeException(), isNull);
  });
  for (final switchSession in [true, false]) {
    testWidgets(
        'confirmation never removes a changed pair (session switch $switchSession)',
        (tester) async {
      await mount(tester);
      await confirm(tester);
      if (switchSession) {
        scope.read(currentGroupProvider.notifier).state =
            ChatGroup(id: 2, title: '另一个对话');
      }
      scope.read(selectedMessagesNotifierProvider).setMessages([
        scope.read(messagesForGroupProvider(1)).first,
        _message(3, answer: true)
      ]);
      await tester.pump();
      await tester.tap(find.text('删除'));
      await tester.pumpAndSettle();
      expect(storage.deleted, isEmpty);
      expect(scope.read(messagesProvider), hasLength(2));
    });
  }
  testWidgets('external chat never offers a local record delete action',
      (tester) async {
    scope.read(currentGroupProvider.notifier).state =
        ChatGroup(id: 1, title: '外部', backendId: 'external');
    await mount(tester);
    await menu(tester);
    expect(find.text('复制'), findsOneWidget);
    expect(find.text('删除'), findsNothing);
  });

  testWidgets('a failed delete preserves both rows and can be retried',
      (tester) async {
    await mount(tester);
    storage.fail = true;
    await confirm(tester);
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    expect(scope.read(messagesProvider), hasLength(2));
    expect(find.text('未能删除这组问答，请重试'), findsOneWidget);
    storage.fail = false;
    storage.pending = Completer<bool>();
    await confirm(tester);
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    expect(scope.read(messagesProvider), hasLength(2));
    storage.pending!.complete(true);
    await tester.pumpAndSettle();
    expect(scope.read(messagesProvider), isEmpty);
  });

  test(
      'unrelated adjacent entries, tool calls and active replies are never pairs',
      () {
    final owner = scope.read(selectedMessagesNotifierProvider);
    final question = _message(1);
    for (final next in [
      _message(2),
      _message(2, answer: true)
        ..contentType = MessageContentType.toolInvocation,
      _message(2, answer: true)..status = MessageStatus.generating
    ]) {
      owner.setMessages([question, next]);
      expect(owner.removablePair(question), isNull);
    }
    expect(owner.removablePair(_message(3, answer: true)), isNull);
  });
}
