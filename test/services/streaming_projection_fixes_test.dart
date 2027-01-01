@Tags(['unit'])
library;

import 'package:ai_chat/controllers/agent_event_processor.dart';
import 'package:ai_chat/models/chat/runtime_streaming_preview_state.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/llm/streaming_message_event.dart';
import 'package:ai_chat/providers/chat_dependency_providers.dart';
import 'package:ai_chat/providers/chat_send_state_providers.dart';
import 'package:ai_chat/providers/chat_ui_providers.dart';
import 'package:ai_chat/services/agent_run_manager.dart';
import 'package:ai_chat/services/chat_timeline_order_anchor_store.dart';
import 'package:ai_chat/services/chat_timeline_projection_service.dart';
import 'package:ai_chat/services/runtime_streaming_preview_projector.dart';
import 'package:ai_chat/storage/web_chat_storage.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Streaming & timeline projection fixes', () {
    test(
        'TurnProjectionDispatcher.clearRuntimePreview ignores stale turnId/runId',
        () async {
      final runManager = AgentRunManager();
      final container = ProviderContainer(
        overrides: [
          agentRunManagerProvider.overrideWithValue(runManager),
        ],
      );
      addTearDown(container.dispose);

      const groupId = 7;
      final dispatcher =
          container.read(turnProjectionDispatcherProvider(groupId));

      // Publish preview events for newer turnId=200.
      final run2 = runManager.start(
        groupId: groupId,
        execute: (run) async {
          run.bindTurn(200);
          return AgentRunOutcome.completed;
        },
      )!;
      await dispatcher.dispatchPreviewEvent(
        const StreamingContentBlockDeltaEvent(
          messageId: 'm_new',
          contentBlockId: 'b_new',
          deltaType: StreamingContentDeltaType.text,
          value: 'newer reply',
          runtimeMetadata: {'streamTurnId': '200'},
        ),
        runId: run2.runId,
      );

      // Stale dispose from an older turn (turnId=100, runId=run2.runId - 1)
      // must NOT wipe turn 200's preview.
      await dispatcher.clearRuntimePreview(
        turnId: 100,
        runId: run2.runId - 1,
      );
      final preview =
          container.read(runtimeStreamingPreviewForGroupProvider(groupId));
      expect(preview.messages, hasLength(1));
      expect(preview.messages.single.blocks.single.text, 'newer reply');

      // Matching turnId=200 clears it once run finishes.
      await run2.done;
      await dispatcher.clearRuntimePreview(turnId: 200, runId: run2.runId);
      expect(
        container.read(runtimeStreamingPreviewForGroupProvider(groupId)).isEmpty,
        isTrue,
      );
    });

    test(
        'RuntimeStreamingPreviewProjector buffers deltas without O(n^2) concat and preserves unchanged block identity',
        () {
      final projector = RuntimeStreamingPreviewProjector();
      final t0 = DateTime(2026, 1, 1);

      projector.consume(
        const StreamingContentBlockStartEvent(
          messageId: 'm1',
          contentBlockId: 'b_think',
          blockType: StreamingContentBlockType.thinking,
        ),
        now: t0,
      );
      projector.consume(
        const StreamingContentBlockDeltaEvent(
          messageId: 'm1',
          contentBlockId: 'b_think',
          deltaType: StreamingContentDeltaType.thinking,
          value: 'thought',
        ),
        now: t0,
      );
      final state1 = projector.currentState();
      final thinkingBlock1 = state1.messages.single.blocks.single;

      // Signature delta on a thinking block keeps state intact without
      // corrupting text or misclassifying block type.
      projector.consume(
        const StreamingContentBlockDeltaEvent(
          messageId: 'm1',
          contentBlockId: 'b_think',
          deltaType: StreamingContentDeltaType.signature,
          value: 'sig_abc',
        ),
        now: t0,
      );

      for (var i = 0; i < 500; i++) {
        projector.consume(
          const StreamingContentBlockDeltaEvent(
            messageId: 'm1',
            contentBlockId: 'b_text',
            deltaType: StreamingContentDeltaType.text,
            value: 'x',
          ),
          now: t0,
        );
      }

      final state2 = projector.currentState();
      expect(state2.messages.single.blocks, hasLength(2));
      expect(identical(state2.messages.single.blocks[0], thinkingBlock1), isTrue);
      expect(state2.messages.single.blocks[1].text.length, 500);
    });

    test(
        'ChatTimelineProjectionService assigns monotonic sequences across multiple runtime preview messages',
        () {
      final service = ChatTimelineProjectionService();
      final t0 = DateTime(2026, 1, 1, 12, 0, 0);
      final previewState = RuntimeStreamingPreviewState(
        messages: [
          RuntimeStreamingPreviewMessage(
            messageId: 'msg_1',
            createdAt: t0,
            updatedAt: t0,
            blocks: [
              RuntimeStreamingPreviewBlock(
                contentBlockId: 'b1',
                blockType: StreamingContentBlockType.text,
                createdAt: t0,
                updatedAt: t0,
                text: 'First chunk',
              ),
            ],
          ),
          RuntimeStreamingPreviewMessage(
            messageId: 'msg_2',
            createdAt: t0.add(const Duration(seconds: 1)),
            updatedAt: t0.add(const Duration(seconds: 1)),
            blocks: [
              RuntimeStreamingPreviewBlock(
                contentBlockId: 'b2',
                blockType: StreamingContentBlockType.text,
                createdAt: t0.add(const Duration(seconds: 1)),
                updatedAt: t0.add(const Duration(seconds: 1)),
                text: 'Second chunk',
              ),
            ],
          ),
        ],
      );

      final projection = service.build(
        messages: const [],
        groupId: 1,
        runtimePreviewState: previewState,
      );
      expect(projection.assistantBlocks, hasLength(2));
      expect(
        projection.assistantBlocks[1].sequence,
        greaterThan(projection.assistantBlocks[0].sequence),
      );
    });

    test('ChatTimelineOrderAnchorStore exposes public ChatTimelineOrderAnchor',
        () {
      final store = ChatTimelineOrderAnchorStore();
      final ChatTimelineOrderAnchor anchor = store.remember(
        logicalId: 'block-1',
        anchorMicros: 1234,
        sequence: 5,
      );
      expect(anchor.anchorMicros, 1234);
      expect(anchor.sequence, 5);
    });

    test(
        'AgentEventProcessor persists full accumulated tool_use reasoning across deltas',
        () async {
      final storage = WebChatStorage.inMemory();
      final groupId = await storage.insertGroup(ChatGroup(title: 'Reasoning'));
      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(storage),
        ],
      );
      addTearDown(container.dispose);

      late AgentEventProcessor processor;
      final provider = Provider<AgentEventProcessor>((ref) {
        return AgentEventProcessor(
          ref: ref,
          groupId: groupId,
          traceTurnId: 'trace-1',
          agentTurnId: 1,
        );
      });
      processor = container.read(provider);
      addTearDown(() => processor.dispose());

      await processor.handle(ChatEvent(
        turnId: 1,
        groupId: groupId,
        sequence: 1,
        eventType: ChatEventType.assistantReasoningDelta,
        content: 'Part 1. ',
        payloadJson: const {'scope': 'tool_use', 'logicalId': 'r_1'},
      ));
      await processor.handle(ChatEvent(
        turnId: 1,
        groupId: groupId,
        sequence: 2,
        eventType: ChatEventType.assistantReasoningDelta,
        content: 'Part 2.',
        payloadJson: const {'scope': 'tool_use', 'logicalId': 'r_1'},
      ));

      final storedMessages = await storage.getMessagesByGroup(groupId);
      expect(storedMessages, hasLength(1));
      expect(storedMessages.single.reasoningContent, 'Part 1. Part 2.');
    });
  });
}
