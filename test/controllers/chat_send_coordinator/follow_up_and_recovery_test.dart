import 'dart:async';

import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/models/chat/send_message_request.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/repositories/chat_recovery_repository.dart';
import 'package:ai_chat/repositories/chat_turn_repository.dart';
import 'package:ai_chat/services/follow_up_dispatch_queue.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'chat_send_coordinator_test_support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('DefaultChatSendCoordinator', () {
    setUpAll(initSendCoordinatorTestDatabase);

    test(
        'first input is editable before group creation and through turn insert',
        () async {
      final db = createTestDatabaseHelper('follow_up_recovery');
      final harness = FakeTurnHarness(databaseHelper: db, events: const []);
      // The factory runs after message and attachment insertion and before
      // creating the turn. Read from preferences as a fresh process would.
      List<PendingFollowUpRequest>? afterMessage;
      late ChatRecoveryRepository recovery;
      final container = await createSendCoordinatorContainer(
        databaseHelper: db,
        harness: harness,
        onCreateHarness: (id) {
          afterMessage = recovery.followUps(id).entriesForGroup(id);
        },
      );
      addTearDown(container.dispose);
      final initial = ChatGroup(title: 'Opening');
      container.read(currentGroupProvider.notifier).state = initial;
      final chat = container.read(chatControllerProvider);
      recovery = ChatRecoveryRepository(await SharedPreferences.getInstance());
      final request = SendMessageRequest(text: '图片里是什么', attachments: [
        ChatAttachment.image(
            localId: 'park',
            fileName: 'park.png',
            mimeType: 'image/png',
            status: ChatAttachmentStatus.ready,
            localPath: '/workspaces/.default/attachments/persisted/park.png'),
      ]);
      final send = chat.sendMessageRequest(request);
      final opening = recovery.latestOpeningDraft;
      expect(opening, initial.createdAt);
      final beforeGroup = recovery.draftFollowUps(opening!);
      expect(beforeGroup.pendingCountForGroup(null), 0);
      final first = beforeGroup.entriesForGroup(null).single;
      expect(first.stage, FollowUpStage.recovered);
      expect(first.request.text, request.text);
      expect(first.request.attachments.single.localId, 'park');
      await send;
      final id = container.read(currentGroupProvider)!.id!;
      expect(recovery.latestOpeningDraft, isNull);
      expect(afterMessage!.single.request.text, request.text);
      expect(afterMessage!.single.request.attachments.single.localId, 'park');
      expect(recovery.followUps(id).entriesForGroup(id), isEmpty);

      // Simulate a process exit before the very first event. No tools, user
      // events or duplicate messages should be written while restoring input.
      final turn = harness.recordedTurns.single;
      final turns = ChatTurnRepository(db);
      await turns.interruptAbandonedTurns(recovery: recovery);
      await turns.interruptAbandonedTurns(recovery: recovery);
      final draft = await turns.continuationDraft(id, turn.id!);
      expect(draft!.text.split(request.text), hasLength(2));
      expect(draft.attachments.single.localId, 'park');
      expect(await db.getEventsByTurn(turn.id!), isEmpty);
      final messages = await db.getMessagesByGroup(id);
      expect(messages.where((m) => m.isUser), hasLength(1));
      expect(messages.where((m) => m.status == MessageStatus.interrupted),
          hasLength(1));
    });

    test(
        'queue follow-up does not cancel the active turn or persist immediately',
        () async {
      final databaseHelper = createTestDatabaseHelper('follow_up_recovery');
      final focus = SubmissionFocusNode();
      addTearDown(focus.dispose);
      final afterEventsGate = Completer<void>();
      final harness = FakeTurnHarness(
        databaseHelper: databaseHelper,
        events: [
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 1,
            eventType: ChatEventType.assistantTextDelta,
            role: MessageRole.assistant,
            content: '第一轮还在继续',
          ),
        ],
        afterEventsGate: afterEventsGate,
      );
      final container = await createSendCoordinatorContainer(
        databaseHelper: databaseHelper,
        harness: harness,
        focusNode: focus,
      );
      addTearDown(container.dispose);

      final groupId =
          await databaseHelper.insertGroup(ChatGroup(title: 'group'));
      container.read(currentGroupProvider.notifier).state =
          ChatGroup(id: groupId, title: 'group');

      final firstSend = container.read(chatSendCoordinatorProvider).sendMessage(
            '第一问',
            scheduleAutoSummary: () {},
            cancelActiveStream:
                container.read(chatControllerProvider).cancelStreamSubscription,
          );

      await waitForSendPhase(container, ChatSendPhase.streamingResponse);

      await container.read(chatSendCoordinatorProvider).sendMessageRequest(
            const SendMessageRequest(
              text: '第二问排队',
              dispatchMode: SendMessageDispatchMode.queue,
            ),
            scheduleAutoSummary: () {},
            cancelActiveStream:
                container.read(chatControllerProvider).cancelStreamSubscription,
          );

      final queue = container.read(followUpDispatchQueueProvider(groupId));
      final entry = queue.entriesForGroup(groupId).single;
      expect(entry.stage, FollowUpStage.queued);
      expect(focus.dismissals, 1);
      final persistedWhileRunning =
          await databaseHelper.getMessagesByGroup(groupId);
      expect(
        persistedWhileRunning
            .where((message) => message.isUser)
            .map((m) => m.text),
        ['第一问'],
      );
      expect(harness.recordedTurns, hasLength(1));
      expect(
          container.read(sendPhaseProvider), ChatSendPhase.streamingResponse);

      afterEventsGate.complete();
      await firstSend.timeout(const Duration(seconds: 1));
      expect(entry.stage, FollowUpStage.sent);
      expect(focus.dismissals, 1);
      expect(harness.recordedTurns.map((turn) => turn.userInput),
          ['第一问', '第二问排队']);
      expect(queue.takeNextTurn(groupId), isEmpty);
    });

    test(
        'steer follow-up does not persist immediately while the turn is still running',
        () async {
      final databaseHelper = createTestDatabaseHelper('follow_up_recovery');
      final afterEventsGate = Completer<void>();
      final harness = FakeTurnHarness(
        databaseHelper: databaseHelper,
        events: [
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 1,
            eventType: ChatEventType.assistantTextDelta,
            role: MessageRole.assistant,
            content: '当前还在执行',
          ),
        ],
        afterEventsGate: afterEventsGate,
      );
      final container = await createSendCoordinatorContainer(
        databaseHelper: databaseHelper,
        harness: harness,
      );
      addTearDown(container.dispose);

      final groupId =
          await databaseHelper.insertGroup(ChatGroup(title: 'group'));
      container.read(currentGroupProvider.notifier).state =
          ChatGroup(id: groupId, title: 'group');

      final firstSend = container.read(chatSendCoordinatorProvider).sendMessage(
            '第一问',
            scheduleAutoSummary: () {},
            cancelActiveStream:
                container.read(chatControllerProvider).cancelStreamSubscription,
          );

      await waitForSendPhase(container, ChatSendPhase.streamingResponse);

      await container.read(chatSendCoordinatorProvider).sendMessageRequest(
            const SendMessageRequest(
              text: '引导当前对话',
              dispatchMode: SendMessageDispatchMode.steer,
            ),
            scheduleAutoSummary: () {},
            cancelActiveStream:
                container.read(chatControllerProvider).cancelStreamSubscription,
          );

      final queue = container.read(followUpDispatchQueueProvider(groupId));
      final entry = queue.entriesForGroup(groupId).single;
      expect(entry.stage, FollowUpStage.waiting);
      final persistedWhileRunning =
          await databaseHelper.getMessagesByGroup(groupId);
      expect(
        persistedWhileRunning
            .where((message) => message.isUser)
            .map((m) => m.text),
        ['第一问'],
      );
      expect(harness.recordedTurns, hasLength(1));

      afterEventsGate.complete();
      await firstSend.timeout(const Duration(seconds: 1));
      expect(entry.stage, FollowUpStage.sent);
      expect(harness.recordedTurns.map((turn) => turn.userInput),
          ['第一问', '引导当前对话']);
      expect(queue.takeNextTurn(groupId), isEmpty);
    });

    for (final cancelled in [false, true]) {
      test(
          'unsent follow-up can be recovered after '
          '${cancelled ? "stop" : "failed validation"} without restarting',
          () async {
        final db = createTestDatabaseHelper('follow_up_recovery');
        final gate = Completer<void>();
        final harness = FakeTurnHarness(
          databaseHelper: db,
          events: const [],
          afterEventsGate: gate,
        );
        final scope = await createSendCoordinatorContainer(
          databaseHelper: db,
          harness: harness,
          llm: createImageUnsupportedBaseLlm(),
        );
        addTearDown(scope.dispose);
        final id = await db.insertGroup(ChatGroup(title: 'A'));
        scope.read(currentGroupProvider.notifier).state =
            ChatGroup(id: id, title: 'A');
        final controller = scope.read(chatControllerProvider);
        final first = controller.sendMessage('第一轮');
        await waitForSendPhase(scope, ChatSendPhase.preparing);
        await controller.sendMessageRequest(SendMessageRequest(
          text: '我的补充',
          dispatchMode: SendMessageDispatchMode.queue,
          attachments: [
            if (!cancelled)
              ChatAttachment.image(
                localId: 'demo',
                fileName: 'demo.png',
                mimeType: 'image/png',
                status: ChatAttachmentStatus.ready,
              ),
          ],
        ));
        if (cancelled) controller.cancelStreamSubscription();
        scope.read(currentGroupProvider.notifier).state =
            ChatGroup(id: id + 1, title: 'B');
        gate.complete();
        await first;
        final queue = scope.read(followUpDispatchQueueProvider(id));
        final receipt = queue.entriesForGroup(id).single;
        expect(receipt.stage,
            cancelled ? FollowUpStage.cancelled : FollowUpStage.failed);
        expect(receipt.request.text, '我的补充');
        expect(queue.takeNextTurn(id), isEmpty);
        expect(
            scope
                .read(followUpDispatchQueueProvider(id + 1))
                .entriesForGroup(id + 1),
            isEmpty);
        expect(scope.read(sendPhaseProvider), ChatSendPhase.idle);
        expect(
            (await db.getMessagesByGroup(id))
                .where((m) => m.isUser)
                .map((m) => m.text),
            ['第一轮']);
      });
    }
  });
}
