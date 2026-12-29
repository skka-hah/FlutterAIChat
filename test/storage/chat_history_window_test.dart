import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/storage/local_chat_history.dart';
import 'package:ai_chat/storage/web_chat_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test('fresh and pre-index SQLite stores allow indexed timeline reads',
      () async {
    final name = 'window-index-${DateTime.now().microsecondsSinceEpoch}.db';
    final fresh = DatabaseHelper(databaseName: name);
    final db = await fresh.database;
    addTearDown(() async {
      if (db.isOpen) await db.close();
      await databaseFactory.deleteDatabase(db.path);
    });

    Future<String?> seekIndex(Database raw) async {
      for (final index in await raw.rawQuery('PRAGMA index_list(messages)')) {
        final columns = await raw.rawQuery(
          'SELECT name FROM pragma_index_info(?) ORDER BY seqno',
          [index['name']],
        );
        if (columns.map((row) => row['name']).join(',') ==
            'group_id,timestamp,id') {
          return index['name'] as String;
        }
      }
      return null;
    }

    final index = await seekIndex(db);
    expect(index, isNotNull);
    final group = await fresh.insertGroup(ChatGroup(title: 'Reopen'));
    final id = await fresh.insertMessage(
      ChatMessage(role: MessageRole.user, text: 'preserved'),
      group,
    );
    final version = await db.getVersion();
    await db.execute('DROP INDEX "$index"');
    expect(await seekIndex(db), isNull);
    await db.close();

    final reopened = DatabaseHelper(databaseName: name);
    final existing = await reopened.database;
    addTearDown(existing.close);
    expect(await existing.getVersion(), version);
    expect(await seekIndex(existing), isNotNull);
    final result = await reopened.historyWindow(group, aroundMessageId: id);
    expect(result!.messages.single.text, 'preserved');
    expect(result.hasOlder || result.hasNewer, isFalse);
  });

  for (final web in [false, true]) {
    group(web ? 'Web history windows' : 'SQLite history windows', () {
      late LocalChatHistory store;
      late int owner;
      final time = DateTime(2026);

      setUp(() async {
        if (web) {
          SharedPreferences.setMockInitialValues({});
          store = WebChatStorage(await SharedPreferences.getInstance());
        } else {
          final db = DatabaseHelper(
            databaseName: 'window-${DateTime.now().microsecondsSinceEpoch}.db',
          );
          final raw = await db.database;
          addTearDown(() async {
            await raw.close();
            await databaseFactory.deleteDatabase(raw.path);
          });
          store = db;
        }
        owner = await store.insertGroup(ChatGroup(title: 'History'));
      });

      Future<int> add(String text,
              {bool user = false,
              DateTime? timestamp,
              int? groupId,
              Map<String, dynamic>? reference,
              Map<String, dynamic>? payload}) =>
          store.insertMessage(
            ChatMessage(
              text: text,
              role: user ? MessageRole.user : MessageRole.assistant,
              timestamp: timestamp ?? time,
              status: MessageStatus.completed,
              payloadJson: payload,
              referenceJson: reference,
            ),
            groupId ?? owner,
          );

      test(
          'an accepted follow-up stays in the turn when loading the latest page',
          () async {
        await add('previous question', user: true);
        await add('previous answer');
        final first = await add('current question', user: true);
        final partial = await add('work in progress');
        final update =
            await add('change the format', user: true, payload: const {
          'agentTurnId': 42,
          'dispatchMode': 'steer',
        });
        final answer = await add('updated response');
        final page = await store.historyPage(owner, limit: 1);
        expect(
            page.messages.map((m) => m.id), [first, partial, update, answer]);
        expect(page.hasMore, isTrue);

        final queued = await add('another task',
            user: true, payload: const {'dispatchMode': 'queue'});
        final next = await add('another answer');
        for (final target in [first, partial, update, answer]) {
          final window = await store.historyWindow(owner,
              aroundMessageId: target, limit: 1);
          expect(window!.messages.map((m) => m.id),
              [first, partial, update, answer]);
          expect(window.hasOlder && window.hasNewer, isTrue);
          final newer = await store.newerHistoryPage(owner,
              after: window.messages.last, limit: 1);
          expect(newer.messages.map((m) => m.id), [queued, next]);
          expect(newer.hasMore, isFalse);
        }
      });

      test(
          'a distant hit reads neighboring turns and both directions without gaps at equal timestamps',
          () async {
        final ids = <int>[];
        for (var i = 0; i < 60; i++) {
          ids.add(await add('question $i', user: true));
          ids.add(await add('answer $i'));
        }
        final window = await store.historyWindow(owner,
            aroundMessageId: ids[24], limit: 5);
        expect(window!.messages.map((m) => m.id), ids.sublist(22, 28));
        expect(window.hasOlder && window.hasNewer, isTrue);

        final all = [...window.messages];
        var older = window.hasOlder;
        while (older) {
          final page =
              await store.historyPage(owner, before: all.first, limit: 7);
          expect(page.messages, isNotEmpty);
          expect(page.messages.first.isUser, isTrue);
          expect(page.messages.last.id, lessThan(all.first.id!));
          all.insertAll(0, page.messages);
          older = page.hasMore;
        }
        var newer = window.hasNewer;
        while (newer) {
          final page =
              await store.newerHistoryPage(owner, after: all.last, limit: 7);
          expect(page.messages, isNotEmpty);
          expect(page.messages.first.isUser, isTrue);
          expect(page.messages.first.id, greaterThan(all.last.id!));
          all.addAll(page.messages);
          newer = page.hasMore;
        }
        expect(all.map((m) => m.id), ids);
        expect((await store.historyPage(owner, before: all.first)).messages,
            isEmpty);
        expect((await store.newerHistoryPage(owner, after: all.last)).messages,
            isEmpty);
      });

      test('the first and last windows fill available space in timestamp order',
          () async {
        final latest = time.add(const Duration(minutes: 1));
        final last = await add('latest', user: true, timestamp: latest);
        final end = await add('end', timestamp: latest);
        final first = await add('first', user: true);
        final begin = await add('begin');
        final middle = await add('middle', user: true);
        final reply = await add('reply');
        final startView =
            await store.historyWindow(owner, aroundMessageId: first, limit: 4);
        expect(startView!.messages.map((m) => m.id),
            [first, begin, middle, reply]);
        expect(startView.hasOlder, isFalse);
        expect(startView.hasNewer, isTrue);
        final lastView =
            await store.historyWindow(owner, aroundMessageId: end, limit: 4);
        expect(lastView!.messages.map((m) => m.id), [middle, reply, last, end]);
        expect(lastView.hasOlder, isTrue);
        expect(lastView.hasNewer, isFalse);
      });

      test(
          'missing and foreign targets stay isolated and deleted cursors remain usable',
          () async {
        expect(await store.historyWindow(owner, aroundMessageId: -1), isNull);
        final other = await store.insertGroup(ChatGroup(title: 'Other'));
        final foreign = await add('private', groupId: other, user: true);
        expect(
            await store.historyWindow(owner, aroundMessageId: foreign), isNull);
        final before = await add('before', user: true);
        final target = await add('target', user: true);
        await add('outside', groupId: other);
        final after = await add('after', user: true);
        final window =
            await store.historyWindow(owner, aroundMessageId: target, limit: 1);
        final cursor = window!.messages.single;
        await store.deleteMessage(target);
        expect(
            await store.historyWindow(owner, aroundMessageId: target), isNull);
        final older = await store.historyPage(owner, before: cursor);
        expect(older.messages.single.id, before);
        final newer = await store.newerHistoryPage(owner, after: cursor);
        expect(newer.messages.single.id, after);
        expect((await store.historyPage(owner, limit: 1)).messages.single.id,
            after);
      });

      test('attachments and references survive window and adjacent reads',
          () async {
        final ids = <int>[];
        for (final label in ['first', 'middle', 'last']) {
          final id = await add(label, user: true, reference: {'quote': label});
          ids.add(id);
          await store.insertMessageAttachments(id, [
            ChatAttachment.image(
                localId: label,
                fileName: '$label.png',
                mimeType: 'image/png',
                status: ChatAttachmentStatus.ready),
          ]);
          await add('answer');
        }
        final window =
            await store.historyWindow(owner, aroundMessageId: ids[1], limit: 1);
        final older = await store.historyPage(owner,
            before: window!.messages.first, limit: 1);
        final newer = await store.newerHistoryPage(owner,
            after: window.messages.last, limit: 1);
        final pages = [older.messages, window.messages, newer.messages];
        expect(pages.map((p) => p.first.id), ids);
        for (final pair in pages) {
          expect(pair.first.attachments.single.localId, pair.first.text);
          expect(pair.first.referenceJson?['quote'], pair.first.text);
          expect(pair.first.referenceJson?['attachments'], hasLength(1));
          expect(pair.last.attachments, isEmpty);
        }
      });
    });
  }
}
