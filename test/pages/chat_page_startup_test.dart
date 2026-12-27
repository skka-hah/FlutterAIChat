import 'dart:async';

import 'package:ai_chat/bootstrap/app_bootstrap_state.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/pages/chat_page.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/storage/web_chat_storage.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/chat_empty_state.dart';
import 'package:ai_chat/widgets/chat_message_list_skeleton.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Pause real startup at both asynchronous reads, without changing selection.
class _DelayedStorage extends WebChatStorage {
  _DelayedStorage(super.preferences);

  final catalog = Completer<void>();
  final history = Completer<void>();

  @override
  Future<List<ChatGroup>> getAllGroups() async {
    await catalog.future;
    return super.getAllGroups();
  }

  @override
  Stream<Map<String, dynamic>> historyRows({
    int? groupId,
    ChatMessage? before,
  }) async* {
    await history.future;
    yield* super.historyRows(groupId: groupId, before: before);
  }
}

void main() {
  late ProviderContainer scope;
  late _DelayedStorage storage;

  Future<void> open(WidgetTester tester, {bool withGroup = false}) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    storage = _DelayedStorage(preferences);
    if (withGroup) {
      final id = await storage.insertGroup(ChatGroup(title: 'Saved'));
      await storage.insertMessage(
          ChatMessage(
            role: MessageRole.user,
            text: 'Saved question',
            status: MessageStatus.completed,
          ),
          id);
    }
    scope = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(preferences),
      databaseProvider.overrideWithValue(storage),
    ]);
    scope.read(appBootstrapStateNotifierProvider.notifier).update(
          const AppBootstrapState<Object?>.booting(),
        );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      scope.dispose();
    });
    await tester.pumpWidget(UncontrolledProviderScope(
      container: scope,
      child: MaterialApp(
        theme: AppTheme.light(),
        home: const ChatPage(title: 'AI Chat'),
      ),
    ));
  }

  Future<void> ready(WidgetTester tester) async {
    scope.read(appBootstrapStateNotifierProvider.notifier).update(
          const AppBootstrapState<Object?>.ready(null),
        );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
  }

  testWidgets(
      'cold start never offers an empty draft before the saved question',
      (tester) async {
    await open(tester, withGroup: true);
    await ready(tester);
    expect(find.byType(ChatEmptyState), findsNothing);
    expect(find.byType(ChatMessageListSkeleton), findsOneWidget);

    storage.catalog.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(scope.read(currentGroupProvider)?.id, isNotNull);
    expect(find.byType(ChatEmptyState), findsNothing);
    expect(find.byType(ChatMessageListSkeleton), findsOneWidget);

    storage.history.complete();
    await tester.pumpAndSettle();
    expect(find.byType(ChatMessageListSkeleton), findsNothing);
    expect(find.byType(ChatEmptyState), findsNothing);
    expect(find.text('Saved question'), findsOneWidget);
  });

  testWidgets('an empty catalog finishes startup with an editable draft',
      (tester) async {
    await open(tester);
    await ready(tester);
    storage.catalog.complete();
    await tester.pumpAndSettle();
    expect(find.byType(ChatMessageListSkeleton), findsNothing);
    expect(find.byType(ChatEmptyState), findsOneWidget);
    expect(scope.read(isInitializingProvider), isFalse);
  });

  testWidgets('failed catalog read releases the loading state', (tester) async {
    await open(tester);
    await ready(tester);
    storage.catalog.completeError(StateError('catalog unavailable'));
    await tester.pumpAndSettle();
    expect(find.byType(ChatMessageListSkeleton), findsNothing);
    expect(scope.read(isInitializingProvider), isFalse);
  });

  testWidgets('failure to read a selected conversation ends the wait',
      (tester) async {
    await open(tester, withGroup: true);
    await ready(tester);
    storage.catalog.complete();
    await tester.pump();
    expect(scope.read(currentGroupProvider)?.id, isNotNull);
    storage.history.completeError(StateError('page unavailable'));
    await tester.pumpAndSettle();
    expect(find.byType(ChatMessageListSkeleton), findsNothing);
    expect(scope.read(isInitializingProvider), isFalse);
  });

  testWidgets('a late catalog cannot finish a newer selection prematurely',
      (tester) async {
    await open(tester, withGroup: true);
    await ready(tester);
    final selection = scope.read(chatControllerProvider).selectGroup(
          ChatGroup(id: 1, title: 'Saved'),
        );
    await tester.pump();
    storage.catalog.complete();
    await tester.pump();
    await tester.pump();
    expect(scope.read(isInitializingProvider), isTrue);
    expect(find.byType(ChatEmptyState), findsNothing);
    storage.history.complete();
    await selection;
    await tester.pumpAndSettle();
    expect(find.text('Saved question'), findsOneWidget);
  });

  testWidgets('a failed bootstrap stops the loading indicator', (tester) async {
    await open(tester);
    scope.read(appBootstrapStateNotifierProvider.notifier).update(
          const AppBootstrapState<Object?>.failed('private error'),
        );
    await tester.pump();
    expect(find.byType(ChatMessageListSkeleton), findsNothing);
    expect(find.byType(ChatEmptyState), findsNothing);
    expect(find.textContaining('初始化失败'), findsOneWidget);
    expect(find.textContaining('private error'), findsNothing);
  });
}
