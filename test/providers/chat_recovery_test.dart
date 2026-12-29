import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/models/chat/send_message_request.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/providers/chat_reading_position_providers.dart';
import 'package:ai_chat/services/follow_up_dispatch_queue.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late SharedPreferences preferences;
  late ProviderContainer scope;
  final first = ChatGroup(id: 1, title: 'A');
  final other = ChatGroup(id: 2, title: 'B');

  void select(ChatGroup group) =>
      scope.read(currentGroupProvider.notifier).state = group;

  ProviderContainer boot() => ProviderContainer(overrides: [
        sharedPreferencesProvider.overrideWithValue(preferences),
      ]);

  void restart(ChatGroup group) {
    scope.dispose();
    scope = boot();
    select(group);
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    preferences = await SharedPreferences.getInstance();
    scope = boot();
    select(first);
    addTearDown(() => scope.dispose());
  });

  test('restart preserves the editor, but not interim speech or inline bytes',
      () {
    const original = TextEditingValue(
      text: ' 整理资料 ',
      selection: TextSelection(baseOffset: 1, extentOffset: 3),
    );
    scope.read(textControllerProvider).value = original;
    final document = scope.read(composerDocumentControllerProvider)
      ..setPlainText(original.text)
      ..insertCommand('/plan');
    scope.read(composerAttachmentsProvider.notifier).state = [
      ChatAttachment.image(
        localId: 'a',
        fileName: 'sample.png',
        mimeType: 'image/png',
        status: ChatAttachmentStatus.ready,
        localPath: '/workspaces/.default/attachments/persisted/a.png',
        providerFileRefJson: {'data_url': 'private-inline-bytes'},
      ),
    ];
    document.startSpeechNode();
    scope.read(textControllerProvider).text = '临时语音';
    restart(other);
    expect(scope.read(textControllerProvider).text, isEmpty);
    expect(scope.read(composerAttachmentsProvider), isEmpty);
    select(first);
    expect(scope.read(textControllerProvider).value, original);
    expect(scope.read(composerDocumentControllerProvider).exportPlainText(),
        '/plan 整理资料');
    final photo = scope.read(composerAttachmentsProvider).single;
    expect(photo.localId, 'a');
    expect(photo.providerFileRefJson, isNull);
    expect(preferences.getKeys().map(preferences.get).join(),
        isNot(contains('private-inline-bytes')));
    select(other);
    scope.read(textControllerProvider);
    scope.read(composerDraftStoreProvider).remove(1);
    restart(first);
    expect(scope.read(textControllerProvider).text, isEmpty);
  });

  test('document drafts keep only reviewable text and truncation state', () {
    scope.read(composerAttachmentsProvider.notifier).state = [
      ChatAttachment(
        localId: 'b',
        kind: ChatAttachmentKind.document,
        source: ChatAttachmentSource.localFile,
        fileName: 'notes.txt',
        mimeType: 'text/plain',
        status: ChatAttachmentStatus.ready,
        providerFileRefJson: {
          'text': '会议纪要',
          'truncated': true,
          'secret': 'test'
        },
      ),
    ];
    restart(first);
    final doc = scope.read(composerAttachmentsProvider).single;
    expect(doc.documentText, '会议纪要');
    expect(doc.documentTruncated, isTrue);
    expect(doc.providerFileRefJson!.containsKey('secret'), isFalse);
  });

  test('a new unsaved session never inherits its predecessor', () {
    final draft = ChatGroup(title: 'draft', createdAt: DateTime(2024));
    select(draft);
    scope.read(textControllerProvider).text = '未发送的内容';
    restart(draft.copyWith(createdAt: DateTime(2025)));
    expect(scope.read(textControllerProvider).text, '未发送的内容');
    select(draft.copyWith(createdAt: DateTime(2026)));
    expect(scope.read(textControllerProvider).text, isEmpty);
    scope.read(textControllerProvider).text = '等待首轮保存';
    select(draft.copyWith(id: 3, createdAt: DateTime(2026)));
    expect(scope.read(textControllerProvider).text, '等待首轮保存');
    restart(draft);
    expect(scope.read(textControllerProvider).text, isEmpty);
    select(draft.copyWith(id: 3, createdAt: DateTime(2026)));
    expect(scope.read(textControllerProvider).text, '等待首轮保存');
  });

  test(
      'an opening checkpoint survives newer typing without dispatch or cross-draft transfer',
      () {
    final owner = ChatGroup(title: 'Draft');
    select(owner);
    final draft =
        scope.read(draftFollowUpDispatchQueueProvider(owner.createdAt));
    draft.trackPrimarySend(null, const SendMessageRequest(text: 'First'));
    draft.enqueue(
        groupId: null, request: const SendMessageRequest(text: 'Second'));
    scope.read(textControllerProvider).text = 'Newer draft';
    restart(owner);
    final recovery = scope.read(chatRecoveryRepositoryProvider);
    expect(recovery.latestOpeningDraft, owner.createdAt);
    expect(scope.read(textControllerProvider).text, 'Newer draft');
    final reloaded =
        scope.read(draftFollowUpDispatchQueueProvider(owner.createdAt));
    expect(reloaded.entriesForGroup(null).map((item) => item.request.text),
        ['First', 'Second']);
    expect(reloaded.pendingCountForGroup(null), 0);
    final unrelated = scope.read(draftFollowUpDispatchQueueProvider(
        owner.createdAt.add(const Duration(seconds: 1))));
    expect(unrelated.entriesForGroup(null), isEmpty);
    final active = reloaded.trackPrimarySend(
        null, const SendMessageRequest(text: 'Third'));
    final destination = scope.read(followUpDispatchQueueProvider(9));
    final promoted = reloaded.promoteDraft(
        groupId: 9, destination: destination, primary: active);
    destination.acknowledge([promoted]);
    expect(recovery.latestOpeningDraft, isNull);
    expect(destination.takeNextTurn(9), isEmpty);
    expect(destination.entriesForGroup(9).map((item) => item.request.text),
        ['First', 'Second']);
  });

  test('a fresh install queues by default and remembers the chosen mode',
      () async {
    expect(scope.read(followUpModeProvider), SendMessageDispatchMode.queue);
    await scope
        .read(followUpModeProvider.notifier)
        .setMode(SendMessageDispatchMode.steer);
    restart(other);
    expect(scope.read(followUpModeProvider), SendMessageDispatchMode.steer);
    await scope
        .read(followUpModeProvider.notifier)
        .setMode(SendMessageDispatchMode.queue);
    restart(first);
    expect(scope.read(followUpModeProvider), SendMessageDispatchMode.queue);
  });

  test('promote only a pending item of this queue, preserving draft and files',
      () {
    final queue = scope.read(followUpDispatchQueueProvider(1));
    scope.read(textControllerProvider).text = '下一份草稿';
    final photo = ChatAttachment.image(
      localId: 'a',
      fileName: 'p.png',
      mimeType: 'image/png',
      status: ChatAttachmentStatus.ready,
    );
    queue.enqueue(
      groupId: 1,
      runtime: (runtime: null, prompt: 'A'),
      request: SendMessageRequest(
        text: '加入当前回答',
        attachments: [photo],
        allowUnsupportedImageInputAttempt: true,
        dispatchMode: SendMessageDispatchMode.queue,
        additionalStartMessages: const [SendMessageRequest(text: '另一个条件')],
      ),
    );
    final item = queue.entriesForGroup(1).single;
    expect(item.canPromote, isTrue);
    expect(scope.read(followUpDispatchQueueProvider(2)).promote(item), isFalse);
    expect(queue.promote(item), isTrue);
    expect(queue.promote(item), isFalse);
    expect(item.stage, FollowUpStage.waiting);
    expect(item.request.dispatchMode, SendMessageDispatchMode.steer);
    expect(item.request.attachments.single, same(photo));
    expect(item.request.allowUnsupportedImageInputAttempt, isTrue);
    expect(item.request.additionalStartMessages.single.text, '另一个条件');
    expect(item.runtime?.prompt, 'A');
    expect(queue.takeSteerForPlanner(1).single, same(item));
    expect(queue.promote(item), isFalse);
    queue.withdraw(item);
    expect(item.stage, FollowUpStage.adding);
    queue.acknowledge([item]);
    expect(queue.promote(item), isFalse);
    expect(scope.read(textControllerProvider).text, '下一份草稿');
    expect(scope.read(followUpModeProvider), SendMessageDispatchMode.queue);
  });

  test('restart restores only unacknowledged input and never dispatches it',
      () {
    final queue = scope.read(followUpDispatchQueueProvider(1));
    queue.enqueue(groupId: 1, request: const SendMessageRequest(text: '纳入本轮'));
    queue.acknowledge(queue.takeSteerForPlanner(1));
    queue.enqueue(groupId: 1, request: const SendMessageRequest(text: '等待下一轮'));
    queue.takeNextTurn(1);
    queue.enqueue(groupId: 1, request: const SendMessageRequest(text: '补充'));
    restart(first);
    final restored = scope.read(followUpDispatchQueueProvider(1));
    expect(restored.takeSteerForPlanner(1), isEmpty);
    expect(restored.takeNextTurn(1), isEmpty);
    final receipts = restored.entriesForGroup(1);
    expect(receipts.map((entry) => entry.request.text), ['等待下一轮', '补充']);
    expect(receipts.every((entry) => entry.stage == FollowUpStage.recovered),
        isTrue);
    for (final receipt in receipts) {
      restored.dismiss(receipt);
    }
    restart(first);
    expect(scope.read(followUpDispatchQueueProvider(1)).entriesForGroup(1),
        isEmpty);
  });

  test('a late steer cannot enter a different queued model batch', () {
    final queue = scope.read(followUpDispatchQueueProvider(1));
    for (final prompt in ['A', 'B']) {
      queue.enqueue(
        groupId: 1,
        request: SendMessageRequest(text: prompt),
        runtime: (runtime: null, prompt: prompt),
      );
    }
    expect(queue.takeNextTurn(1).single.runtime?.prompt, 'A');
    expect(queue.takeSteerForPlanner(1), isEmpty);
    expect(queue.takeNextTurn(1).single.runtime?.prompt, 'B');
    expect(queue.takeNextTurn(1), isEmpty);
  });

  test('only a newer final answer marks a saved position as unread', () {
    ChatMessage message(int id, {bool finalAnswer = true}) => ChatMessage(
          id: id,
          role: MessageRole.assistant,
          text: '结果',
          status: MessageStatus.completed,
          payloadJson: {'isFinalAnswer': finalAnswer},
        );
    scope.read(messagesForGroupProvider(1).notifier).addMessage(message(3));
    scope.read(chatReadingPositionProvider).save(1, 2);
    restart(first);
    final position = scope.read(chatReadingPositionProvider);
    expect(position.get(1), 2);
    expect(position.get(2), isNull);
    expect(
        position.hasNewResult(1, [message(3), message(4, finalAnswer: false)]),
        isFalse);
    expect(position.hasNewResult(1, [message(5)]), isTrue);
    final artifact = message(6).copyWith(
      contentType: MessageContentType.toolResult,
      payloadJson: {
        'toolName': 'create_visualization',
        'status': 'success',
        'data': {
          'artifactId': 'map',
          'sourcePath': '/workspaces/.default/map.html',
          'bytes': 160,
        },
      },
    );
    expect(position.hasNewResult(1, [artifact]), isTrue);
    expect(
        position.hasNewResult(1, [
          artifact.copyWith(payloadJson: {
            ...artifact.payloadJson!,
            'status': 'failure',
          })
        ]),
        isFalse);

    position.save(1, 1);
    expect(position.hasNewResult(1, [message(5)]), isTrue);
    position.save(1, null);
    expect(position.hasNewResult(1, [message(5)]), isFalse);
    expect(position.get(1), isNull);
  });

  test('unopened results survive restart without replacing the reading anchor',
      () {
    ChatMessage result(int id, {bool finalAnswer = true}) => ChatMessage(
          id: id,
          role: MessageRole.assistant,
          text: '结果 $id',
          status: MessageStatus.completed,
          payloadJson: {'isFinalAnswer': finalAnswer},
        );
    final before = scope.read(chatReadingPositionProvider);
    before.save(2, 15);
    before.noteDeliveredResult(2, result(20, finalAnswer: false));
    before.noteDeliveredResult(
        2, result(21).copyWith(status: MessageStatus.failed));
    expect(scope.read(unreadConversationResultIdProvider(2)), isNull);
    before.noteDeliveredResult(2, result(22));
    expect(scope.read(unreadConversationResultIdProvider(1)), isNull);

    restart(first);
    final after = scope.read(chatReadingPositionProvider);
    expect(after.get(2), 15);
    expect(after.newResultId(2, []), 22);
    after.noteDeliveredResult(2, result(23));
    after.acknowledgeResult(2, 22);
    expect(after.newResultId(2, []), 23);
    after.acknowledgeResult(2, 23);
    expect(after.newResultId(2, [result(23)]), isNull);
    expect(after.get(2), 15);

    restart(other);
    expect(scope.read(chatReadingPositionProvider).get(2), 15);
    expect(scope.read(unreadConversationResultIdProvider(2)), isNull);
  });
}
