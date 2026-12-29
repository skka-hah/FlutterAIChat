import 'dart:async';

import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/llm/base_llm.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/storage/chat_storage.dart';
import 'package:ai_chat/storage/web_chat_storage.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  for (final web in [false, true]) {
    test(
        '${web ? 'Web' : 'SQLite'} renames only the requested local record and preserves recency',
        () async {
      final ChatStorage storage;
      if (web) {
        SharedPreferences.setMockInitialValues({});
        storage = WebChatStorage(await SharedPreferences.getInstance());
      } else {
        final helper = DatabaseHelper(
          databaseName: 'titles-${DateTime.now().microsecondsSinceEpoch}.db',
        );
        final db = await helper.database;
        addTearDown(() async {
          await db.close();
          await databaseFactory.deleteDatabase(db.path);
        });
        storage = helper;
      }
      final local = await storage.insertGroup(ChatGroup(
        title: '新对话 1',
        lastMessageAt: DateTime(2026, 2),
      ));
      final external = await storage.insertGroup(ChatGroup(
        title: '其他设备',
        backendId: 'external',
        backendSessionId: 'binding',
        lastMessageAt: DateTime(2026, 1),
      ));
      final container = ProviderContainer(overrides: [
        databaseProvider.overrideWithValue(storage),
      ]);
      addTearDown(container.dispose);
      final groups = await storage.getAllGroups();
      container.read(groupsProvider.notifier).setGroups(groups);
      container.read(currentGroupProvider.notifier).state = groups.first;
      final titles = container.read(chatGroupTitleControllerProvider);
      expect(await titles.renameGroup(0, '无效'), isFalse);
      expect(await titles.renameGroup(9999, '已删除'), isFalse);
      expect(await titles.renameGroup(local, '  \n '), isFalse);
      expect(await titles.renameGroup(external, '  旅行 🌎  '), isTrue);
      expect(container.read(currentGroupProvider), same(groups.first));
      expect(container.read(groupsProvider).last.title, '旅行 🌎');
      expect(await titles.renameGroup(local, '新对话 12'), isTrue);
      expect(container.read(currentGroupProvider)!.title, '新对话 12');
      expect(container.read(currentGroupProvider)!.isSummarized, isTrue);
      final saved = await storage.getAllGroups();
      expect(saved.map((group) => group.id), [local, external]);
      expect(saved.map((group) => group.lastMessageAt),
          groups.map((group) => group.lastMessageAt));
      expect(saved.last.toMap(),
          groups.last.copyWith(title: '旅行 🌎', isSummarized: true).toMap());
      expect(saved.first.toMap(), container.read(groupsProvider).first.toMap());
    });
  }

  testWidgets(
      'a late automatic title cannot replace an edit or change the active group',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final storage = WebChatStorage(await SharedPreferences.getInstance());
    final target = await storage.insertGroup(ChatGroup(title: '新对话 1'));
    final other = await storage.insertGroup(ChatGroup(title: '其他对话'));
    final llm = _DeferredTitle();
    final container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(storage),
      chatServiceProvider.overrideWithValue(ChatService(llm: llm)),
    ]);
    addTearDown(container.dispose);
    container
        .read(groupsProvider.notifier)
        .setGroups(await storage.getAllGroups());
    container.read(currentGroupProvider.notifier).state =
        await storage.getGroupById(target);
    container.read(selectedMessagesNotifierProvider).setMessages([
      for (var i = 0; i < 6; i++)
        ChatMessage(
            text: 'text-$i',
            role: MessageRole.user,
            status: MessageStatus.completed),
    ]);
    final summary = container.read(chatSummaryControllerProvider);
    summary.scheduleAutoSummary(groupId: target);
    await tester.pump(const Duration(seconds: 31));
    expect(llm.calls, 1);
    container.read(currentGroupProvider.notifier).state =
        await storage.getGroupById(other);
    final titles = container.read(chatGroupTitleControllerProvider);
    expect(await titles.renameGroup(target, '新对话 42'), isTrue);
    llm.response.complete('后台自动生成');
    await tester.pump();
    summary.scheduleAutoSummary(groupId: target);
    await tester.pump(const Duration(seconds: 31));
    expect(llm.calls, 1);
    expect((await storage.getGroupById(target))!.title, '新对话 42');
    expect(
        container.read(groupsProvider).firstWhere((g) => g.id == target).title,
        '新对话 42');
    expect(container.read(currentGroupProvider)!.id, other);
  });

  test('failed writes do not publish changes or block the next rename',
      () async {
    SharedPreferences.setMockInitialValues({});
    final storage = _FailOnceStorage(await SharedPreferences.getInstance());
    final target = await storage.insertGroup(ChatGroup(title: '原文'));
    final container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(storage),
    ]);
    addTearDown(container.dispose);
    container
        .read(groupsProvider.notifier)
        .setGroups(await storage.getAllGroups());
    final titles = container.read(chatGroupTitleControllerProvider);
    expect(await titles.renameGroup(target, '保存失败'), isFalse);
    expect(container.read(groupsProvider).single.title, '原文');
    expect(
        await Future.wait([
          titles.renameGroup(target, '一次'),
          titles.renameGroup(target, '二次')
        ]),
        [true, true]);
    expect(container.read(groupsProvider).single.title, '二次');
    expect((await storage.getGroupById(target))!.title, '二次');
  });
}

class _DeferredTitle extends Fake implements BaseLLM {
  final response = Completer<String>();
  int calls = 0;

  @override
  Future<String> summarizeConversation(List<ChatMessage> messages) {
    calls++;
    return response.future;
  }
}

class _FailOnceStorage extends WebChatStorage {
  _FailOnceStorage(super.preferences);
  bool fail = true;
  @override
  Future<void> updateGroupTitle(int groupId, String title,
      {bool isSummarized = true}) async {
    if (fail) {
      fail = false;
      throw StateError('write failed');
    }
    await super.updateGroupTitle(groupId, title, isSummarized: isSummarized);
  }
}
