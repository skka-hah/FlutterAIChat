import 'package:ai_chat/controllers/agent_event_processor.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/models/skill/skill_read_receipt.dart';
import 'package:ai_chat/providers/chat_collection_providers.dart';
import 'package:ai_chat/providers/chat_dependency_providers.dart';
import 'package:ai_chat/services/attachments/chat_attachment_storage_service.dart';
import 'package:ai_chat/services/chat_timeline_projection_service.dart';
import 'package:ai_chat/storage/chat_storage.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'dart:io';
import 'package:path/path.dart' as p;

void main() {
  final refProvider = Provider<Ref>((ref) => ref);

  test('only consumed steers add new user rows in their owning session',
      () async {
    final storage = _RecordingChatStorage();
    final container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(storage),
    ]);
    addTearDown(container.dispose);
    final processor = AgentEventProcessor(
      ref: container.read(refProvider),
      groupId: 7,
      traceTurnId: 'steer',
    );
    final photo = ChatAttachment.image(
      localId: 'photo',
      fileName: 'photo.jpg',
      mimeType: 'image/jpeg',
      status: ChatAttachmentStatus.ready,
    );
    final inputs = [
      {'userMessageKind': 'start', 'messageId': 1},
      {'userMessageKind': 'systemReminder'},
      {'userMessageKind': 'start', 'dispatchMode': 'steer'},
      {
        'userMessageKind': 'followUp',
        'dispatchMode': 'steer',
        'attachments': [photo.toJson()]
      },
    ];
    for (final (index, payload) in inputs.indexed) {
      await processor.handle(ChatEvent(
        turnId: 12,
        groupId: 7,
        sequence: index + 1,
        eventType: ChatEventType.userMessage,
        role: MessageRole.user,
        content: '补充 $index',
        payloadJson: payload,
      ));
    }
    final messages = container.read(messagesForGroupProvider(7));
    expect(messages.map((m) => m.text), ['补充 2', '补充 3']);
    expect(
        messages.every((m) => m.isUser && m.status == MessageStatus.completed),
        isTrue);
    expect(container.read(messagesForGroupProvider(8)), isEmpty);
    expect(storage.insertedMessages, messages);
    expect(storage.insertedAttachments.single.messageId, messages.last.id);
    expect(messages.last.attachments.single.localId, 'photo');
    expect(messages.last.referenceJson?['attachments'], [photo.toJson()]);
  });

  test('slash Skill receipts stay with their seeded or steered user input',
      () async {
    final storage = _RecordingChatStorage();
    final container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(storage),
    ]);
    addTearDown(container.dispose);
    final messages = messagesForGroupProvider(7);
    container.read(messages.notifier).setMessages([
      ChatMessage(text: 'Check the work', role: MessageRole.user)..id = 101,
      ChatMessage(text: 'Preserve the layout', role: MessageRole.user)
        ..id = 102,
    ]);
    final processor = AgentEventProcessor(
      ref: container.read(refProvider),
      groupId: 7,
      traceTurnId: 'skill-read',
      agentTurnId: 12,
    );
    const review = {
      'skillId': 'review',
      'name': 'Review',
      'qualifiedPath': '/skills/installed/review',
    };
    const compare = {
      'skillId': 'compare',
      'name': 'Compare',
      'qualifiedPath': '/skills/builtin/compare',
    };
    final inputs = [
      {
        'userMessageKind': 'start',
        'messageId': 101,
        SkillReadReceipt.inputEventKey: review,
      },
      {'userMessageKind': 'start', 'messageId': 102},
      {
        'userMessageKind': 'followUp',
        'dispatchMode': 'steer',
        SkillReadReceipt.inputEventKey: compare,
      },
    ];
    for (final (index, payload) in inputs.indexed) {
      await processor.handle(ChatEvent(
        turnId: 12,
        groupId: 7,
        sequence: index + 1,
        eventType: ChatEventType.userMessage,
        role: MessageRole.user,
        content: 'Input $index',
        payloadJson: payload,
      ));
    }

    final receiptRows = storage.insertedMessages.where(
      (message) => message.contentType == MessageContentType.toolResult,
    );
    expect(receiptRows, hasLength(2));
    final steerId = storage.insertedMessages.singleWhere((m) => m.isUser).id;
    expect(
      receiptRows
          .map((m) => m.payloadJson?[SkillReadReceipt.sourceMessageIdKey]),
      [101, steerId],
    );
    expect(receiptRows.first.payloadJson?['data'], {
      ...review,
      'reloadPerformed': true,
    });
    expect(receiptRows.every((m) => m.payloadJson?['providerCallId'] == null &&
        m.payloadJson?['stepId'] == null), isTrue);
    final projection = ChatTimelineProjectionService().build(
      messages: container.read(messages),
      groupId: 7,
    );
    final receipts = {
      for (final block in projection.assistantBlocks)
        if (block.toolResult case final result?)
          SkillReadReceipt.fromResult(result)?.name: block.turnId,
    };
    expect(receipts, {'Review': '7_101', 'Compare': '7_$steerId'});
    await processor.dispose();
  });

  test('output-only completion ends streaming without an empty reply',
      () async {
    final storage = _RecordingChatStorage();
    final container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(storage),
    ]);
    addTearDown(container.dispose);
    final processor = AgentEventProcessor(
      ref: container.read(refProvider),
      groupId: 7,
      traceTurnId: 'delivery',
    );
    await processor.handle(ChatEvent(
      turnId: 9,
      groupId: 7,
      sequence: 3,
      eventType: ChatEventType.finalAnswer,
      role: MessageRole.assistant,
      content: '',
      payloadJson: const {'deliveryOnly': true, 'resultSequences': [2]},
    ));
    expect(processor.receivedFinalAnswer, isTrue);
    expect(storage.insertedMessages, isEmpty);
    await processor.dispose();
  });

  test('failure handoff persists one failed row and keeps final identity',
      () async {
    final storage = _RecordingChatStorage();
    final container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(storage),
    ]);
    addTearDown(container.dispose);
    final processor = AgentEventProcessor(
      ref: container.read(refProvider),
      groupId: 7,
      traceTurnId: 'failure',
    );
    await processor.handle(ChatEvent(
      turnId: 9,
      groupId: 7,
      sequence: 2,
      eventType: ChatEventType.finalAnswer,
      role: MessageRole.assistant,
      content: '本次请求未完成',
      payloadJson: const {'messageStatus': 'failed', 'logicalId': 'final:9'},
    ));
    expect(processor.receivedFinalAnswer, isTrue);
    final message = storage.insertedMessages.single;
    expect(message.status, MessageStatus.failed);
    expect(message.payloadJson?['logicalId'], 'final:9');
    expect(container.read(messagesForGroupProvider(7)).single, message);
    await processor.dispose();
  });

  test('context compacted event is persisted as a boundary message', () async {
    final storage = _RecordingChatStorage();
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(storage),
      ],
    );
    addTearDown(container.dispose);

    final processor = AgentEventProcessor(
      ref: container.read(refProvider),
      groupId: 7,
      traceTurnId: 'trace-1',
    );

    await processor.handle(
      ChatEvent(
        turnId: 11,
        groupId: 7,
        sequence: 1,
        eventType: ChatEventType.contextCompacted,
        role: MessageRole.system,
        content: '已压缩历史上下文',
        payloadJson: const {
          'coveredUntilTurnId': 3,
          'trigger': 'manual',
        },
      ),
    );

    expect(storage.insertedMessages, hasLength(1));
    expect(storage.insertedMessages.single.text, '已压缩历史上下文');
    expect(
      storage.insertedMessages.single.contentType,
      MessageContentType.contextBoundary,
    );
    expect(container.read(messagesForGroupProvider(7)), hasLength(1));
  });

  test(
      'tool-use reasoning deltas with the same logical thread stay in one truth message across non-reasoning events',
      () async {
    final storage = _RecordingChatStorage();
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(storage),
      ],
    );
    addTearDown(container.dispose);

    final processor = AgentEventProcessor(
      ref: container.read(refProvider),
      groupId: 7,
      traceTurnId: 'trace-1',
    );

    await processor.handle(
      ChatEvent(
        turnId: 11,
        groupId: 7,
        sequence: 1,
        eventType: ChatEventType.assistantReasoningDelta,
        role: MessageRole.assistant,
        content: '先规划 HTML 架构展示。',
        payloadJson: const {
          'scope': 'tool_use',
          'logicalId': 'toolReasoning:resp_tool_1',
          'responseId': 'resp_tool_1',
        },
      ),
    );
    await processor.handle(
      ChatEvent(
        turnId: 11,
        groupId: 7,
        sequence: 2,
        eventType: ChatEventType.toolExecutionStarted,
        role: MessageRole.assistant,
        content: '正在执行工具',
        payloadJson: const {
          'toolName': 'create_visualization',
          'providerCallId': 'call_1',
        },
      ),
    );
    await processor.handle(
      ChatEvent(
        turnId: 11,
        groupId: 7,
        sequence: 3,
        eventType: ChatEventType.assistantReasoningDelta,
        role: MessageRole.assistant,
        content: '补充 SVG 布局细节。',
        payloadJson: const {
          'scope': 'tool_use',
          'logicalId': 'toolReasoning:resp_tool_1',
          'responseId': 'resp_tool_1',
        },
      ),
    );

    final toolReasoningMessages = container
        .read(messagesForGroupProvider(7))
        .where(
            (message) => message.payloadJson?['reasoningScope'] == 'tool_use')
        .toList(growable: false);

    expect(toolReasoningMessages, hasLength(1));
    expect(
      toolReasoningMessages.single.reasoningContent,
      '先规划 HTML 架构展示。补充 SVG 布局细节。',
    );
    expect(
        storage.insertedMessages
            .where((m) => m.payloadJson?['reasoningScope'] == 'tool_use'),
        hasLength(1));
    expect(storage.updatedReasoningCalls, hasLength(1));
    expect(storage.updatedReasoningCalls.single.reasoningContent,
        '先规划 HTML 架构展示。补充 SVG 布局细节。');
  });

  test('generate_image tool result persists generated image attachments',
      () async {
    final storage = _RecordingChatStorage();
    final tempRoot = await Directory.systemTemp.createTemp(
      'agent_event_processor_image_test',
    );
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(storage),
        chatAttachmentStorageServiceProvider.overrideWithValue(
          ChatAttachmentStorageService(
            resolveRootDirectory: () async => tempRoot,
            resolveWorkspaceId: () async => '.default',
          ),
        ),
      ],
    );
    addTearDown(() async {
      container.dispose();
      if (await tempRoot.exists()) {
        await tempRoot.delete(recursive: true);
      }
    });

    final photo = await container
        .read(chatAttachmentStorageServiceProvider)!
        .persistGeneratedImageDataUrl(
          localId: 'generated-1',
          fileName: 'generated.png',
          mimeType: 'image/png',
          dataUrl: 'data:image/png;base64,AAAA',
        );
    final processor = AgentEventProcessor(
      ref: container.read(refProvider),
      groupId: 7,
      traceTurnId: 'trace-1',
    );

    await processor.handle(
      ChatEvent(
        turnId: 11,
        groupId: 7,
        sequence: 1,
        eventType: ChatEventType.toolResult,
        role: MessageRole.system,
        content: '已生成图片',
        payloadJson: {
          'toolName': 'generate_image',
          'status': 'success',
          'summary': '已生成图片',
          'data': {
            'prompt': 'A calendar cover',
            'model': 'gpt-image-2',
            'generatedImages': [photo.toJson()],
          },
        },
      ),
    );

    expect(storage.insertedMessages, hasLength(1));
    expect(storage.insertedMessages.single.attachments, hasLength(1));
    expect(
      storage.insertedMessages.single.attachments.single.source,
      ChatAttachmentSource.providerFile,
    );
    expect(
      storage.insertedMessages.single.attachments.single.localPath,
      '/workspaces/.default/attachments/generated/generated-1_generated.png',
    );
    expect(
      storage.insertedMessages.single.attachments.single
          .providerFileRefJson?['data_url'],
      isNull,
    );
    expect(
      await File(
        p.join(
          tempRoot.path,
          'workspaces',
          '.default',
          'attachments',
          'generated',
          'generated-1_generated.png',
        ),
      ).exists(),
      isTrue,
    );
    expect(storage.insertedAttachments.single.messageId, 1);
    expect(storage.insertedAttachments.single.attachments, hasLength(1));
    expect(container.read(messagesForGroupProvider(7)).single.attachments,
        hasLength(1));
  });
}

class _RecordingChatStorage implements ChatStorage {
  final List<ChatMessage> insertedMessages = <ChatMessage>[];
  final List<_InsertedAttachments> insertedAttachments =
      <_InsertedAttachments>[];
  final List<_UpdateReasoningCall> updatedReasoningCalls =
      <_UpdateReasoningCall>[];

  @override
  Future<int> insertMessage(ChatMessage message, int groupId) async {
    insertedMessages.add(message);
    return insertedMessages.length;
  }

  @override
  Future<void> insertMessageAttachments(
    int messageId,
    List<ChatAttachment> attachments,
  ) async {
    insertedAttachments.add(
      _InsertedAttachments(
        messageId: messageId,
        attachments: attachments,
      ),
    );
  }

  @override
  Future<void> updateMessageReasoning(
      int messageId, String? reasoningContent) async {
    updatedReasoningCalls.add(
      _UpdateReasoningCall(
        messageId: messageId,
        reasoningContent: reasoningContent,
      ),
    );
  }

  @override
  noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _InsertedAttachments {
  const _InsertedAttachments({
    required this.messageId,
    required this.attachments,
  });

  final int messageId;
  final List<ChatAttachment> attachments;
}

class _UpdateReasoningCall {
  const _UpdateReasoningCall({
    required this.messageId,
    required this.reasoningContent,
  });

  final int messageId;
  final String? reasoningContent;
}
