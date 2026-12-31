import 'dart:async';

import 'package:ai_chat/models/chat/runtime_streaming_preview_state.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/debug/streaming_trace_snapshot.dart';
import 'package:ai_chat/models/chat/active_turn_status_presentation.dart';
import 'package:ai_chat/models/llm/streaming_message_event.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/models/tool/tool_invocation.dart';
import 'package:ai_chat/providers/chat_collection_providers.dart';
import 'package:ai_chat/providers/chat_ui_providers.dart';
import 'package:ai_chat/providers/streaming_trace_providers.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('chat ui providers', () {
    test('默认 UI 状态符合聊天页预期', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      expect(container.read(hasMoreMessagesProvider), isTrue);
      expect(container.read(isLoadingMoreProvider), isFalse);
      expect(container.read(isInitializingProvider), isTrue);
    });

    test('controller providers expose Flutter controllers', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      expect(container.read(scrollControllerProvider), isA<ScrollController>());
      expect(
        container.read(textControllerProvider),
        isA<TextEditingController>(),
      );
      expect(container.read(focusNodeProvider), isA<FocusNode>());
    });

    test(
        'activePendingToolConfirmationProvider returns latest unresolved confirmation',
        () {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      container.read(selectedMessagesNotifierProvider).setMessages([
        ChatMessage(
          id: 1,
          text: '旧确认',
          role: MessageRole.assistant,
          contentType: MessageContentType.actionConfirmation,
          payloadJson: const ToolInvocation(
            toolName: 'Write',
            arguments: {'file_path': 'a.txt'},
            status: ToolInvocationStatus.awaitingConfirmation,
            summary: '准备写入 a.txt',
            requiresConfirmation: true,
          ).toJson(),
        ),
        ChatMessage(
          id: 2,
          text: '最新确认',
          role: MessageRole.assistant,
          contentType: MessageContentType.actionConfirmation,
          payloadJson: const ToolInvocation(
            toolName: 'Edit',
            arguments: {'file_path': 'b.txt'},
            status: ToolInvocationStatus.awaitingConfirmation,
            summary: '准备编辑 b.txt',
            requiresConfirmation: true,
          ).toJson(),
        ),
      ]);

      final pending = container.read(activePendingToolConfirmationProvider);

      expect(pending, isNotNull);
      expect(pending!.message.id, 2);
      expect(pending.invocation.toolName, 'Edit');
    });

    test('activePendingToolConfirmationProvider ignores resolved messages', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      container.read(selectedMessagesNotifierProvider).setMessages([
        ChatMessage(
          id: 1,
          text: '已运行',
          role: MessageRole.assistant,
          contentType: MessageContentType.toolInvocation,
          payloadJson: const ToolInvocation(
            toolName: 'Write',
            arguments: {'file_path': 'a.txt'},
            status: ToolInvocationStatus.running,
            summary: '正在写入 a.txt',
            requiresConfirmation: false,
          ).toJson(),
        ),
        ChatMessage(
          id: 2,
          text: '已取消',
          role: MessageRole.assistant,
          contentType: MessageContentType.plainText,
        ),
      ]);

      expect(container.read(activePendingToolConfirmationProvider), isNull);
    });

    test('activeAskUserQuestionMessageProvider reads projection snapshot', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      container.read(selectedMessagesNotifierProvider).setMessages([
        ChatMessage(
          id: 11,
          text: '旧问题',
          role: MessageRole.assistant,
          contentType: MessageContentType.askUserQuestionPrompt,
          payloadJson: const {
            'type': 'prompt',
            'agentTurnId': 41,
            'status': 'awaitingResponse',
            'questions': [
              {
                'id': 'old_question',
                'header': 'Old',
                'question': '旧问题',
                'options': [
                  {'label': 'A', 'description': 'old'},
                ],
              },
            ],
          },
        ),
        ChatMessage(
          id: 12,
          text: '新问题',
          role: MessageRole.assistant,
          contentType: MessageContentType.askUserQuestionPrompt,
          payloadJson: const {
            'type': 'prompt',
            'agentTurnId': 42,
            'status': 'awaitingResponse',
            'questions': [
              {
                'id': 'new_question',
                'header': 'New',
                'question': '新问题',
                'options': [
                  {'label': 'B', 'description': 'new'},
                ],
              },
            ],
          },
        ),
      ]);

      final active = container.read(activeAskUserQuestionMessageProvider);

      expect(active, isNotNull);
      expect(active!.id, 12);
      expect(
        container
            .read(chatTimelineProjectionProvider)
            .activeAskUserQuestionMessage
            ?.id,
        12,
      );
    });

    test('timeline projection provider reads runtime preview state', () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      container.read(selectedMessagesNotifierProvider).setMessages([
        ChatMessage(
          id: 30,
          text: '做个 artifact',
          role: MessageRole.user,
        ),
      ]);

      final notifier =
          container.read(selectedRuntimeStreamingPreviewNotifierProvider);
      notifier.publish(
        const StreamingMessageStartEvent(messageId: 'preview_1'),
      );
      notifier.publish(
        const StreamingContentBlockStartEvent(
          messageId: 'preview_1',
          contentBlockId: 'preview_1:tool:call_1',
          blockType: StreamingContentBlockType.toolUse,
          toolUseId: 'call_1',
          toolName: 'create_visualization',
        ),
      );
      notifier.publish(
        const StreamingContentBlockDeltaEvent(
          messageId: 'preview_1',
          contentBlockId: 'preview_1:tool:call_1',
          deltaType: StreamingContentDeltaType.inputJson,
          value:
              '{"id":"demo","type":"html","title":"Demo","source":"<div>Hello</div>"}',
        ),
      );

      final projection = await _waitForProviderState(
        container,
        chatTimelineProjectionProvider,
        (projection) =>
            projection.runtimePreviewState.messages.length == 1 &&
            projection.assistantBlocks.any(
              (block) => block.payload?['isRuntimePreview'] == true,
            ),
      );
      expect(projection.runtimePreviewState.messages, hasLength(1));
      expect(
        projection.assistantBlocks.any(
          (block) => block.payload?['isRuntimePreview'] == true,
        ),
        isTrue,
      );
    });

    test('streaming application markup cannot create or rebuild a chat row',
        () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier =
          container.read(selectedRuntimeStreamingPreviewNotifierProvider);
      final time = DateTime(2026);
      void publish(String text, {bool done = false}) {
        notifier.replaceSnapshot(RuntimeStreamingPreviewState(messages: [
          RuntimeStreamingPreviewMessage(
            messageId: 'answer',
            createdAt: time,
            updatedAt: time,
            blocks: [
              RuntimeStreamingPreviewBlock(
                contentBlockId: 'application',
                blockType: StreamingContentBlockType.toolUse,
                toolName: 'create_application',
                text: text,
                isCompleted: done,
                createdAt: time,
                updatedAt: time,
              ),
            ],
          ),
        ]));
      }

      publish('');
      final first = container.read(chatTimelineProjectionProvider);
      expect(first.assistantBlocks, isEmpty);
      const arguments =
          '{"title":"Demo","type":"html","source":"<p>Ready</p>"}';
      publish(arguments);
      expect(container.read(chatTimelineProjectionProvider), same(first));
      publish(arguments, done: true);
      final done = container.read(chatTimelineProjectionProvider);
      expect(done, isNot(same(first)));
      expect(done.assistantBlocks, isEmpty);
    });

    test('HTML updates the timeline before JSON closes and skips script deltas',
        () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      container.read(selectedMessagesNotifierProvider).setMessages([
        ChatMessage(id: 30, text: '画图', role: MessageRole.user),
      ]);
      final notifier =
          container.read(selectedRuntimeStreamingPreviewNotifierProvider);
      notifier.publish(const StreamingMessageStartEvent(messageId: 'm'));
      notifier.publish(const StreamingContentBlockStartEvent(
        messageId: 'm',
        contentBlockId: 'm:tool:c',
        blockType: StreamingContentBlockType.toolUse,
        toolUseId: 'c',
        toolName: 'create_visualization',
      ));
      var expectedText = '';
      Future<void> append(String value) async {
        expectedText += value;
        notifier.publish(StreamingContentBlockDeltaEvent(
          messageId: 'm',
          contentBlockId: 'm:tool:c',
          deltaType: StreamingContentDeltaType.inputJson,
          value: value,
        ));
        await _waitForProviderState(
          container,
          runtimeStreamingPreviewStateProvider,
          (state) =>
              state.messages.isNotEmpty &&
              state.messages.single.blocks.isNotEmpty &&
              state.messages.single.blocks.single.text == expectedText,
        );
      }

      await append(
          '{"id":"diagram","type":"html","title":"Demo","source":"<div>');
      final first = container.read(chatTimelineProjectionProvider);
      await append('first</div>');
      final visible = container.read(chatTimelineProjectionProvider);
      expect(visible, isNot(same(first)));
      expect(visible.assistantBlocks.single.artifactProjection?.source,
          '<div>first</div>');
      await append('<script>const starts = 1;');
      await append('if (starts > 0) {');
      expect(container.read(chatTimelineProjectionProvider), same(visible));
      expect(
          container
              .read(runtimeStreamingPreviewStateProvider)
              .messages
              .single
              .blocks
              .single
              .text,
          endsWith('if (starts > 0) {'));
    });

    test('reading timeline projection does not mutate streaming trace state',
        () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      container.read(selectedMessagesNotifierProvider).setMessages([
        ChatMessage(
          id: 30,
          text: '做个 artifact',
          role: MessageRole.user,
        ),
      ]);

      final notifier =
          container.read(selectedRuntimeStreamingPreviewNotifierProvider);
      notifier.publish(
        const StreamingMessageStartEvent(
          messageId: 'preview_trace_1',
          runtimeMetadata: {
            'streamTraceId': 'trace_1',
            'streamTurnId': 'turn_1',
          },
        ),
      );
      notifier.publish(
        const StreamingContentBlockStartEvent(
          messageId: 'preview_trace_1',
          contentBlockId: 'preview_trace_1:text',
          blockType: StreamingContentBlockType.text,
          runtimeMetadata: {
            'streamTraceId': 'trace_1',
            'streamTurnId': 'turn_1',
          },
        ),
      );
      notifier.publish(
        const StreamingContentBlockDeltaEvent(
          messageId: 'preview_trace_1',
          contentBlockId: 'preview_trace_1:text',
          deltaType: StreamingContentDeltaType.text,
          value: 'hello',
          runtimeMetadata: {
            'streamTraceId': 'trace_1',
            'streamTurnId': 'turn_1',
          },
        ),
      );

      await _waitForProviderState(
        container,
        runtimeStreamingPreviewStateProvider,
        (state) =>
            state.messages.isNotEmpty &&
            state.messages.single.blocks.isNotEmpty &&
            state.messages.single.blocks.single.text == 'hello',
      );
      await pumpEventQueue();

      expect(container.read(streamingTraceSnapshotProvider), isNotNull);

      container.read(selectedStreamingTraceNotifierProvider).clear();
      expect(container.read(streamingTraceSnapshotProvider), isNull);

      container.read(chatTimelineProjectionProvider);

      expect(
        container.read(streamingTraceSnapshotProvider),
        isNull,
        reason:
            'Projection reads should stay pure and avoid mutating trace state during provider build.',
      );
    });

    test(
        'runtime preview consumes deltas immediately within publish throttle window',
        () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final notifier =
          container.read(selectedRuntimeStreamingPreviewNotifierProvider);

      notifier.publish(
        const StreamingMessageStartEvent(messageId: 'preview_2'),
      );
      notifier.publish(
        const StreamingContentBlockStartEvent(
          messageId: 'preview_2',
          contentBlockId: 'preview_2:tool:call_2',
          blockType: StreamingContentBlockType.toolUse,
          toolUseId: 'call_2',
          toolName: 'create_visualization',
        ),
      );
      notifier.publish(
        const StreamingContentBlockDeltaEvent(
          messageId: 'preview_2',
          contentBlockId: 'preview_2:tool:call_2',
          deltaType: StreamingContentDeltaType.inputJson,
          value: '{"source":"<div>Hello',
        ),
      );

      await pumpEventQueue();

      notifier.publish(
        const StreamingContentBlockDeltaEvent(
          messageId: 'preview_2',
          contentBlockId: 'preview_2:tool:call_2',
          deltaType: StreamingContentDeltaType.inputJson,
          value: ' world</div>"}',
        ),
      );

      final state = await _waitForProviderState(
        container,
        runtimeStreamingPreviewStateProvider,
        (preview) =>
            preview.messages.isNotEmpty &&
            preview.messages.single.blocks.isNotEmpty &&
            preview.messages.single.blocks.single.text.contains('</div>'),
      );
      expect(state.messages, hasLength(1));
      expect(state.messages.single.blocks, hasLength(1));
      expect(
        state.messages.single.blocks.single.text,
        '{"source":"<div>Hello world</div>"}',
      );
    });

    test(
        'runtime tool-use preview records slow tool streaming stages for trace aggregation',
        () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final notifier =
          container.read(selectedRuntimeStreamingPreviewNotifierProvider);

      notifier.publish(
        const StreamingMessageStartEvent(
          messageId: 'preview_tool_trace_1',
          runtimeMetadata: {
            'streamTraceId': 'trace_tool_1',
            'streamTurnId': 'turn_tool_1',
          },
        ),
      );
      notifier.publish(
        const StreamingContentBlockStartEvent(
          messageId: 'preview_tool_trace_1',
          contentBlockId: 'preview_tool_trace_1:tool:call_tool_1',
          blockType: StreamingContentBlockType.toolUse,
          toolUseId: 'call_tool_1',
          toolName: 'create_visualization',
          runtimeMetadata: {
            'streamTraceId': 'trace_tool_1',
            'streamTurnId': 'turn_tool_1',
          },
        ),
      );
      notifier.publish(
        const StreamingContentBlockDeltaEvent(
          messageId: 'preview_tool_trace_1',
          contentBlockId: 'preview_tool_trace_1:tool:call_tool_1',
          deltaType: StreamingContentDeltaType.inputJson,
          value: '{"source":"<div>Hello</div>"}',
          runtimeMetadata: {
            'streamTraceId': 'trace_tool_1',
            'streamTurnId': 'turn_tool_1',
          },
        ),
      );
      await _waitForProviderState(
        container,
        runtimeStreamingPreviewStateProvider,
        (preview) =>
            preview.messages.isNotEmpty &&
            preview.messages.single.blocks.isNotEmpty &&
            preview.messages.single.blocks.single.text ==
                '{"source":"<div>Hello</div>"}',
      );
      notifier.publish(
        const StreamingContentBlockStopEvent(
          messageId: 'preview_tool_trace_1',
          contentBlockId: 'preview_tool_trace_1:tool:call_tool_1',
          runtimeMetadata: {
            'streamTraceId': 'trace_tool_1',
            'streamTurnId': 'turn_tool_1',
          },
        ),
      );

      final snapshot = await _waitForProviderState(
        container,
        streamingTraceSnapshotProvider,
        (trace) =>
            trace != null &&
            trace.entries.any(
              (entry) =>
                  entry.stage == StreamingTraceStage.toolCallStreamCompleted,
            ),
      );
      expect(snapshot, isNotNull);
      expect(
        snapshot!.entries.map((entry) => entry.stage),
        containsAllInOrder([
          StreamingTraceStage.toolCallStreamStarted,
          StreamingTraceStage.toolCallStreamCompleted,
        ]),
      );
      expect(
        snapshot.entries
            .where(
              (entry) =>
                  entry.stage == StreamingTraceStage.toolCallStreamStarted ||
                  entry.stage == StreamingTraceStage.toolCallStreamCompleted,
            )
            .every((entry) => entry.details['toolName'] == 'create_visualization'),
        isTrue,
      );
    });

    test('floating visibility stays visible during active-status handoff', () {
      final statusProvider = StateProvider<ActiveTurnStatusPresentation?>(
        (ref) => const ActiveTurnStatusPresentation(
          phase: ActiveTurnStatusPhase.executingTool,
          text: '正在联网搜索',
          turnId: 'turn-b',
          sourceKind: ActiveTurnStatusSourceKind.toolEvent,
          allowFloating: true,
        ),
      );
      final container = ProviderContainer(
        overrides: [
          activeTurnStatusPresentationProvider.overrideWith(
            (ref) => ref.watch(statusProvider),
          ),
          activeTurnStatusFloatingStateProvider.overrideWith(
            (ref) => const ActiveTurnStatusFloatingState(
              turnId: 'turn-a',
              isFloating: true,
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      expect(
          container.read(activeTurnStatusFloatingVisibilityProvider), isTrue);
    });

    test('floating visibility remains visible during exit grace window', () {
      final statusProvider = StateProvider<ActiveTurnStatusPresentation?>(
        (ref) => const ActiveTurnStatusPresentation(
          phase: ActiveTurnStatusPhase.streamingResponse,
          text: '正在生成回复',
          turnId: 'turn-grace',
          sourceKind: ActiveTurnStatusSourceKind.sendPhaseFallback,
          allowFloating: true,
        ),
      );
      final container = ProviderContainer(
        overrides: [
          activeTurnStatusPresentationProvider.overrideWith(
            (ref) => ref.watch(statusProvider),
          ),
          activeTurnStatusFloatingStateProvider.overrideWith(
            (ref) => const ActiveTurnStatusFloatingState(
              turnId: 'turn-grace',
              isFloating: false,
              isInVisibilityGrace: true,
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      expect(
          container.read(activeTurnStatusFloatingVisibilityProvider), isTrue);
    });
  });
}

Future<T> _waitForProviderState<T>(
  ProviderContainer container,
  ProviderListenable<T> provider,
  bool Function(T value) predicate,
) async {
  final current = container.read(provider);
  if (predicate(current)) {
    return current;
  }
  final completer = Completer<T>();
  late final ProviderSubscription<T> subscription;
  subscription = container.listen<T>(
    provider,
    (_, next) {
      if (!completer.isCompleted && predicate(next)) {
        completer.complete(next);
      }
    },
  );
  try {
    return await completer.future.timeout(const Duration(seconds: 5));
  } finally {
    subscription.close();
  }
}
