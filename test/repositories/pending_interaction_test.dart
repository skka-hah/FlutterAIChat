import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/models/agent/chat_turn_step.dart';
import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/repositories/chat_turn_repository.dart';
import 'package:ai_chat/storage/local_chat_history.dart';
import 'package:ai_chat/storage/web_chat_storage.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../support/pending_interaction_fixture.dart';

class _CountingWebStorage extends WebChatStorage {
  _CountingWebStorage(super.preferences);
  int attachmentReads = 0;

  @override
  Future<List<ChatAttachment>> getMessageAttachments(int messageId) {
    attachmentReads++;
    return super.getMessageAttachments(messageId);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  for (final web in [false, true]) {
    group(web ? 'Web pending interaction' : 'SQLite pending interaction', () {
      late LocalChatHistory store;
      late ChatTurnRepository turns;
      late int owner;
      final timestamp = DateTime(2026, 12, 29);

      setUp(() async {
        SharedPreferences.setMockInitialValues({});
        if (web) {
          store = _CountingWebStorage(await SharedPreferences.getInstance());
        } else {
          final helper = DatabaseHelper(
              databaseName:
                  'pending-${DateTime.now().microsecondsSinceEpoch}.db');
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

      Future<ChatMessage> request({
        bool question = false,
        int? group,
        String toolName = 'create_reminder',
      }) async {
        final groupId = group ?? owner;
        final turn = await store.insertTurn(ChatTurn(
          groupId: groupId,
          status: question
              ? ChatTurnStatus.awaitingUserInteraction
              : ChatTurnStatus.awaitingToolConfirmation,
          userInput: 'plan',
        ));
        final card = ChatMessage(
          text: 'request',
          timestamp: timestamp,
          role: MessageRole.assistant,
          status: MessageStatus.completed,
          contentType: question
              ? MessageContentType.askUserQuestionPrompt
              : MessageContentType.actionConfirmation,
          payloadJson: {
            'agentTurnId': turn,
            if (question)
              'questions': [
                {'id': 'time', 'question': 'When?'}
              ]
            else ...{
              'toolName': toolName,
              'arguments': {'title': 'Meeting'},
            }
          },
        );
        card.id = await insertPendingCard(store, card, groupId);
        return card;
      }

      Future<bool> valid(ChatMessage source, {int? group}) =>
          turns.isPendingInteraction(
            groupId: group ?? owner,
            turnId: source.payloadJson!['agentTurnId'] as int,
            expected:
                source.contentType == MessageContentType.askUserQuestionPrompt
                    ? ChatTurnStatus.awaitingUserInteraction
                    : ChatTurnStatus.awaitingToolConfirmation,
            source: source,
          );

      test('startup interrupts an obsolete personal task approval', () async {
        final card = await request(toolName: 'create_personal_task');
        final turn = card.payloadJson!['agentTurnId'] as int;
        expect(await valid(card), isFalse);

        expect(await turns.interruptAbandonedTurns(), isEmpty);
        expect((await turns.getTurn(turn))?.status, ChatTurnStatus.cancelled);
        expect((await store.getMessagesByGroup(owner)).last.status,
            MessageStatus.interrupted);
        expect(await valid(card), isFalse);
        final eventTypes =
            (await store.getEventsByTurn(turn)).map((event) => event.eventType);
        expect(eventTypes, [ChatEventType.assistantToolConfirmation]);
      });

      test(
          'a card outside the latest 20 is actionable without attachment reads',
          () async {
        final card = await request();
        final turn = card.payloadJson!['agentTurnId'] as int;
        for (var i = 1; i <= 120; i++) {
          final id = await store.insertMessage(
              ChatMessage(
                text: 'independent note $i',
                timestamp: timestamp.add(Duration(milliseconds: i)),
                role: MessageRole.assistant,
                status: MessageStatus.completed,
                payloadJson: {'agentTurnId': turn},
              ),
              owner);
          if (i % 5 == 0) {
            await store.insertMessageAttachments(id, [
              ChatAttachment.image(
                localId: 'image_$i',
                fileName: 'sample.png',
                mimeType: 'image/png',
                status: ChatAttachmentStatus.ready,
              ),
            ]);
          }
        }
        final latest = await store.getMessagesByGroup(owner);
        expect(latest, hasLength(20));
        expect(latest.map((row) => row.id), isNot(contains(card.id)));
        if (web) {
          final counter = store as _CountingWebStorage;
          // WebChatStorage now hydrates page attachments in a single batch
          // without per-message getMessageAttachments reads.
          expect(counter.attachmentReads, 0);
          counter.attachmentReads = 0;
        }
        expect(
            (await store.interactionMessagesSince(owner, timestamp)).single.id,
            card.id);
        expect(await valid(card), isTrue);
        expect((await turns.interruptAbandonedTurns()).single.id, turn);
        expect(await store.getGroupMessageCount(owner), 121);
        expect(await valid(card), isTrue);
        if (web) expect((store as _CountingWebStorage).attachmentReads, 0);
      });

      test('newer cards supersede old IDs even in the same millisecond',
          () async {
        final card = await request();
        final copy = card.copyWith()..id = null;
        copy.id = await store.insertMessage(copy, owner);
        expect(await valid(card), isFalse);
        expect(await valid(copy), isTrue);
        for (final patch in [
          {'stepId': -1},
          {'providerCallId': 'other'},
          {
            'arguments': {'title': 'Changed'}
          },
          {'toolName': 'other'},
          {'requiresConfirmation': false},
        ]) {
          expect(
              await valid(
                  copy.copyWith(payloadJson: {...copy.payloadJson!, ...patch})),
              isFalse);
        }
        await store.deleteMessage(copy.id!);
        await store.deleteMessage(card.id!);
        expect(await valid(card), isFalse);
        expect(await store.getGroupMessageCount(owner), 0);
        expect(await turns.interruptAbandonedTurns(), hasLength(1));
        expect(await valid(card), isFalse);
        expect(await valid((await store.getMessagesByGroup(owner)).single),
            isTrue);
      });

      test('foreign owners and superseded steps cannot resume a turn',
          () async {
        final other = await store.insertGroup(ChatGroup(title: 'B'));
        final remote = await store
            .insertGroup(ChatGroup(title: 'DSH', backendId: 'external'));
        expect(
            await valid(await request(group: remote), group: remote), isFalse);
        final card = await request();
        expect(await valid(card, group: other), isFalse);
        final step =
            (await store.getTurnStep(card.payloadJson!['stepId'] as int))!;
        await store
            .updateTurnStep(step.copyWith(providerCallId: 'another-call'));
        expect(await valid(card), isFalse);
        await store
            .updateTurnStep(step.copyWith(status: ChatTurnStepStatus.running));
        expect(await valid(card), isFalse);
        await store.updateTurnStep(step);
        final replacement = card.copyWith();
        await recordPendingRequest(store, replacement, owner);
        expect(await valid(card), isFalse);
        final events = await store.latestInteractionEvents(owner, step.turnId);
        expect(events.single.payloadJson?['stepId'],
            replacement.payloadJson?['stepId']);
      });

      for (final question in [true, false]) {
        test(
            'a closing result invalidates a still-planned ${question ? 'question' : 'tool'}',
            () async {
          final card = await request(question: question);
          final turn = card.payloadJson!['agentTurnId'] as int;
          Future<int> result(Map<String, dynamic> payload) async =>
              store.insertEvent(ChatEvent(
                groupId: owner,
                turnId: turn,
                sequence: await store.getNextEventSequence(turn),
                eventType: question
                    ? ChatEventType.userInteractionResult
                    : ChatEventType.toolExecutionStarted,
                payloadJson: payload,
              ));
          await result({'stepId': -1, 'providerCallId': 'independent'});
          expect(await valid(card), isTrue);
          await result(question
              ? {'stepId': card.payloadJson!['stepId']}
              : {'providerCallId': card.payloadJson!['providerCallId']});
          expect(await valid(card), isFalse);
          expect(await turns.interruptAbandonedTurns(), isEmpty);
        });
      }

      test('a newer user message invalidates the pending request', () async {
        final card = await request(question: true);
        await store.insertMessage(
          ChatMessage(
            text: 'new request',
            role: MessageRole.user,
            timestamp: timestamp.add(const Duration(seconds: 1)),
          ),
          owner,
        );
        expect(await valid(card), isFalse);
        expect(await turns.interruptAbandonedTurns(), isEmpty);
      });

      test('a terminal answer at the same timestamp cannot reopen a card',
          () async {
        final card = await request();
        await store.insertMessage(
          ChatMessage(
            text: 'done',
            role: MessageRole.assistant,
            status: MessageStatus.completed,
            timestamp: timestamp,
            payloadJson: {
              'agentTurnId': card.payloadJson!['agentTurnId'],
              'isFinalAnswer': true,
            },
          ),
          owner,
        );
        expect(await valid(card), isFalse);
        expect(await turns.interruptAbandonedTurns(), isEmpty);
        expect(await store.getGroupMessageCount(owner), 2);
      });

      test('a copied card without an owning request cannot authorize a tool',
          () async {
        final original = await request();
        final turn = await store.insertTurn(ChatTurn(
          groupId: owner,
          status: ChatTurnStatus.awaitingToolConfirmation,
          userInput: 'unrelated',
        ));
        final foreign = original.copyWith(
          payloadJson: {...original.payloadJson!, 'agentTurnId': turn},
        )..id = null;
        foreign.id = await store.insertMessage(foreign, owner);
        expect(await valid(foreign), isFalse);
        expect(await valid(original), isFalse);
      });

      test(
          'switching groups during validation and repeated cancellation are safe',
          () async {
        final card = await request();
        final turn = card.payloadJson!['agentTurnId'] as int;
        final container = ProviderContainer(overrides: [
          databaseProvider.overrideWithValue(store),
          sharedPreferencesProvider
              .overrideWithValue(await SharedPreferences.getInstance()),
        ]);
        addTearDown(container.dispose);
        final selected = container.read(currentGroupProvider.notifier);
        final group = (await store.getGroupById(owner))!;
        selected.state = group;
        final chat = container.read(chatSendCoordinatorProvider);
        final cancel = chat.cancelToolInvocation(card);
        selected.state = ChatGroup(id: owner + 1, title: 'B');
        await cancel;
        expect((await store.getTurn(turn))?.status,
            ChatTurnStatus.awaitingToolConfirmation);
        selected.state = group;
        await Future.wait(
            [chat.cancelToolInvocation(card), chat.cancelToolInvocation(card)]);
        await chat.cancelToolInvocation(card);
        expect((await store.getTurn(turn))?.status, ChatTurnStatus.cancelled);
        expect((await store.getEventsByTurn(turn)).map((e) => e.eventType), [
          ChatEventType.assistantToolConfirmation,
          ChatEventType.toolError,
        ]);
      });
    });
  }
}
