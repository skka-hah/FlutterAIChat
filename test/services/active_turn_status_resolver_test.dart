import 'package:ai_chat/models/chat/active_turn_status_presentation.dart';
import 'package:ai_chat/models/chat/chat_timeline_projection.dart';
import 'package:ai_chat/models/chat/runtime_streaming_preview_state.dart';
import 'package:ai_chat/models/chat/tool_presentation_event.dart';
import 'package:ai_chat/models/chat/tool_workflow_step.dart';
import 'package:ai_chat/services/chat_timeline_projection_service.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/llm/streaming_message_event.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/models/tool/tool_invocation.dart';
import 'package:ai_chat/providers/chat_send_state_providers.dart';
import 'package:ai_chat/services/active_turn_status_resolver.dart';
import 'package:ai_chat/services/latest_message_running_status_resolver.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('ActiveTurnStatusResolver', () {
    const resolver = ActiveTurnStatusResolver();

    test('only an active thinking block shows the thinking phase', () {
      final now = DateTime(2026);
      ActiveTurnStatusPresentation? resolve(StreamingContentBlockType type,
              {bool done = false}) =>
          resolver.resolve(
            projection: ChatTimelineProjection(
              runtimePreviewState: RuntimeStreamingPreviewState(messages: [
                RuntimeStreamingPreviewMessage(
                  messageId: 'answer',
                  createdAt: now,
                  updatedAt: now,
                  blocks: [
                    RuntimeStreamingPreviewBlock(
                      contentBlockId: 'block',
                      blockType: type,
                      createdAt: now,
                      updatedAt: now,
                      isCompleted: done,
                    )
                  ],
                ),
              ]),
            ),
            sendState: const ChatSendState(
              phase: ChatSendPhase.streamingResponse,
              isGenerating: true,
            ),
          );
      expect(resolve(StreamingContentBlockType.thinking)?.text, '正在思考');
      expect(resolve(StreamingContentBlockType.thinking, done: true)?.phase,
          ActiveTurnStatusPhase.streamingResponse);
      expect(resolve(StreamingContentBlockType.text)?.text, '正在生成回复');
    });

    test('only live artifact arguments describe the visual being generated',
        () {
      final start = DateTime(2026, 6, 8, 12);
      final update = start.add(const Duration(seconds: 15));
      ActiveTurnStatusPresentation? resolve({
        String type = 'html',
        String tool = 'create_visualization',
        bool blockDone = false,
        bool messageDone = false,
        bool withProjection = true,
      }) {
        final preview = RuntimeStreamingPreviewState(messages: [
          RuntimeStreamingPreviewMessage(
            messageId: 'answer',
            createdAt: start.subtract(const Duration(seconds: 2)),
            updatedAt: update,
            isCompleted: messageDone,
            blocks: [
              RuntimeStreamingPreviewBlock(
                contentBlockId: 'visual',
                blockType: StreamingContentBlockType.toolUse,
                toolName: tool,
                toolUseId: 'call-1',
                text: '{"type":"$type","title":"Overview","source":"',
                createdAt: start,
                updatedAt: update,
                isCompleted: blockDone,
              ),
            ],
          ),
        ]);
        return resolver.resolve(
          projection: withProjection
              ? ChatTimelineProjectionService()
                  .build(messages: const [], runtimePreviewState: preview)
              : ChatTimelineProjection(runtimePreviewState: preview),
          sendState: const ChatSendState(
            phase: ChatSendPhase.streamingResponse,
            isGenerating: true,
          ),
        );
      }

      final html = resolve()!;
      expect(html.phase, ActiveTurnStatusPhase.streamingResponse);
      expect(html.sourceKind, ActiveTurnStatusSourceKind.runtimePreview);
      expect(html.toolName, 'create_visualization');
      expect(html.text, '正在生成页面');
      expect(html.startedAt, start);
      expect(html.allowFloating, isTrue);
      expect(resolve(type: 'svg')?.text, '正在绘制图形');
      expect(resolve(withProjection: false)?.text, '正在生成可视化');
      final application = resolve(tool: 'create_application')!;
      expect(application.text, '正在创建应用');
      expect(application.toolName, 'create_application');
      expect(application.startedAt, start);
      expect(application.lastProgressAt, update);
      expect(application.receivedCharacters, greaterThan(0));
      for (final other in [
        resolve(tool: 'create_application__guideline'),
        resolve(tool: 'create_application', messageDone: true),
        resolve(tool: 'create_application', blockDone: true),
        resolve(tool: 'create_visualization__guideline'),
        resolve(blockDone: true),
        resolve(messageDone: true),
      ]) {
        expect(other?.text, '正在生成回复');
        expect(other?.toolName, isNull);
        expect(other?.startedAt, isNull);
      }
    });

    test('interrupted drawing stops without masking the next turn', () {
      final projection = ChatTimelineProjectionService().build(messages: [
        ChatMessage(id: 1, role: MessageRole.user, text: '图标'),
        ChatMessage(
            id: 2,
            role: MessageRole.assistant,
            text: '生成图片',
            contentType: MessageContentType.toolInvocation,
            payloadJson: const {
              'toolName': 'generate_image',
              'status': 'running',
              'arguments': {'size': '1024x1024'},
              'summary': '生成图片'
            }),
        ChatMessage(
            id: 3,
            role: MessageRole.assistant,
            status: MessageStatus.interrupted,
            text: '中断'),
        ChatMessage(id: 4, role: MessageRole.user, text: '新问题'),
      ]);
      final step = projection.assistantBlocks
          .expand((block) => block.workflowSteps ?? const <ToolWorkflowStep>[])
          .single;
      expect(step.status, ToolWorkflowStepStatus.cancelled);
      expect(step.details['size'], '1024x1024');
      expect(projection.toolPresentationEvents.single.phase,
          ToolPresentationEventPhase.running);
      final status = resolver.resolve(
          projection: projection,
          sendState: const ChatSendState(
              phase: ChatSendPhase.preparing, isGenerating: true));
      expect(status?.phase, ActiveTurnStatusPhase.planning);
    });

    test('unchanged streaming status keeps its value across text deltas', () {
      ActiveTurnStatusPresentation status(String turnId, String text) =>
          ActiveTurnStatusPresentation(
            phase: ActiveTurnStatusPhase.streamingResponse,
            text: text,
            turnId: turnId,
            sourceKind: ActiveTurnStatusSourceKind.runtimePreview,
            allowFloating: true,
          );

      final replies = {status('a', '生成中'), status('a', '生成中')};
      expect(replies, hasLength(1));
      expect(replies, isNot(contains(status('b', '生成中'))));
      expect(replies, isNot(contains(status('a', '已完成'))));
    });

    test('confirmation status wins over tool and streaming phases', () {
      final confirmationMessage = ChatMessage(
        id: 41,
        text: '准备执行工具',
        role: MessageRole.assistant,
        status: MessageStatus.completed,
        contentType: MessageContentType.actionConfirmation,
      );
      const invocation = ToolInvocation(
        toolName: 'Write',
        arguments: {'file_path': '/workspaces/bound/doc/notes.txt'},
        status: ToolInvocationStatus.awaitingConfirmation,
        summary: '准备写入文件 /workspaces/bound/doc/notes.txt',
        requiresConfirmation: true,
      );
      final runningToolEvent = ToolPresentationEvent(
        toolName: 'web_search',
        phase: ToolPresentationEventPhase.running,
        turnId: 'turn-1',
        sourceContentType: MessageContentType.toolInvocation,
        timestamp: DateTime(2026, 5, 31, 10, 0, 1),
      );
      final previewState = RuntimeStreamingPreviewState(
        messages: [
          RuntimeStreamingPreviewMessage(
            messageId: 'preview-1',
            createdAt: DateTime(2026, 5, 31, 10, 0, 0),
            updatedAt: DateTime(2026, 5, 31, 10, 0, 2),
            blocks: [
              RuntimeStreamingPreviewBlock(
                contentBlockId: 'preview-1:text',
                blockType: StreamingContentBlockType.text,
                createdAt: DateTime(2026, 5, 31, 10, 0, 0),
                updatedAt: DateTime(2026, 5, 31, 10, 0, 2),
                text: '正在输出正文',
              ),
            ],
          ),
        ],
      );

      final status = resolver.resolve(
        projection: ChatTimelineProjection(
          pendingToolConfirmation: ProjectedPendingToolConfirmation(
            message: confirmationMessage,
            invocation: invocation,
          ),
          toolPresentationEvents: [runningToolEvent],
          runtimePreviewState: previewState,
        ),
        sendState: const ChatSendState(
          phase: ChatSendPhase.streamingResponse,
          isGenerating: true,
        ),
      );

      expect(status, isNotNull);
      expect(status?.phase, ActiveTurnStatusPhase.awaitingConfirmation);
      expect(status?.text, '准备写入文件 doc/notes.txt');
      expect(invocation.arguments['file_path'], '/workspaces/bound/doc/notes.txt');
    });

    test('image search has consistent status for the turn and message', () {
      final messages = [
        ChatMessage(id: 1, role: MessageRole.user, text: '找张海边日落的照片'),
        ChatMessage(
          id: 2,
          role: MessageRole.assistant,
          text: '搜索图片',
          contentType: MessageContentType.toolInvocation,
          payloadJson: const {
            'toolName': 'image_search',
            'status': 'running',
            'arguments': {'query': '海边日落'},
          },
        ),
      ];
      final status = resolver.resolve(
        projection: ChatTimelineProjectionService().build(messages: messages),
        sendState: const ChatSendState(
          phase: ChatSendPhase.executingTool,
          isGenerating: true,
        ),
      );
      final latest = const LatestMessageRunningStatusResolver().resolve(
        messages: messages,
        sendPhase: ChatSendPhase.executingTool,
      );
      expect(status?.text, '正在搜索图片');
      expect(latest?.text, status?.text);
    });

    test('running web_search maps to dedicated status copy', () {
      final status = resolver.resolve(
        projection: ChatTimelineProjection(
          toolPresentationEvents: [
            ToolPresentationEvent(
              toolName: 'web_search',
              phase: ToolPresentationEventPhase.running,
              turnId: 'turn-2',
              sourceContentType: MessageContentType.toolInvocation,
              sourceMessageId: 52,
              timestamp: DateTime(2026, 5, 31, 11, 0, 0),
            ),
          ],
        ),
        sendState: const ChatSendState(
          phase: ChatSendPhase.executingTool,
          isGenerating: false,
        ),
      );

      expect(status, isNotNull);
      expect(status?.phase, ActiveTurnStatusPhase.executingTool);
      expect(status?.toolName, 'web_search');
      expect(status?.text, '正在联网搜索');
    });

    test(
        'tool result without active streaming falls back to planning next step',
        () {
      final status = resolver.resolve(
        projection: ChatTimelineProjection(
          toolPresentationEvents: [
            ToolPresentationEvent(
              toolName: 'fetch_webpage',
              phase: ToolPresentationEventPhase.result,
              turnId: 'turn-3',
              sourceContentType: MessageContentType.toolResult,
              sourceMessageId: 63,
              timestamp: DateTime(2026, 5, 31, 12, 0, 0),
            ),
          ],
        ),
        sendState: const ChatSendState(
          phase: ChatSendPhase.preparing,
          isGenerating: false,
        ),
      );

      expect(status, isNotNull);
      expect(status?.phase, ActiveTurnStatusPhase.planning);
      expect(status?.text, '正在规划下一步');
    });

    test('waiting phases win over prior tool results', () {
      final projection = ChatTimelineProjection(
        toolPresentationEvents: [
          ToolPresentationEvent(
            toolName: 'fetch_webpage',
            phase: ToolPresentationEventPhase.result,
            turnId: 'turn-3',
            sourceContentType: MessageContentType.toolResult,
            sourceMessageId: 63,
            timestamp: DateTime(2026, 5, 31, 12),
          ),
        ],
      );
      ActiveTurnStatusPresentation? resolve(ChatSendPhase phase) =>
          resolver.resolve(
              projection: projection,
              sendState: ChatSendState(phase: phase, isGenerating: false));
      expect(resolve(ChatSendPhase.preparing)?.phase,
          ActiveTurnStatusPhase.planning);
      expect(
          resolve(ChatSendPhase.queued)?.phase, ActiveTurnStatusPhase.queued);
      expect(resolve(ChatSendPhase.queued)?.text, '等待执行额度');
      expect(resolve(ChatSendPhase.awaitingConfirmation)?.phase,
          ActiveTurnStatusPhase.awaitingConfirmation);
      expect(resolve(ChatSendPhase.awaitingConfirmation)?.text, '等待工具确认');
    });

    test('idle phase suppresses stale completed tool status', () {
      final status = resolver.resolve(
        projection: ChatTimelineProjection(
          toolPresentationEvents: [
            ToolPresentationEvent(
              toolName: 'create_visualization__guideline',
              phase: ToolPresentationEventPhase.result,
              turnId: 'turn-4',
              sourceContentType: MessageContentType.toolResult,
              sourceMessageId: 73,
              timestamp: DateTime(2026, 5, 31, 12, 30, 0),
            ),
          ],
        ),
        sendState: const ChatSendState(
          phase: ChatSendPhase.idle,
          isGenerating: false,
        ),
      );

      expect(status, isNull);
    });

    test('idle phase still surfaces explicit status override for testing', () {
      final status = resolver.resolve(
        projection: const ChatTimelineProjection(),
        sendState: const ChatSendState(
          phase: ChatSendPhase.idle,
          isGenerating: false,
          statusText: '测试边界状态',
        ),
      );

      expect(status, isNotNull);
      expect(status?.phase, ActiveTurnStatusPhase.idle);
      expect(status?.text, '测试边界状态');
      expect(status?.sourceKind, ActiveTurnStatusSourceKind.sendPhaseFallback);
    });

    test('transient send status override wins over planning copy', () {
      final status = resolver.resolve(
        projection: ChatTimelineProjection(
          toolPresentationEvents: [
            ToolPresentationEvent(
              toolName: 'web_search',
              phase: ToolPresentationEventPhase.proposed,
              turnId: 'turn-5',
              sourceContentType: MessageContentType.toolInvocation,
              sourceMessageId: 81,
              timestamp: DateTime(2026, 5, 31, 13, 0, 0),
            ),
          ],
        ),
        sendState: const ChatSendState(
          phase: ChatSendPhase.preparing,
          isGenerating: false,
          statusText: '请求超时，正在重试 1/5',
        ),
      );

      expect(status, isNotNull);
      expect(status?.phase, ActiveTurnStatusPhase.planning);
      expect(status?.text, '请求超时，正在重试 1/5');
    });

    test(
        'parallel reads keep their name and the first active start in this turn',
        () {
      final start = DateTime(2026, 6, 8, 12);
      final status = resolver.resolve(
        projection: ChatTimelineProjection(toolPresentationEvents: [
          for (var i = -1; i <= 1; i++)
            ToolPresentationEvent(
              toolName: 'fetch_webpage',
              phase: ToolPresentationEventPhase.running,
              turnId: i < 0 ? 'previous' : 'current',
              providerCallId: 'read-$i',
              sourceContentType: MessageContentType.toolInvocation,
              timestamp: start.add(Duration(seconds: i)),
            ),
        ]),
        sendState: const ChatSendState(
          phase: ChatSendPhase.executingTool,
          isGenerating: true,
        ),
      );
      expect(status?.text, '正在读取网页');
      expect(status?.toolName, 'fetch_webpage');
      expect(status?.startedAt, start);
    });

    test('different parallel tools degrade to generic running copy', () {
      final status = resolver.resolve(
        projection: ChatTimelineProjection(
          toolPresentationEvents: [
            ToolPresentationEvent(
              toolName: 'web_search',
              phase: ToolPresentationEventPhase.running,
              turnId: 'turn-6',
              sourceContentType: MessageContentType.toolInvocation,
              sourceMessageId: 91,
              timestamp: DateTime(2026, 5, 31, 14, 0, 0),
            ),
            ToolPresentationEvent(
              toolName: 'fetch_webpage',
              phase: ToolPresentationEventPhase.running,
              turnId: 'turn-6',
              sourceContentType: MessageContentType.toolInvocation,
              sourceMessageId: 92,
              timestamp: DateTime(2026, 5, 31, 14, 0, 1),
            ),
          ],
        ),
        sendState: const ChatSendState(
          phase: ChatSendPhase.executingTool,
          isGenerating: false,
        ),
      );

      expect(status, isNotNull);
      expect(status?.phase, ActiveTurnStatusPhase.executingTool);
      expect(status?.toolName, isNull);
      expect(status?.text, '正在执行工具');
    });

    test('later result only clears the matching running tool', () {
      final status = resolver.resolve(
        projection: ChatTimelineProjection(
          toolPresentationEvents: [
            ToolPresentationEvent(
              toolName: 'web_search',
              phase: ToolPresentationEventPhase.running,
              turnId: 'turn-7',
              sourceContentType: MessageContentType.toolInvocation,
              sourceMessageId: 101,
              timestamp: DateTime(2026, 5, 31, 15, 0, 0),
            ),
            ToolPresentationEvent(
              toolName: 'fetch_webpage',
              phase: ToolPresentationEventPhase.running,
              turnId: 'turn-7',
              sourceContentType: MessageContentType.toolInvocation,
              sourceMessageId: 102,
              timestamp: DateTime(2026, 5, 31, 15, 0, 1),
            ),
            ToolPresentationEvent(
              toolName: 'web_search',
              phase: ToolPresentationEventPhase.result,
              turnId: 'turn-7',
              sourceContentType: MessageContentType.toolResult,
              sourceMessageId: 103,
              timestamp: DateTime(2026, 5, 31, 15, 0, 2),
            ),
          ],
        ),
        sendState: const ChatSendState(
          phase: ChatSendPhase.executingTool,
          isGenerating: false,
        ),
      );

      expect(status, isNotNull);
      expect(status?.phase, ActiveTurnStatusPhase.executingTool);
      expect(status?.toolName, 'fetch_webpage');
      expect(status?.text, '正在读取网页');
    });

    test(
        'streaming phase falls back to generating reply when no richer signal exists',
        () {
      final status = resolver.resolve(
        projection: const ChatTimelineProjection(),
        sendState: const ChatSendState(
          phase: ChatSendPhase.streamingResponse,
          isGenerating: true,
        ),
      );

      expect(status, isNotNull);
      expect(status?.phase, ActiveTurnStatusPhase.streamingResponse);
      expect(status?.text, '正在生成回复');
    });

    test('streaming final answer ignores stale retry override text', () {
      final status = resolver.resolve(
        projection: const ChatTimelineProjection(),
        sendState: const ChatSendState(
          phase: ChatSendPhase.streamingResponse,
          isGenerating: true,
          statusText: '请求失败，正在重试 1/5',
        ),
      );

      expect(status, isNotNull);
      expect(status?.phase, ActiveTurnStatusPhase.streamingResponse);
      expect(status?.text, '正在生成回复');
    });
  });
}
