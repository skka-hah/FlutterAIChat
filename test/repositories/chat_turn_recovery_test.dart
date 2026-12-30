import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/models/agent/chat_turn_step.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/repositories/chat_event_repository.dart';
import 'package:ai_chat/repositories/chat_turn_repository.dart';
import 'package:ai_chat/storage/local_chat_history.dart';
import 'package:ai_chat/storage/web_chat_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _FailingPreferences extends Fake implements SharedPreferences {
  _FailingPreferences(this.delegate);

  final SharedPreferences delegate;
  bool rejectTurnWrite = false;

  @override
  String? getString(String key) => delegate.getString(key);

  @override
  Future<bool> setString(String key, String value) {
    if (rejectTurnWrite && key == 'web.chat_turns') return Future.value(false);
    return delegate.setString(key, value);
  }

  @override
  Future<void> reload() => delegate.reload();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  for (final web in [false, true]) {
    group(web ? 'Web turn recovery' : 'SQLite turn recovery', () {
      late LocalChatHistory store;
      late ChatTurnRepository turns;
      late int owner;
      late _FailingPreferences preferences;
      final timestamp = DateTime(2026, 12, 29);

      setUp(() async {
        SharedPreferences.setMockInitialValues({});
        if (web) {
          preferences =
              _FailingPreferences(await SharedPreferences.getInstance());
          store = WebChatStorage(preferences);
        } else {
          final helper = DatabaseHelper(
              databaseName:
                  'recovery-${DateTime.now().microsecondsSinceEpoch}.db');
          final db = await helper.database;
          addTearDown(() async {
            await db.close();
            await databaseFactory.deleteDatabase(db.path);
          });
          store = helper;
        }
        turns = ChatTurnRepository(store);
        owner = await store.insertGroup(ChatGroup(title: 'A'));
      });

      for (final kind in ['answer', 'failure', 'delivery']) {
        test('startup restores the durable terminal $kind without replay',
            () async {
          final turnId = await store.insertTurn(ChatTurn(
            groupId: owner,
            status: ChatTurnStatus.running,
            userInput: 'Input before recovery',
          ));
          final body = kind == 'delivery' ? '' : 'Persisted terminal $kind';
          await store.insertEvent(ChatEvent(
            turnId: turnId,
            groupId: owner,
            sequence: 1,
            eventType: ChatEventType.finalAnswer,
            role: MessageRole.assistant,
            content: body,
            payloadJson: {
              'logicalId': 'final:$turnId',
              if (kind == 'failure') 'messageStatus': 'failed',
              if (kind == 'delivery') 'deliveryOnly': true,
            },
            createdAt: timestamp,
          ));
          expect(await store.getGroupMessageCount(owner), 0);
          expect(await turns.interruptAbandonedTurns(), isEmpty);
          final restored = (await turns.getTurn(turnId))!;
          final messages = await store.getMessagesByGroup(owner);

          if (kind == 'delivery') {
            expect(messages, isEmpty);
            expect(restored.status, ChatTurnStatus.completed);
            expect(restored.stopReason, 'visible_deliveries_ready');
          } else {
            final answer = messages.single;
            expect(answer.text, body);
            expect(answer.timestamp, timestamp);
            expect(answer.payloadJson, {
              'agentTurnId': turnId,
              'isFinalAnswer': true,
              'logicalId': 'final:$turnId',
            });
            expect(
                answer.status,
                kind == 'failure'
                    ? MessageStatus.failed
                    : MessageStatus.completed);
            expect(
                restored.status,
                kind == 'failure'
                    ? ChatTurnStatus.failed
                    : ChatTurnStatus.completed);
            expect(
                kind == 'failure'
                    ? restored.errorMessage
                    : restored.finalResponseText,
                body);
          }

          // A second exit can occur after the projection is written but before
          // updating the turn state. A new repository must capture the same row.
          if (kind == 'answer') {
            for (var i = 0; i < 20; i++) {
              await store.insertMessage(
                ChatMessage(
                  role: MessageRole.user,
                  text: 'later message $i',
                  timestamp: timestamp.add(Duration(seconds: i + 1)),
                ),
                owner,
              );
            }
            expect((await store.getMessagesByGroup(owner)).map((row) => row.id),
                isNot(contains(messages.single.id)));
          }
          await store
              .updateTurn(restored.copyWith(status: ChatTurnStatus.running));
          expect(await ChatTurnRepository(store).interruptAbandonedTurns(),
              isEmpty);
          expect(
              (await store.interactionMessagesSince(owner, timestamp))
                  .where((row) => row.isAssistant)
                  .map((row) => row.id),
              messages.map((row) => row.id));
          final ledger = (await store.getEventsByTurn(turnId)).single;
          expect(ledger.eventType, ChatEventType.finalAnswer);
          expect(ledger.content, body);
        });
      }

      test('startup after a compaction commit recovers inputs into a draft',
          () async {
        const input = 'Summarize the notes';
        const amendment = 'Keep the source links';
        final parent = await store.insertTurn(ChatTurn(
          groupId: owner,
          status: ChatTurnStatus.running,
          userInput: input,
          iterationCount: 3,
          toolCallCount: 2,
        ));
        final ledger = ChatEventRepository(store);
        await ledger.appendUserMessage(
          turnId: parent,
          groupId: owner,
          kind: ChatEventUserMessageKind.start,
          content: input,
        );
        await ledger.appendUserMessage(
          turnId: parent,
          groupId: owner,
          kind: ChatEventUserMessageKind.followUp,
          content: amendment,
        );
        await store.insertTurnStep(ChatTurnStep(
          turnId: parent,
          stepIndex: 1,
          toolName: 'Read',
          toolArgsJson: {},
          status: ChatTurnStepStatus.completed,
          resultJson: {'content': 'internal tool response'},
        ));
        final continuation = ChatTurn(
          groupId: owner,
          status: ChatTurnStatus.running,
          userInput: input,
          iterationCount: 3,
          toolCallCount: 2,
          providerStateJson: {
            'runtime_context': {
              'compacted_user_updates': {'turnId': parent, 'entries': []},
            },
          },
        );
        if (web) {
          preferences.rejectTurnWrite = true;
          await expectLater(
            turns.createCompactionContinuation(parent, continuation),
            throwsStateError,
          );
          expect((await store.getTurnsByGroup(owner)).single.status,
              ChatTurnStatus.running);
          preferences.rejectTurnWrite = false;
        }
        final child = await turns.createCompactionContinuation(
          parent,
          continuation,
        );
        expect((await turns.getTurn(parent))?.stopReason,
            ChatTurn.compactionContinuationReason);
        final childTurn = (await turns.getTurn(child))!;
        expect(childTurn.iterationCount, 3);
        expect(childTurn.toolCallCount, 2);
        expect(
            await store.getLatestSessionContextSnapshotByGroup(owner), isNull);
        expect(await ledger.listEventsByTurn(child), isEmpty);

        final restored = ChatTurnRepository(store);
        expect(await restored.interruptAbandonedTurns(), isEmpty);
        final message = (await store.getMessagesByGroup(owner)).single;
        expect(message.status, MessageStatus.interrupted);
        expect(message.payloadJson?['agentTurnId'], child);
        final draft = (await restored.continuationDraft(owner, child))!;
        expect(draft.text, contains('$input\n$amendment'));
        expect(draft.text, contains('上次已有返回的步骤为 Read'));
        expect(draft.text, isNot(contains('internal tool response')));
        expect(await ledger.listEventsByTurn(child), isEmpty);
        expect(await restored.continuationDraft(owner, parent), isNull);
      });
    });
  }
}
