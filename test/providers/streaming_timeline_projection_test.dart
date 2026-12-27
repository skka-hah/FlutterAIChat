import 'dart:io';

import 'package:ai_chat/models/chat/assistant_turn_block.dart';
import 'package:ai_chat/models/chat/runtime_assistant_draft.dart';
import 'package:ai_chat/models/chat/runtime_streaming_preview_state.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/llm/streaming_message_event.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/providers/chat_collection_providers.dart';
import 'package:ai_chat/providers/chat_dependency_providers.dart';
import 'package:ai_chat/providers/chat_ui_providers.dart';
import 'package:ai_chat/services/artifact/artifact_file_storage_service.dart';
import 'package:ai_chat/services/artifact/artifact_turn_resolver.dart';
import 'package:ai_chat/services/chat_block_builder.dart';
import 'package:ai_chat/services/chat_timeline_order_anchor_store.dart';
import 'package:ai_chat/services/chat_timeline_projection_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/streaming_timeline_fixture.dart';

void main() {
  late ProviderContainer container;
  late _CountingBlocks blocks;
  late _ArtifactFiles files;
  late _CountingAnchors anchors;

  setUp(() {
    blocks = _CountingBlocks();
    files = _ArtifactFiles();
    anchors = _CountingAnchors();
    container = ProviderContainer(overrides: [
      chatTimelineProjectionServiceProvider.overrideWithValue(
        ChatTimelineProjectionService(
          blockBuilder: blocks,
          orderAnchorStore: anchors,
          artifactTurnResolver: ArtifactTurnResolver(fileStorageService: files),
        ),
      ),
    ]);
    addTearDown(container.dispose);
    container.read(currentGroupProvider.notifier).state =
        ChatGroup(id: 1, title: 'A');
  });

  test('200 completed turns and 120 text updates', () {
    final history = streamingTimelineHistory();
    container.read(selectedMessagesNotifierProvider).setMessages(history);
    final stream =
        container.read(selectedRuntimeStreamingPreviewNotifierProvider);
    final updates = streamingTimelineUpdates();
    final timer = Stopwatch()..start();
    var observed = 0;
    for (final state in updates) {
      stream.replaceSnapshot(state);
      final projection = container.read(chatTimelineProjectionProvider);
      observed += projection.assistantBlocks.last.text!.length;
    }
    timer.stop();
    debugPrint('timeline 441 messages / 120 updates: '
        '${timer.elapsedMicroseconds} us, ${blocks.builds} history builds, '
        '${files.reads} source reads');
    expect(observed, 96 * 120 * 121 ~/ 2);
    // Gate on work, not CPU time: only the initial truth snapshot reads files.
    expect(blocks.builds, 1);
    expect(files.reads, 10);
    expect(anchors.layouts, 1);
  });

  List<AssistantTurnBlock> current() =>
      container.read(chatTimelineProjectionProvider).assistantBlocks;

  test('new truth replaces only its preview, including late deltas and edits',
      () {
    final messages = container.read(selectedMessagesNotifierProvider);
    final stream =
        container.read(selectedRuntimeStreamingPreviewNotifierProvider);
    messages.setMessages([
      ChatMessage(
          id: 1,
          text: 'ask',
          role: MessageRole.user,
          timestamp: DateTime.utc(2026)),
      ChatMessage(
          id: 2,
          text: 'prior',
          role: MessageRole.assistant,
          timestamp: DateTime.utc(2026, 1, 1, 1)),
    ]);
    stream.replaceSnapshot(streamingTimelinePreview('partial'));
    final first = current();
    stream.replaceSnapshot(streamingTimelinePreview('longer'));
    expect(current().first, same(first.first));
    expect(current().last.text, 'longer');
    expect(first.last.text, 'partial');

    // This edit keeps both the list length and message object's identity.
    messages.updateMessage(2, 'edited');
    expect(current().first.text, 'edited');
    expect(first.first.text, 'prior');
    messages.addMessage(ChatMessage(
      id: 3,
      text: 'delivered',
      timestamp: DateTime.utc(2026, 1, 1, 2),
      role: MessageRole.assistant,
      payloadJson: const {'isFinalAnswer': true, 'logicalId': 'final:604'},
    ));
    expect(current().map((b) => b.text), ['edited', 'delivered']);
    stream.replaceSnapshot(streamingTimelinePreview('late'));
    expect(current().map((b) => b.text), ['edited', 'delivered']);
    stream
        .replaceSnapshot(streamingTimelinePreview('next', streamTurnId: '605'));
    expect(current().map((b) => b.text), ['edited', 'delivered', 'next']);
    stream.clear();
    expect(current().map((b) => b.text), ['edited', 'delivered']);
    expect(blocks.builds, 3);
  });

  test('draft, tool confirmation and group switches invalidate the right state',
      () {
    final messages = container.read(selectedMessagesNotifierProvider);
    final stream =
        container.read(selectedRuntimeStreamingPreviewNotifierProvider);
    final draft =
        container.read(runtimeAssistantDraftForGroupProvider(1).notifier);
    final now = DateTime.utc(2026);
    messages.setMessages([
      ChatMessage(id: 1, text: 'save', role: MessageRole.user),
      ChatMessage(
        id: 2,
        text: 'confirm',
        role: MessageRole.assistant,
        contentType: MessageContentType.actionConfirmation,
        payloadJson: const {
          'toolName': 'Write',
          'providerCallId': 'shared',
          'arguments': {},
          'status': 'awaitingConfirmation',
          'requiresConfirmation': true,
        },
      ),
    ]);
    final pending = container.read(activePendingToolConfirmationProvider);
    expect(pending?.message.id, 2);
    draft.state = RuntimeAssistantDraft(
      turnId: '1_1',
      draftId: 'a',
      blockType: AssistantTurnBlockType.analysis,
      createdAt: now,
      updatedAt: now,
      reasoningText: 'checking',
    );
    stream.replaceSnapshot(streamingTimelinePreview('A'));
    expect(current().map((b) => b.reasoningText), contains('checking'));
    draft.state = draft.state!.copyWith(reasoningText: 'ready');
    expect(current().map((b) => b.reasoningText), contains('ready'));
    expect(
        container.read(activePendingToolConfirmationProvider), same(pending));
    expect(blocks.builds, 1);

    container.read(currentGroupProvider.notifier).state =
        ChatGroup(id: 2, title: 'B');
    expect(current(), isEmpty);
    expect(container.read(activePendingToolConfirmationProvider), isNull);
    container
        .read(selectedMessagesNotifierProvider)
        .addMessage(ChatMessage(id: 1, text: 'ask', role: MessageRole.user));
    container
        .read(selectedRuntimeStreamingPreviewNotifierProvider)
        .replaceSnapshot(streamingTimelinePreview('B'));
    expect(current().single.turnId, '2_1');
    expect(current().single.text, 'B');

    messages.addMessage(ChatMessage(
      id: 3,
      text: 'saved',
      role: MessageRole.assistant,
      contentType: MessageContentType.toolResult,
      payloadJson: const {
        'toolName': 'Write',
        'status': 'success',
        'providerCallId': 'shared',
      },
    ));
    draft.state = null;
    expect(current().single.text, 'B');
    container.read(currentGroupProvider.notifier).state =
        ChatGroup(id: 1, title: 'A');
    expect(container.read(activePendingToolConfirmationProvider), isNull);
    expect(current().map((b) => b.turnId), everyElement('1_1'));
    expect(current().map((b) => b.text), contains('A'));
    expect(current().where((b) => b.toolResult != null), hasLength(1));
    expect(current().where((b) => b.reasoningText == 'ready'), isEmpty);
  });

  test('answering a question refreshes its card while previews keep arriving',
      () {
    final messages = container.read(selectedMessagesNotifierProvider);
    final stream =
        container.read(selectedRuntimeStreamingPreviewNotifierProvider);
    messages.setMessages([
      ChatMessage(id: 1, text: 'choose', role: MessageRole.user),
      ChatMessage(
        id: 2,
        text: 'Which day?',
        role: MessageRole.assistant,
        contentType: MessageContentType.askUserQuestionPrompt,
        payloadJson: const {
          'agentTurnId': 9,
          'status': 'awaitingResponse',
          'questions': [
            {
              'id': 'day',
              'question': 'Which day?',
              'options': [
                {'label': 'Friday'},
                {'label': 'Sunday'}
              ],
            },
          ],
        },
      ),
    ]);
    stream.replaceSnapshot(streamingTimelinePreview('before'));
    expect(container.read(activeAskUserQuestionMessageProvider)?.id, 2);
    messages.addMessage(ChatMessage(
      id: 3,
      text: 'Friday',
      role: MessageRole.assistant,
      contentType: MessageContentType.askUserQuestionResult,
      payloadJson: const {
        'agentTurnId': 9,
        'submittedAnswers': {
          'answersByQuestionId': {'day': 'Friday'}
        },
      },
    ));
    expect(container.read(activeAskUserQuestionMessageProvider), isNull);
    stream.replaceSnapshot(streamingTimelinePreview('after'));
    expect(container.read(activeAskUserQuestionMessageProvider), isNull);
    expect(current().map((b) => b.text), contains('after'));
    expect(
        current()
            .singleWhere((b) => b.askUserQuestionResponse != null)
            .askUserQuestionResponse!
            .answersByQuestionId['day'],
        'Friday');
    expect(blocks.builds, 2);
  });

  test('mixed live snapshots match a fresh history projection at each step',
      () {
    final history = [ChatMessage(id: 1, text: 'chart', role: MessageRole.user)];
    container.read(selectedMessagesNotifierProvider).setMessages(history);
    final stream =
        container.read(selectedRuntimeStreamingPreviewNotifierProvider);
    final fresh = ChatTimelineProjectionService();
    final source = streamingTimelinePreview('description').messages.single;
    final text = source.blocks.single;
    final thinking = text.copyWith(
      contentBlockId: 'reason',
      blockType: StreamingContentBlockType.thinking,
      text: 'first',
    );
    RuntimeStreamingPreviewBlock html(String label) => text.copyWith(
          contentBlockId: 'chart',
          blockType: StreamingContentBlockType.toolUse,
          toolUseId: 'call',
          toolName: 'create_visualization',
          text:
              '{"id":"card","type":"html","title":"Demo","source":"<div>$label</div>',
        );
    Object visible(AssistantTurnBlock b) => (
          b.id,
          b.logicalId,
          b.turnId,
          b.type,
          b.text,
          b.reasoningText,
          b.sequence,
          b.artifactProjection?.source,
          b.artifactProjection?.providerCallId,
        );
    for (final parts in <List<RuntimeStreamingPreviewBlock>>[
      [thinking],
      [thinking.copyWith(text: 'second')],
      [html('one')],
      [html('two')], // Same identities and markup boundary, different pixels.
      [html('three'), thinking, text],
      [html('four'), thinking.copyWith(text: 'done'), text],
      [html('five').copyWith(toolUseId: 'another'), text],
      [text],
      [],
    ]) {
      final preview = RuntimeStreamingPreviewState(messages: [
        source.copyWith(blocks: parts),
      ]);
      stream.replaceSnapshot(preview);
      final expected = fresh.build(
        groupId: 1,
        messages: history,
        runtimePreviewState: preview,
      );
      expect(current().map(visible), expected.assistantBlocks.map(visible));
    }
    expect(blocks.builds, 1);
  });

  test(
      'a completed artifact keeps its preview order and source on late updates',
      () {
    final messages = container.read(selectedMessagesNotifierProvider);
    final stream =
        container.read(selectedRuntimeStreamingPreviewNotifierProvider);
    messages.setMessages(
        [ChatMessage(id: 1, text: 'chart', role: MessageRole.user)]);
    final at = DateTime.utc(2026, 1, 2);
    RuntimeStreamingPreviewState preview(String text) {
      final source = streamingTimelinePreview(text).messages.single;
      return RuntimeStreamingPreviewState(messages: [
        source.copyWith(blocks: [
          RuntimeStreamingPreviewBlock(
            contentBlockId: 'html',
            blockType: StreamingContentBlockType.toolUse,
            toolName: 'create_visualization',
            toolUseId: 'chart',
            text:
                '{"id":"chart","type":"html","title":"Demo","source":"<div>$text</div>"}',
            createdAt: at.subtract(const Duration(seconds: 1)),
            updatedAt: at,
          ),
          ...source.blocks,
        ]),
      ]);
    }

    stream.replaceSnapshot(preview('one'));
    final initial = current().first;
    expect(initial.artifactProjection?.isRuntimePreview, isTrue);
    stream.replaceSnapshot(preview('two'));
    expect(current().first.text, '<div>two</div>');
    expect(current().last.text, 'two');
    messages.addMessage(ChatMessage(
      id: 2,
      text: 'ready',
      role: MessageRole.assistant,
      contentType: MessageContentType.toolResult,
      payloadJson: const {
        'toolName': 'create_visualization',
        'status': 'success',
        'providerCallId': 'chart',
        'data': {
          'artifactId': 'chart',
          'sourcePath': 'saved.html',
          'type': 'html'
        },
      },
    ));
    for (final text in ['three', 'four']) {
      stream.replaceSnapshot(preview(text));
      final artifact =
          current().singleWhere((b) => b.artifactProjection != null);
      expect(artifact.text, '<div>saved.html</div>');
      expect(artifact.createdAt, initial.createdAt);
      expect(current().map((b) => b.text), contains(text));
    }
    expect(files.reads, 1);
  });
}

class _CountingAnchors extends ChatTimelineOrderAnchorStore {
  int layouts = 0;

  @override
  void retainLogicalIds(Set<String> logicalIds) {
    if (logicalIds.isNotEmpty) layouts++;
    super.retainLogicalIds(logicalIds);
  }
}

class _CountingBlocks extends ChatBlockBuilder {
  int builds = 0;

  @override
  List<AssistantTurnBlock> buildAssistantBlocks({
    required List<ChatMessage> messages,
    int? groupId,
  }) {
    builds++;
    return super.buildAssistantBlocks(messages: messages, groupId: groupId);
  }
}

class _ArtifactFiles extends ArtifactFileStorageService {
  _ArtifactFiles() : super(rootDirectory: Directory.systemTemp);
  int reads = 0;

  @override
  String readArtifactSourceSync(String relativePath) {
    reads++;
    return '<div>$relativePath</div>';
  }
}
