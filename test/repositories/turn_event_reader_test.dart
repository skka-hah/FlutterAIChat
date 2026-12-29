import 'dart:convert';

import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/repositories/chat_event_repository.dart';
import 'package:ai_chat/storage/chat_storage.dart';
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

  for (final web in [false, true]) {
    group(web ? 'Web turn events' : 'SQLite turn events', () {
      late ChatStorage storage;
      late ChatEventRepository repository;
      late int groupId;

      setUp(() async {
        if (web) {
          SharedPreferences.setMockInitialValues({});
          storage = WebChatStorage(await SharedPreferences.getInstance());
        } else {
          final helper = DatabaseHelper(
            databaseName:
                'turn-reader-${DateTime.now().microsecondsSinceEpoch}.db',
          );
          final db = await helper.database;
          addTearDown(() async {
            await db.close();
            await databaseFactory.deleteDatabase(db.path);
          });
          storage = helper;
        }
        repository = ChatEventRepository(storage);
        groupId = await storage.insertGroup(ChatGroup(title: 'A'));
      });

      Future<int> turn(int group) => storage.insertTurn(ChatTurn(
            groupId: group,
            status: ChatTurnStatus.completed,
            userInput: 'Question',
          ));

      Future<int> append(int group, int turn, int sequence, {int day = 2}) =>
          storage.insertEvent(ChatEvent(
            groupId: group,
            turnId: turn,
            sequence: sequence,
            createdAt: DateTime(2025, 1, day),
            eventType: ChatEventType.userMessage,
            payloadJson: {'turn': turn},
          ));

      test('scopes turns by group and preserves group order across batches',
          () async {
        final other = await storage.insertGroup(ChatGroup(title: 'B'));
        final a = await turn(groupId);
        final b = await turn(groupId);
        final c = await turn(groupId);
        final foreign = await turn(other);
        final a2 = await append(groupId, a, 2);
        final c2 = await append(groupId, c, 2);
        final a1 = await append(groupId, a, 1);
        final c1 = await append(groupId, c, 1, day: 1);
        await append(groupId, b, 1);
        await append(other, foreign, 1);

        expect(await repository.listEventsForTurns(groupId, {}), isEmpty);
        expect(
            await repository.listEventsForTurns(groupId, {foreign}), isEmpty);
        final expected = [c1, a1, a2, c2];
        final groupEvents = await repository.listEventsByGroup(groupId);
        expect(
            groupEvents.where((e) => e.turnId != b).map((e) => e.id), expected);
        for (final ids in [
          {a, c, foreign},
          {a, for (var i = 100; i <= 1200; i++) i, c, foreign},
        ]) {
          final selected = await repository.listEventsForTurns(groupId, ids);
          expect(selected.map((e) => e.id), expected);
          expect(selected.map((e) => e.payloadJson!['turn']), [c, a, a, c]);
        }
      });

      test('an unrelated malformed event payload is never decoded', () async {
        final omitted = await turn(groupId);
        final selected = await turn(groupId);
        final corrupt = await append(groupId, omitted, 1);
        final expected = await append(groupId, selected, 1);
        if (web) {
          final prefs = await SharedPreferences.getInstance();
          const key = 'web.chat_events';
          final entries = jsonDecode(prefs.getString(key)!) as List;
          entries.singleWhere((row) => row['id'] == corrupt)['payload_json'] =
              '{';
          await prefs.setString(key, jsonEncode(entries));
        } else {
          final db = await (storage as DatabaseHelper).database;
          await db.update('chat_events', {'payload_json': '{'},
              where: 'id = ?', whereArgs: [corrupt]);
        }
        expect(
            (await repository.listEventsForTurns(groupId, {selected}))
                .single
                .id,
            expected);
        await expectLater(repository.listEventsForTurns(groupId, {omitted}),
            throwsFormatException);
      });
    });
  }

  test('fallback uses repository override once and skips empty work', () async {
    final repository = _HistoryRepository();
    expect(await repository.listEventsForTurns(1, {}), isEmpty);
    expect(repository.calls, 0);
    final events = await repository.listEventsForTurns(1, {3, 1});
    expect(events.map((e) => e.turnId), [1, 3]);
    expect(repository.calls, 1);
  });
}

class _HistoryRepository extends ChatEventRepository {
  _HistoryRepository() : super(_UnusedStorage());
  int calls = 0;

  @override
  Future<List<ChatEvent>> listEventsByGroup(int groupId) async {
    calls++;
    return [
      for (var i = 1; i <= 3; i++)
        ChatEvent(
            groupId: groupId,
            turnId: i,
            sequence: 1,
            eventType: ChatEventType.finalAnswer),
    ];
  }
}

class _UnusedStorage implements ChatStorage {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('unexpected storage call');
}
