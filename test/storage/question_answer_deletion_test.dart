import 'dart:convert';

import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/models/agent/chat_turn_step.dart';
import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/session/session_context_snapshot.dart';
import 'package:ai_chat/models/session/session_runtime_config.dart';
import 'package:ai_chat/repositories/chat_event_repository.dart';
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

  for (final web in [false, true]) {
    group(web ? 'Web deletion' : 'SQLite deletion', () {
      late LocalChatHistory store;
      late int owner;
      final timestamp = DateTime.utc(2026);

      setUp(() async {
        if (web) {
          SharedPreferences.setMockInitialValues({});
          store = WebChatStorage(await SharedPreferences.getInstance());
        } else {
          final helper = DatabaseHelper(
              databaseName:
                  'delete-${DateTime.now().microsecondsSinceEpoch}.db');
          final db = await helper.database;
          addTearDown(() async {
            await db.close();
            await databaseFactory.deleteDatabase(db.path);
          });
          store = helper;
        }
        owner = await store.insertGroup(ChatGroup(title: 'History'));
      });

      Future<({int turn, int question, int answer})> pair(int groupId,
          {bool extraUser = false, int? wrongQuestionId}) async {
        final turn = await store.insertTurn(ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.completed,
          userInput: 'same question',
          finalResponseText: 'same answer',
        ));
        final question = await store.insertMessage(
            ChatMessage(
              role: MessageRole.user,
              text: 'same question',
              timestamp: timestamp,
              status: MessageStatus.completed,
            ),
            groupId);
        if (extraUser) {
          await store.insertMessage(
              ChatMessage(
                  role: MessageRole.user,
                  text: 'other input',
                  timestamp: timestamp,
                  status: MessageStatus.completed),
              groupId);
        }
        final answer = await store.insertMessage(
            ChatMessage(
              role: MessageRole.assistant,
              text: 'same answer',
              timestamp: timestamp,
              status: MessageStatus.completed,
              payloadJson: {'isFinalAnswer': true, 'agentTurnId': turn},
            ),
            groupId);
        final repository = ChatEventRepository(store);
        await repository.appendUserMessage(
            turnId: turn,
            groupId: groupId,
            content: 'same question',
            extraPayloadJson: {'messageId': wrongQuestionId ?? question});
        if (extraUser) {
          await repository.appendUserMessage(
              turnId: turn, groupId: groupId, content: 'other input');
        }
        await repository.appendFinalAnswer(
            turnId: turn, groupId: groupId, content: 'same answer');
        await store.insertMessageAttachments(question, [
          ChatAttachment.image(
            localId: 'image-$question',
            fileName: 'shared.png',
            mimeType: 'image/png',
            status: ChatAttachmentStatus.ready,
            localPath: '/workspaces/.default/shared.png',
          ),
        ]);
        return (turn: turn, question: question, answer: answer);
      }

      Future<bool> remove(int groupId, int questionId, int answerId,
              {bool active = false}) =>
          store.deletePlainQuestionAndAnswer(
              groupId: groupId,
              questionId: questionId,
              answerId: answerId,
              canDelete: () => !active);

      test('exact pair deletes transcript, attachments and covered summaries',
          () async {
        final older = await pair(owner);
        final target = await pair(owner);
        for (final boundary in [older.turn, target.turn]) {
          await store.insertSessionContextSnapshot(SessionContextSnapshot(
            groupId: owner,
            summaryText: 'Boundary $boundary',
            coveredUntilTurnId: boundary,
            updatedAt: timestamp.add(Duration(seconds: boundary)),
          ));
        }
        expect(await remove(owner, older.question, target.answer), isFalse);
        expect(
            await remove(owner, target.question, target.answer, active: true),
            isFalse);
        expect(await remove(owner, target.question, target.answer), isTrue);
        expect(await remove(owner, target.question, target.answer), isFalse);

        expect(await store.getTurn(target.turn), isNull);
        expect(await store.getEventsByTurn(target.turn), isEmpty);
        expect(await store.getMessageAttachments(target.question), isEmpty);
        expect(await store.getMessageAttachments(older.question), hasLength(1));
        expect((await store.getMessagesByGroup(owner)).map((m) => m.id),
            [older.question, older.answer]);
        final snapshot =
            await store.getLatestSessionContextSnapshotByGroup(owner);
        expect(snapshot?.coveredUntilTurnId, older.turn);
        final next = await pair(owner);
        expect(next.turn, greaterThan(target.turn));
        expect(next.question, greaterThan(target.answer));
      });

      test('rejects foreign, multi-input, tool-ledger and running turns',
          () async {
        final foreign = await store.insertGroup(ChatGroup(
            title: 'Remote',
            backendId: 'external',
            backendSessionId: 'remote'));
        final external = await pair(foreign);
        expect(
            await remove(foreign, external.question, external.answer), isFalse);
        expect(
            await remove(owner, external.question, external.answer), isFalse);

        final batch = await pair(owner, extraUser: true);
        expect(await remove(owner, batch.answer - 1, batch.answer), isFalse);
        final mismatched = await pair(owner, wrongQuestionId: batch.question);
        expect(await remove(owner, mismatched.question, mismatched.answer),
            isFalse);
        final tool = await pair(owner);
        await store.insertTurnStep(ChatTurnStep(
            turnId: tool.turn,
            stepIndex: 1,
            toolName: 'Read',
            toolArgsJson: const {},
            status: ChatTurnStepStatus.completed));
        expect(await remove(owner, tool.question, tool.answer), isFalse);
        final simple = await pair(owner);
        final turn = (await store.getTurn(simple.turn))!;
        await store.updateTurn(turn.copyWith(status: ChatTurnStatus.running));
        expect(await remove(owner, simple.question, simple.answer), isFalse);
        expect(
            await store.getMessageAttachments(simple.question), hasLength(1));
      });

      test('deleting a group removes dependent rows and keeps IDs distinct',
          () async {
        final target = await pair(owner);
        final untouchedOwner =
            await store.insertGroup(ChatGroup(title: 'Other'));
        final untouched = await pair(untouchedOwner);
        await store.insertTurnStep(ChatTurnStep(
            turnId: target.turn,
            stepIndex: 1,
            toolName: 'Read',
            toolArgsJson: const {},
            status: ChatTurnStepStatus.completed));
        await store.insertSessionRuntimeConfig(SessionRuntimeConfig(
            groupId: owner,
            providerId: 'old-provider',
            modelId: 'old-model',
            providerStyle: ChatTurnProviderStyle.openaiResponses));
        await store.deleteGroup(owner);
        expect(await store.getGroupById(owner), isNull);
        expect(await store.getMessagesByGroup(owner), isEmpty);
        expect(await store.getEventsByTurn(target.turn), isEmpty);
        expect(await store.getTurnSteps(target.turn), isEmpty);
        expect(await store.getMessageAttachments(target.question), isEmpty);
        expect(await store.getSessionRuntimeConfigByGroup(owner), isNull);
        expect(await store.getMessageAttachments(untouched.question),
            hasLength(1));
        expect(await store.getEventsByTurn(untouched.turn), hasLength(2));

        await store.deleteGroup(untouchedOwner);
        expect(await store.insertGroup(ChatGroup(title: 'New')),
            greaterThan(untouchedOwner));
      });

      test('recovery query reads only unfinished local turns in stable order',
          () async {
        final external = await store.insertGroup(ChatGroup(
            title: 'External', backendId: 'external', backendSessionId: 'id'));
        final second = await store.insertGroup(ChatGroup(title: 'Second'));
        Future<int> turn(int groupId, ChatTurnStatus status, int time) =>
            store.insertTurn(ChatTurn(
                groupId: groupId,
                status: status,
                userInput: 'request',
                createdAt: timestamp.add(Duration(seconds: time))));
        final secondTurn = await turn(second, ChatTurnStatus.running, 0);
        final ownerLater = await turn(owner, ChatTurnStatus.running, 1);
        final ownerEarlier =
            await turn(owner, ChatTurnStatus.awaitingUserInteraction, 0);
        final ownerTie =
            await turn(owner, ChatTurnStatus.awaitingToolConfirmation, 0);
        await turn(owner, ChatTurnStatus.completed, 2);
        await turn(external, ChatTurnStatus.running, 0);
        expect((await store.unfinishedLocalTurns()).map((t) => t.id),
            [ownerEarlier, ownerTie, ownerLater, secondTurn]);
      });

      if (web) {
        test('a committed deletion is invisible to a reopened Web reader',
            () async {
          final target = await pair(owner);
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString(
              'web.history_deletion',
              jsonEncode({
                'web.chat_messages': {
                  'column': 'id',
                  'values': [target.question, target.answer],
                },
                'web.message_attachments': {
                  'column': 'message_id',
                  'values': [target.question],
                },
                'web.history_id_high_water': {
                  'web.chat_messages': target.answer
                },
              }));
          final reopened = WebChatStorage(prefs);
          expect(await reopened.getMessagesByGroup(owner), isEmpty);
          expect(
              await reopened.getMessageAttachments(target.question), isEmpty);
          final messageId = await reopened.insertMessage(
              ChatMessage(role: MessageRole.user, text: 'new'), owner);
          expect(messageId, greaterThan(target.answer));
          expect(prefs.getString('web.history_deletion'), isEmpty);
          expect(
              await WebChatStorage(prefs)
                  .getMessageAttachments(target.question),
              isEmpty);
        });
      } else {
        test('a late SQLite failure rolls back messages and attachments',
            () async {
          final target = await pair(owner);
          final db = await (store as DatabaseHelper).database;
          await db.execute('''
            CREATE TRIGGER reject_turn_deletion BEFORE DELETE ON chat_turns
            BEGIN SELECT RAISE(ABORT, 'simulated failure'); END
          ''');
          await expectLater(remove(owner, target.question, target.answer),
              throwsA(isA<DatabaseException>()));
          expect(await store.getMessagesByGroup(owner), hasLength(2));
          expect(
              await store.getMessageAttachments(target.question), hasLength(1));
          expect(await store.getEventsByTurn(target.turn), hasLength(2));
        });
      }
    });
  }
}
