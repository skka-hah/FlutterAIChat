import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/repositories/chat_event_repository.dart';
import 'package:ai_chat/storage/chat_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  test('appending events asks storage for sequence without reading history',
      () async {
    final storage = _AppendOnlyStorage();
    final repository = ChatEventRepository(storage);
    for (var i = 0; i < 3; i++) {
      await repository.appendTurnStatus(
          turnId: 19, groupId: 3, content: 'step $i');
    }
    expect(storage.sequences, [501, 502, 503]);
    expect(storage.historyReads, 0);
  });

  test('reasoning updates survive database reopen without changing other rows',
      () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    const name = 'runtime_reasoning_update_test.db';
    final storage = DatabaseHelper(databaseName: name);
    final group = await storage.insertGroup(ChatGroup(title: 'test'));
    final ids = <int>[];
    for (final answer in ['first', 'second']) {
      ids.add(await storage.insertMessage(
        ChatMessage(
          text: answer,
          role: MessageRole.assistant,
          status: MessageStatus.completed,
          reasoningContent: 'initial',
        ),
        group,
      ));
    }
    await storage.updateMessageReasoning(ids.first, 'updated');
    await (await storage.database).close();
    final reopened = DatabaseHelper(databaseName: name);
    addTearDown(() async {
      await reopened.deleteGroup(group);
      await (await reopened.database).close();
    });
    final messages = await reopened.getMessagesByGroup(group);
    expect({for (final m in messages) m.text: m.reasoningContent},
        {'first': 'updated', 'second': 'initial'});
  });
}

class _AppendOnlyStorage extends Fake implements ChatStorage {
  final sequences = <int>[];
  int historyReads = 0;

  @override
  Future<int> getNextEventSequence(int turnId) async {
    expect(turnId, 19);
    return 501 + sequences.length;
  }

  @override
  Future<int> insertEvent(ChatEvent event) async {
    sequences.add(event.sequence);
    return sequences.length;
  }

  @override
  Future<List<ChatEvent>> getEventsByTurn(int turnId) async {
    historyReads++;
    return [];
  }
}
