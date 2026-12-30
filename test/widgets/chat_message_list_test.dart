import 'dart:convert';

import 'package:ai_chat/models/chat/active_turn_status_presentation.dart';
import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/models/chat/tool_workflow_step.dart';
import 'package:ai_chat/models/chat/tool_phase_visibility.dart';
import 'package:ai_chat/models/chat/tool_presentation_event.dart';
import 'package:ai_chat/models/chat/runtime_streaming_preview_state.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/llm/llm_provider_config.dart';
import 'package:ai_chat/models/llm/llm_provider_model.dart';
import 'package:ai_chat/models/llm/streaming_message_event.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/models/tool/tool_invocation.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/llm_local_defaults.dart';
import 'package:ai_chat/theme/app_motion.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/chat_blocks/final_response_block.dart';
import 'package:ai_chat/widgets/chat_blocks/artifact_preview_surface.dart';
import 'package:ai_chat/widgets/chat_blocks/unified_turn_status_bar.dart';
import 'package:ai_chat/widgets/chat_blocks/tool_inline_step_row.dart';
import 'package:ai_chat/widgets/chat_blocks/tool_result_summary_row.dart';
import 'package:ai_chat/widgets/chat_blocks/tool_workflow_card.dart';
import 'package:ai_chat/widgets/chat_blocks/user_anchor_bubble.dart';
import 'package:ai_chat/widgets/chat_message_list.dart';
import 'package:ai_chat/widgets/chat_timeline/chat_timeline_row.dart';
import 'package:ai_chat/widgets/chat_timeline/process_group.dart';
import 'package:ai_chat/widgets/animations/message_growth_animation.dart';
import 'package:ai_chat/widgets/interaction/ask_user_question_result_card.dart';
import 'package:ai_chat/widgets/interaction/ask_user_question_timeline_card.dart';
import 'package:ai_chat/widgets/tool_renderers/compact_tool_row_renderer.dart';
import 'package:ai_chat/widgets/tool_renderers/web_search_tool_result_card.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Helpers that distinguish the two visual phases of `FinalResponseBlock`
// after the streaming/completed widgets were unified into one Markdown path.
Finder _findStreamingFinalBlock() => find.byWidgetPredicate(
      (widget) => widget is FinalResponseBlock && widget.isStreaming,
    );
Finder _findCompletedFinalBlock() => find.byWidgetPredicate(
      (widget) => widget is FinalResponseBlock && !widget.isStreaming,
    );

void main() {
  group('ChatMessageList block rendering', () {
    testWidgets('empty conversations show everyday starters without debug cases',
        (tester) async {
      await _pumpMessageList(tester, messages: const []);

      expect(find.text('今天想聊点什么？'), findsOneWidget);
      expect(find.text('解释'), findsOneWidget);
      expect(find.text('比较'), findsOneWidget);
      expect(find.text('纯文本直答'), findsNothing);
      expect(find.text('单工具自动执行'), findsNothing);
    });

    testWidgets(
        'empty conversation shows model setup callout before suggestions',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final repository = AppSettingsRepository(
        preferences,
        localDefaultsLoader: () async => null,
      );

      await _pumpMessageList(
        tester,
        messages: const [],
        repository: repository,
      );
      await tester.pump();

      expect(find.text('去配置模型'), findsOneWidget);
      expect(find.text('计划'), findsNothing);
      expect(find.text('今天想聊点什么？'), findsNothing);
    });

    testWidgets('configured conversation still shows default empty suggestions',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final repository = AppSettingsRepository(
        preferences,
        localDefaultsLoader: () async => const LlmLocalDefaults(
          defaultProviderId: 'aigocode',
          defaultModelId: 'gpt-5.4',
          providers: [
            LlmProviderConfig(
              id: 'aigocode',
              name: 'AIGoCode',
              apiKey: 'key',
              baseUrl: 'https://api.aigocode.com/v1',
              models: [
                LlmProviderModel(id: 'gpt-5.4', name: 'GPT-5.4'),
              ],
            ),
          ],
        ),
      );

      await _pumpMessageList(
        tester,
        messages: const [],
        repository: repository,
      );
      await tester.pump();

      expect(find.text('今天想聊点什么？'), findsOneWidget);
      expect(find.text('去配置模型'), findsNothing);
      expect(find.text('计划'), findsOneWidget);
    });

    testWidgets(
        'empty state suggestion fills the composer without auto sending',
        (tester) async {
      final textController = TextEditingController();
      final focusNode = FocusNode();
      addTearDown(textController.dispose);
      addTearDown(focusNode.dispose);

      await _pumpMessageList(
        tester,
        messages: const [],
        textController: textController,
        focusNode: focusNode,
      );

      await tester.tap(find.text('解释'));
      await tester.pump();

      expect(textController.text, '用一个生活中的例子帮我理解');
      expect(
        textController.selection,
        TextSelection.collapsed(offset: textController.text.length),
      );
      expect(find.text('解释').hitTestable(), findsNothing);
      await tester.pump(const Duration(milliseconds: 101));
      expect(find.text('解释'), findsNothing);
      expect(find.text('今天想聊点什么？'), findsNothing);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ChatMessageList)),
        listen: false,
      );
      expect(container.read(messagesProvider), isEmpty);
      expect(container.read(sendPhaseProvider), ChatSendPhase.idle);
      expect(container.read(composerDocumentControllerProvider).plainText,
          textController.text);
    });

    testWidgets('empty state protects the draft even before the next frame',
        (tester) async {
      final text = TextEditingController(text: '我的草稿');
      addTearDown(text.dispose);
      await _pumpMessageList(tester, messages: const [], textController: text);
      expect(find.text('计划'), findsNothing);
      text.clear();
      await tester.pump();
      expect(find.text('计划'), findsOneWidget);

      const draft = TextEditingValue(
        text: '手写内容',
        selection: TextSelection.collapsed(offset: 2),
        composing: TextRange(start: 0, end: 2),
      );
      text.value = draft;
      await tester.tap(find.text('计划'));
      await tester.pump();
      expect(text.value, draft);
      expect(find.text('计划').hitTestable(), findsNothing);
      await tester.pump(const Duration(milliseconds: 101));
      expect(find.text('计划'), findsNothing);
    });

    testWidgets('empty state respects voice, command and attachment drafts',
        (tester) async {
      await _pumpMessageList(tester, messages: const []);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ChatMessageList)),
        listen: false,
      );
      final document = container.read(composerDocumentControllerProvider);
      document.startSpeechNode();
      await tester.pump();
      expect(find.text('润色').hitTestable(), findsNothing);
      document.clearSpeechNode();
      document.insertCommand('/compact');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 101));
      expect(find.text('润色'), findsNothing);
      document.removeCommand('/compact');
      await tester.pump();
      expect(find.text('润色'), findsOneWidget);

      final photos = container.read(composerAttachmentsProvider.notifier);
      photos.state = [
        ChatAttachment.image(
          localId: 'draft',
          fileName: 'photo.jpg',
          mimeType: 'image/jpeg',
          status: ChatAttachmentStatus.selected,
        ),
      ];
      await tester.tap(find.text('润色'));
      await tester.pump();
      expect(find.text('润色').hitTestable(), findsNothing);
      await tester.pump(const Duration(milliseconds: 101));
      expect(find.text('润色'), findsNothing);
      expect(photos.state.single.localId, 'draft');
      expect(container.read(textControllerProvider).text, isEmpty);
      photos.state = [];
      await tester.pump();
      expect(find.text('润色'), findsOneWidget);
    });

    testWidgets('plain assistant text stays visible in the timeline', (
      tester,
    ) async {
      await _pumpMessageList(
        tester,
        messages: [
          _buildMessage(
            text: '**assistant** reply',
            role: MessageRole.assistant,
            contentType: MessageContentType.plainText,
          ),
        ],
      );

      expect(find.text('assistant reply'), findsOneWidget);
    });

    testWidgets('a page starting mid-turn matches each block by source first',
        (tester) async {
      await _pumpMessageList(tester, messages: [
        for (final id in [41, 42])
          _buildMessage(
            id: id,
            text: 'reply $id',
            role: MessageRole.assistant,
            contentType: MessageContentType.plainText,
            payloadJson: {'sourceMessageId': id},
          ),
      ]);

      // Both blocks share the first message's turn ID. Looking it up first
      // would render the second block under both source messages.
      final rows =
          tester.widgetList<ChatTimelineRow>(find.byType(ChatTimelineRow));
      expect(
        rows.map((row) => (row.item.sourceMessage?.id, row.item.block?.text)),
        [(41, 'reply 41'), (42, 'reply 42')],
      );
    });

    testWidgets('context boundary message renders as divider instead of bubble',
        (tester) async {
      await _pumpMessageList(
        tester,
        messages: [
          _buildMessage(
            id: 1,
            text: '已压缩历史上下文',
            role: MessageRole.system,
            contentType: MessageContentType.contextBoundary,
          ),
        ],
      );

      expect(find.byKey(const ValueKey('context-boundary-divider')),
          findsOneWidget);
      expect(find.text('已压缩历史上下文'), findsOneWidget);
      expect(find.byType(UserAnchorBubble), findsNothing);
    });

    testWidgets(
        'runtime preview text block renders as streaming response without generating assistant message',
        (tester) async {
      await _pumpMessageList(
        tester,
        messages: [
          ChatMessage(
            id: 30,
            text: '帮我回答',
            role: MessageRole.user,
            status: MessageStatus.completed,
            contentType: MessageContentType.plainText,
          ),
        ],
        runtimePreviewState: RuntimeStreamingPreviewState(
          messages: [
            RuntimeStreamingPreviewMessage(
              messageId: 'preview_message_1',
              createdAt: DateTime(2026, 5, 5, 10, 0, 1),
              updatedAt: DateTime(2026, 5, 5, 10, 0, 2),
              blocks: [
                RuntimeStreamingPreviewBlock(
                  contentBlockId: 'preview_message_1:text',
                  blockType: StreamingContentBlockType.text,
                  createdAt: DateTime(2026, 5, 5, 10, 0, 1),
                  updatedAt: DateTime(2026, 5, 5, 10, 0, 2),
                  text: '这是运行中的正文',
                ),
              ],
            ),
          ],
        ),
      );

      expect(_findStreamingFinalBlock(), findsOneWidget);
      expect(_findCompletedFinalBlock(), findsNothing);
      expect(find.text('这是运行中的正文'), findsOneWidget);
    });

    testWidgets('runtime thinking is available on demand before persistence',
        (tester) async {
      await _pumpMessageList(
        tester,
        messages: [
          ChatMessage(
            id: 30,
            text: '帮我回答',
            role: MessageRole.user,
            status: MessageStatus.completed,
            contentType: MessageContentType.plainText,
          ),
        ],
        runtimePreviewState: RuntimeStreamingPreviewState(
          messages: [
            RuntimeStreamingPreviewMessage(
              messageId: 'preview_message_2',
              createdAt: DateTime(2026, 5, 5, 10, 0, 1),
              updatedAt: DateTime(2026, 5, 5, 10, 0, 2),
              blocks: [
                RuntimeStreamingPreviewBlock(
                  contentBlockId: 'preview_message_2:thinking',
                  blockType: StreamingContentBlockType.thinking,
                  createdAt: DateTime(2026, 5, 5, 10, 0, 1),
                  updatedAt: DateTime(2026, 5, 5, 10, 0, 2),
                  text: '先整理答案结构',
                ),
              ],
            ),
          ],
        ),
      );

      expect(find.text('思考过程'), findsOneWidget);
      expect(find.text('先整理答案结构'), findsNothing);
      await tester.tap(find.text('思考过程'));
      await tester.pump();
      expect(find.text('先整理答案结构'), findsOneWidget);
    });

    testWidgets(
        'runtime think-tagged text keeps the answer visible and reasoning on demand',
        (tester) async {
      await _pumpMessageList(
        tester,
        messages: [
          ChatMessage(
            id: 30,
            text: '帮我回答',
            role: MessageRole.user,
            status: MessageStatus.completed,
            contentType: MessageContentType.plainText,
          ),
        ],
        runtimePreviewState: RuntimeStreamingPreviewState(
          messages: [
            RuntimeStreamingPreviewMessage(
              messageId: 'preview_message_3',
              createdAt: DateTime(2026, 5, 5, 10, 0, 1),
              updatedAt: DateTime(2026, 5, 5, 10, 0, 2),
              blocks: [
                RuntimeStreamingPreviewBlock(
                  contentBlockId: 'preview_message_3:text',
                  blockType: StreamingContentBlockType.text,
                  createdAt: DateTime(2026, 5, 5, 10, 0, 1),
                  updatedAt: DateTime(2026, 5, 5, 10, 0, 2),
                  text: '<think>先整理答案结构</think>\n\n这是运行中的正文',
                ),
              ],
            ),
          ],
        ),
      );

      expect(_findStreamingFinalBlock(), findsOneWidget);
      expect(find.text('思考过程'), findsOneWidget);
      expect(find.text('先整理答案结构'), findsNothing);
      expect(find.text('这是运行中的正文'), findsOneWidget);
      await tester.tap(find.text('思考过程'));
      await tester.pump();
      expect(find.text('先整理答案结构'), findsOneWidget);
      expect(find.text('这是运行中的正文'), findsOneWidget);
    });

    testWidgets(
        'persisted final response takes over runtime preview final row with the same stable key',
        (tester) async {
      final container = ProviderContainer(
        overrides: [
          hasMoreMessagesProvider.overrideWith((ref) => false),
          chatSendStateForGroupProvider.overrideWith(
            (ref, groupId) => ChatSendStateNotifier()
              ..update(
                phase: ChatSendPhase.streamingResponse,
                isGenerating: true,
              ),
          ),
        ],
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        container.dispose();
      });

      container.read(selectedMessagesNotifierProvider).setMessages([
        ChatMessage(
          id: 30,
          text: '帮我回答',
          role: MessageRole.user,
          status: MessageStatus.completed,
          contentType: MessageContentType.plainText,
          timestamp: DateTime(2026, 5, 5, 10, 0, 0),
        ),
      ]);
      container.read(selectedRuntimeStreamingPreviewNotifierProvider).state =
          RuntimeStreamingPreviewState(
        messages: [
          RuntimeStreamingPreviewMessage(
            messageId: 'preview_message_takeover',
            createdAt: DateTime(2026, 5, 5, 10, 0, 1),
            updatedAt: DateTime(2026, 5, 5, 10, 0, 2),
            blocks: [
              RuntimeStreamingPreviewBlock(
                contentBlockId: 'preview_message_takeover:text',
                blockType: StreamingContentBlockType.text,
                createdAt: DateTime(2026, 5, 5, 10, 0, 1),
                updatedAt: DateTime(2026, 5, 5, 10, 0, 2),
                text: '这是运行中的正文',
              ),
            ],
          ),
        ],
      );

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: const Scaffold(
              body: ChatMessageList(),
            ),
          ),
        ),
      );
      await tester.pump();

      final previewFinder = find.byKey(
        const ValueKey('timeline-block-final:0_30'),
      );
      expect(previewFinder, findsOneWidget);
      final previewElement = tester.element(previewFinder);

      container.read(selectedMessagesNotifierProvider).setMessages([
        ChatMessage(
          id: 30,
          text: '帮我回答',
          role: MessageRole.user,
          status: MessageStatus.completed,
          contentType: MessageContentType.plainText,
          timestamp: DateTime(2026, 5, 5, 10, 0, 0),
        ),
        ChatMessage(
          id: 31,
          text: '这是最终回答',
          role: MessageRole.assistant,
          status: MessageStatus.completed,
          contentType: MessageContentType.plainText,
          timestamp: DateTime(2026, 5, 5, 10, 0, 3),
          payloadJson: const {
            'isFinalAnswer': true,
            'previewMessageId': 'preview_message_takeover',
            'previewContentBlockId': 'preview_message_takeover:text',
          },
        ),
      ]);
      container.read(selectedRuntimeStreamingPreviewNotifierProvider).state =
          const RuntimeStreamingPreviewState();
      container.read(selectedChatSendNotifierProvider).update(
            phase: ChatSendPhase.idle,
            isGenerating: false,
          );
      await tester.pump();

      final finalFinder = find.byKey(
        const ValueKey('timeline-block-final:0_30'),
      );
      expect(finalFinder, findsOneWidget);
      expect(find.text('这是最终回答'), findsOneWidget);
      expect(identical(previewElement, tester.element(finalFinder)), isTrue);
    });

    testWidgets(
        'runtime create_visualization debug stream stays out of the normal timeline',
        (tester) async {
      await _pumpMessageList(
        tester,
        messages: [
          ChatMessage(
            id: 30,
            text: '帮我做个 artifact',
            role: MessageRole.user,
            status: MessageStatus.completed,
            contentType: MessageContentType.plainText,
          ),
        ],
        runtimePreviewState: RuntimeStreamingPreviewState(
          messages: [
            RuntimeStreamingPreviewMessage(
              messageId: 'planner_runtime',
              createdAt: DateTime(2026, 5, 5, 10, 0, 1),
              updatedAt: DateTime(2026, 5, 5, 10, 0, 1),
              blocks: [
                RuntimeStreamingPreviewBlock(
                  contentBlockId: 'planner_runtime:tool:call_artifact_1',
                  blockType: StreamingContentBlockType.toolUse,
                  toolUseId: 'call_artifact_1',
                  toolName: 'create_visualization',
                  createdAt: DateTime(2026, 5, 5, 10, 0, 1),
                  updatedAt: DateTime(2026, 5, 5, 10, 0, 1),
                  text: '{"source":"<div>调试流内容</div>"}',
                ),
              ],
            ),
          ],
        ),
      );

      expect(find.text('Analysis'), findsNothing);
      expect(find.textContaining('调试流内容'), findsNothing);
    });

    testWidgets(
        'runtime reasoning preview reuses the same row element after truth takeover',
        (tester) async {
      final container = ProviderContainer(
        overrides: [
          hasMoreMessagesProvider.overrideWith((ref) => false),
          runtimeStreamingPreviewForGroupProvider.overrideWith(
            (ref, groupId) => RuntimeStreamingPreviewController(ref),
          ),
        ],
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        container.dispose();
      });

      container.read(selectedMessagesNotifierProvider).setMessages([
        ChatMessage(
          id: 30,
          text: '帮我用 HTML 可视化 iOS 架构',
          role: MessageRole.user,
          status: MessageStatus.completed,
          contentType: MessageContentType.plainText,
          timestamp: DateTime(2026, 6, 8, 12, 0, 0),
        ),
      ]);
      container.read(selectedRuntimeStreamingPreviewNotifierProvider).state =
          RuntimeStreamingPreviewState(
        messages: [
          RuntimeStreamingPreviewMessage(
            messageId: 'preview_reasoning_takeover',
            streamTurnId: '0_30',
            createdAt: DateTime(2026, 6, 8, 12, 0, 1),
            updatedAt: DateTime(2026, 6, 8, 12, 0, 2),
            blocks: [
              RuntimeStreamingPreviewBlock(
                contentBlockId: 'preview_reasoning_takeover:thinking',
                blockType: StreamingContentBlockType.thinking,
                createdAt: DateTime(2026, 6, 8, 12, 0, 1),
                updatedAt: DateTime(2026, 6, 8, 12, 0, 2),
                text: '用户想要我用 HTML 可视化介绍 iOS 架构。',
              ),
            ],
          ),
        ],
      );

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: const Scaffold(
              body: ChatMessageList(),
            ),
          ),
        ),
      );
      await tester.pump();

      final previewFinder = find.byKey(
        const ValueKey('timeline-block-finalReasoning:0_30'),
      );
      expect(previewFinder, findsOneWidget);
      final previewElement = tester.element(previewFinder);
      expect(find.text('用户想要我用 HTML 可视化介绍 iOS 架构。'), findsNothing);

      container.read(selectedMessagesNotifierProvider).setMessages([
        ChatMessage(
          id: 30,
          text: '帮我用 HTML 可视化 iOS 架构',
          role: MessageRole.user,
          status: MessageStatus.completed,
          contentType: MessageContentType.plainText,
          timestamp: DateTime(2026, 6, 8, 12, 0, 0),
        ),
        ChatMessage(
          id: 31,
          text: '',
          role: MessageRole.assistant,
          status: MessageStatus.completed,
          contentType: MessageContentType.plainText,
          reasoningContent: '用户想要我用 HTML 可视化介绍 iOS 架构。',
          timestamp: DateTime(2026, 6, 8, 12, 0, 3),
          payloadJson: const {
            'logicalId': 'finalReasoning:0_30',
            'reasoningScope': 'final_answer',
          },
        ),
      ]);
      container.read(selectedRuntimeStreamingPreviewNotifierProvider).state =
          const RuntimeStreamingPreviewState();
      await tester.pump();

      final truthFinder = find.byKey(
        const ValueKey('timeline-block-finalReasoning:0_30'),
      );
      expect(truthFinder, findsOneWidget);
      expect(
        identical(previewElement, tester.element(truthFinder)),
        isTrue,
      );
      expect(find.text('用户想要我用 HTML 可视化介绍 iOS 架构。'), findsNothing);
      await tester.tap(find.text('思考过程'));
      await tester.pump();
      expect(
        find.text('用户想要我用 HTML 可视化介绍 iOS 架构。'),
        findsOneWidget,
      );
    });

    testWidgets(
        'runtime visualization stays visible while its tool plan is hidden without a response id',
        (tester) async {
      await _pumpMessageList(
        tester,
        messages: [
          ChatMessage(
            id: 30,
            text: '边回答边生成 artifact',
            role: MessageRole.user,
            status: MessageStatus.completed,
            contentType: MessageContentType.plainText,
          ),
        ],
        runtimePreviewState: RuntimeStreamingPreviewState(
          messages: [
            RuntimeStreamingPreviewMessage(
              messageId: 'planner_runtime',
              createdAt: DateTime(2026, 5, 5, 10, 0, 1),
              updatedAt: DateTime(2026, 5, 5, 10, 0, 2),
              blocks: [
                RuntimeStreamingPreviewBlock(
                  contentBlockId: 'planner_runtime:text',
                  blockType: StreamingContentBlockType.text,
                  createdAt: DateTime(2026, 5, 5, 10, 0, 1),
                  updatedAt: DateTime(2026, 5, 5, 10, 0, 2),
                  text: '先给你正文说明',
                ),
                RuntimeStreamingPreviewBlock(
                  contentBlockId: 'planner_runtime:tool:call_artifact_1',
                  blockType: StreamingContentBlockType.toolUse,
                  toolUseId: 'call_artifact_1',
                  toolName: 'create_visualization',
                  createdAt: DateTime(2026, 5, 5, 10, 0, 1),
                  updatedAt: DateTime(2026, 5, 5, 10, 0, 2),
                  text:
                      '{"id":"demo-artifact","type":"html","title":"Demo","source":"<div>artifact body</div>"}',
                ),
              ],
            ),
          ],
        ),
      );

      expect(_findStreamingFinalBlock(), findsNothing);
      expect(find.text('先给你正文说明'), findsNothing);
      expect(find.byType(ArtifactPreviewSurface), findsOneWidget);
      await tester.tap(find.text('思考过程'));
      await tester.pump();
      expect(find.text('先给你正文说明'), findsOneWidget);
      expect(find.byType(ArtifactPreviewSurface), findsOneWidget);
    });

    testWidgets(
        'a guide keeps a streaming preamble in details before tool start',
        (tester) async {
      const text = '先核对可用的方法。';
      final user = ChatMessage(
        id: 11,
        text: '画个交互图',
        role: MessageRole.user,
        status: MessageStatus.completed,
      );
      final guide = _buildMessage(
        id: 12,
        text: '规范已加载',
        role: MessageRole.assistant,
        contentType: MessageContentType.toolResult,
        payloadJson: const ToolResult(
          toolName: 'create_visualization__guideline',
          status: ToolExecutionStatus.success,
        ).toJson(),
      );
      await _pumpMessageList(tester, messages: [user, guide]);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ChatMessageList)),
      );
      final stream =
          container.read(selectedRuntimeStreamingPreviewNotifierProvider);
      stream.publish(const StreamingContentBlockDeltaEvent(
        messageId: 'author',
        contentBlockId: 'prelude',
        deltaType: StreamingContentDeltaType.text,
        value: text,
      ));
      await tester.pump();
      expect(find.text(text), findsNothing);
      await tester.tap(find.text('执行过程'));
      await tester.pumpAndSettle();
      expect(find.text(text), findsOneWidget);
      await tester.tap(find.text('执行过程'));
      await tester.pumpAndSettle();
      expect(find.text(text), findsNothing);

      container.read(selectedMessagesNotifierProvider).setMessages([
        user,
        guide,
        ChatMessage(
          id: 13,
          text: text,
          role: MessageRole.assistant,
          status: MessageStatus.completed,
          payloadJson: const {'isFinalAnswer': true},
        ),
      ]);
      stream.clear();
      await tester.pumpAndSettle();
      expect(find.text(text), findsOneWidget);
    });

    testWidgets(
        'tool start moves only the matching streamed plan into details through final handoff',
        (tester) async {
      const plan = '我需要调用设备模块来处理照片。';
      const answer = '设备模块的作用是读取你选中的照片。';
      final question = ChatMessage(
        id: 30,
        text: '做个识图应用，并说明设备模块有什么用。',
        role: MessageRole.user,
        status: MessageStatus.completed,
      );
      await _pumpMessageList(tester, messages: [question]);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ChatMessageList)),
      );
      final stream =
          container.read(selectedRuntimeStreamingPreviewNotifierProvider);
      stream.publish(const StreamingContentBlockDeltaEvent(
        messageId: 'plan',
        providerMetadata: {'response_id': 'first'},
        contentBlockId: 'text',
        deltaType: StreamingContentDeltaType.text,
        value: plan,
      ));
      await tester.pump();
      // An unclassified text delta is still a possible direct answer.
      expect(find.text(plan), findsOneWidget);

      stream.publish(const StreamingContentBlockStartEvent(
        messageId: 'tool',
        providerMetadata: {'response_id': 'first'},
        contentBlockId: 'call',
        blockType: StreamingContentBlockType.toolUse,
        toolUseId: 'call',
        toolName: 'create_application',
      ));
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text(plan), findsNothing);
      expect(find.text('思考过程'), findsOneWidget);

      stream.publish(const StreamingContentBlockDeltaEvent(
        messageId: 'next',
        providerMetadata: {'response_id': 'second'},
        contentBlockId: 'answer',
        deltaType: StreamingContentDeltaType.text,
        value: answer,
      ));
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text(answer), findsOneWidget);
      expect(find.text(plan), findsNothing);

      container.read(selectedMessagesNotifierProvider).setMessages([
        question,
        ChatMessage(
          id: 31,
          text: plan,
          role: MessageRole.assistant,
          status: MessageStatus.completed,
          payloadJson: const {
            'logicalId': 'toolText:first',
            'isTerminal': false
          },
        ),
        ChatMessage(
          id: 32,
          text: answer,
          role: MessageRole.assistant,
          status: MessageStatus.completed,
          payloadJson: const {'logicalId': 'final:0_30', 'isFinalAnswer': true},
        ),
      ]);
      stream.clear();
      await tester.pumpAndSettle();
      expect(find.text(answer), findsOneWidget);
      expect(find.text(plan), findsNothing);
      await tester.tap(find.text('思考过程'));
      await tester.pumpAndSettle();
      expect(find.text(plan), findsOneWidget);
      expect(find.text(answer), findsOneWidget);
    });

    testWidgets('completed final-answer reasoning stays collapsed until tapped',
        (
      tester,
    ) async {
      await _pumpMessageList(
        tester,
        messages: [
          _buildMessage(
            text: '最终回答',
            role: MessageRole.assistant,
            contentType: MessageContentType.plainText,
            reasoningContent: '先确认上下文，再给出答案。',
          ),
        ],
      );

      expect(find.text('思考过程'), findsOneWidget);
      expect(find.text('先确认上下文，再给出答案。'), findsNothing);
      expect(find.text('最终回答'), findsOneWidget);

      await tester.tap(find.text('思考过程'));
      await tester.pumpAndSettle();

      expect(find.text('先确认上下文，再给出答案。'), findsOneWidget);
    });

    testWidgets('tool-use reasoning is available on demand', (tester) async {
      await _pumpMessageList(
        tester,
        messages: [
          _buildMessage(
            text: '',
            role: MessageRole.assistant,
            contentType: MessageContentType.plainText,
            reasoningContent: '需要先读取文件。',
            payloadJson: const {'reasoningScope': 'tool_use'},
          ),
        ],
      );

      expect(find.text('思考过程'), findsOneWidget);
      expect(find.text('需要先读取文件。'), findsNothing);
      await tester.tap(find.text('思考过程'));
      await tester.pump();
      expect(find.text('需要先读取文件。'), findsOneWidget);
      expect(find.text('Analysis'), findsNothing);
    });

    testWidgets('streaming answer shows reasoning only on demand', (
      tester,
    ) async {
      await _pumpMessageList(
        tester,
        messages: [
          _buildMessage(
            text: '正在回答',
            role: MessageRole.assistant,
            contentType: MessageContentType.plainText,
            status: MessageStatus.generating,
            reasoningContent: '正在整理依据。',
          ),
        ],
      );

      expect(_findStreamingFinalBlock(), findsOneWidget);
      expect(find.text('思考过程'), findsOneWidget);
      expect(find.text('正在整理依据。'), findsNothing);
      expect(find.text('正在回答'), findsOneWidget);
      await tester.tap(find.text('思考过程'));
      await tester.pump();
      expect(find.text('正在整理依据。'), findsOneWidget);
      expect(find.text('正在回答'), findsOneWidget);
    });

    testWidgets('idle assistant message does not show running tail', (
      tester,
    ) async {
      await _pumpMessageList(
        tester,
        messages: [
          _buildMessage(
            text: 'assistant reply',
            role: MessageRole.assistant,
            contentType: MessageContentType.plainText,
          ),
        ],
      );

      expect(find.byKey(const ValueKey('latest-message-running-tail')),
          findsNothing);
    });

    testWidgets(
        'chat message list attaches unified status to the active anchor row',
        (tester) async {
      await _pumpMessageList(
        tester,
        messages: [
          ChatMessage(
            id: 1,
            text: '问题',
            role: MessageRole.user,
            status: MessageStatus.completed,
            contentType: MessageContentType.plainText,
          ),
          ChatMessage(
            id: 4,
            text: '回答',
            role: MessageRole.assistant,
            status: MessageStatus.completed,
            contentType: MessageContentType.plainText,
          ),
        ],
        activeTurnStatus: const ActiveTurnStatusPresentation(
          phase: ActiveTurnStatusPhase.planning,
          text: '正在规划下一步',
          turnId: 'turn-4',
          sourceMessageId: 4,
          sourceKind: ActiveTurnStatusSourceKind.toolEvent,
          allowFloating: true,
        ),
      );

      expect(find.byType(UnifiedTurnStatusBar), findsOneWidget);
      expect(find.text('正在规划下一步'), findsOneWidget);
    });

    testWidgets(
        'chat timeline row only renders status for the designated anchor item',
        (tester) async {
      await _pumpMessageList(
        tester,
        messages: [
          ChatMessage(
            id: 1,
            text: '第一轮问题',
            role: MessageRole.user,
            status: MessageStatus.completed,
            contentType: MessageContentType.plainText,
          ),
          ChatMessage(
            id: 2,
            text: '第一轮回答',
            role: MessageRole.assistant,
            status: MessageStatus.completed,
            contentType: MessageContentType.plainText,
          ),
          ChatMessage(
            id: 3,
            text: '第二轮问题',
            role: MessageRole.user,
            status: MessageStatus.completed,
            contentType: MessageContentType.plainText,
          ),
          ChatMessage(
            id: 4,
            text: '第二轮回答',
            role: MessageRole.assistant,
            status: MessageStatus.completed,
            contentType: MessageContentType.plainText,
          ),
        ],
        activeTurnStatus: const ActiveTurnStatusPresentation(
          phase: ActiveTurnStatusPhase.planning,
          text: '正在规划下一步',
          turnId: 'turn-4',
          sourceMessageId: 4,
          sourceKind: ActiveTurnStatusSourceKind.toolEvent,
          allowFloating: true,
        ),
      );

      expect(find.byType(UnifiedTurnStatusBar), findsOneWidget);
      expect(find.text('正在规划下一步'), findsOneWidget);
      expect(find.text('第一轮回答'), findsOneWidget);
      expect(find.text('第二轮回答'), findsOneWidget);
    });

    testWidgets('generating assistant text uses lightweight streaming block', (
      tester,
    ) async {
      await _pumpMessageList(
        tester,
        messages: [
          _buildMessage(
            text: 'streaming reply',
            role: MessageRole.assistant,
            contentType: MessageContentType.plainText,
            status: MessageStatus.generating,
          ),
        ],
      );

      expect(_findStreamingFinalBlock(), findsOneWidget);
      expect(_findCompletedFinalBlock(), findsNothing);
      expect(find.text('streaming reply'), findsOneWidget);
    });

    testWidgets(
        'streaming assistant message shows running tail on latest block',
        (tester) async {
      await _pumpMessageList(
        tester,
        messages: [
          _buildMessage(
            text: 'streaming reply',
            role: MessageRole.assistant,
            contentType: MessageContentType.plainText,
            status: MessageStatus.generating,
          ),
        ],
        sendPhase: ChatSendPhase.streamingResponse,
      );

      expect(find.byKey(const ValueKey('latest-message-running-tail')),
          findsOneWidget);
      expect(find.text('正在生成回复'), findsOneWidget);
    });

    testWidgets('preparing phase shows running tail under latest user message',
        (tester) async {
      await _pumpMessageList(
        tester,
        messages: [
          _buildMessage(
            text: '帮我总结一下',
            role: MessageRole.user,
            contentType: MessageContentType.plainText,
          ),
        ],
        sendPhase: ChatSendPhase.preparing,
      );

      expect(find.byKey(const ValueKey('latest-message-running-tail')),
          findsOneWidget);
      expect(find.text('正在请求模型'), findsOneWidget);
    });

    testWidgets(
        'latest user message pins beneath the header target when a send starts',
        (tester) async {
      final scrollController = ScrollController();
      final latestUserTimestamp = DateTime(2026, 6, 5, 11);
      final latestUserStableKey =
          'user-${latestUserTimestamp.microsecondsSinceEpoch}';
      addTearDown(scrollController.dispose);

      final container = ProviderContainer(
        overrides: [
          hasMoreMessagesProvider.overrideWith((ref) => false),
          scrollControllerProvider.overrideWith((ref) => scrollController),
          chatBottomOverlayHeightProvider.overrideWith((ref) => 220),
          chatSendStateForGroupProvider.overrideWith(
            (ref, groupId) => ChatSendStateNotifier()
              ..update(
                phase: ChatSendPhase.preparing,
                isGenerating: false,
              ),
          ),
        ],
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        container.dispose();
      });

      container.read(selectedMessagesNotifierProvider).setMessages([
        for (var i = 0; i < 10; i++) ...[
          _buildMessage(
            id: i * 2 + 1,
            timestamp: DateTime(2026, 6, 5, 10, i),
            text: 'Older user $i',
            role: MessageRole.user,
            contentType: MessageContentType.plainText,
          ),
          _buildMessage(
            id: i * 2 + 2,
            timestamp: DateTime(2026, 6, 5, 10, i, 30),
            text: 'Older assistant $i',
            role: MessageRole.assistant,
            contentType: MessageContentType.plainText,
          ),
        ],
        _buildMessage(
          id: 999,
          timestamp: latestUserTimestamp,
          text: 'Latest user message',
          role: MessageRole.user,
          contentType: MessageContentType.plainText,
        ),
      ]);
      container.read(pendingPinnedUserMessageStableKeyProvider.notifier).state =
          latestUserStableKey;

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: const Scaffold(
              body: SizedBox(
                height: 520,
                child: ChatMessageList(),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      await tester.pump();
      await tester.pump();
      await tester.pump();
      await tester.pump();

      final listRect = tester.getRect(find.byType(ChatMessageList));
      final rowRect = tester.getRect(
        find.byKey(const ValueKey('timeline-block-user-id-999')),
      );
      final sliverPadding =
          tester.widget<SliverPadding>(find.byType(SliverPadding));
      final padding = sliverPadding.padding as EdgeInsets;

      expect(
        rowRect.top,
        closeTo(listRect.top + padding.top, 2),
      );
    });

    testWidgets(
        'dynamic extra bottom inset shrinks monotonically as the latest content grows',
        (tester) async {
      final scrollController = ScrollController();
      final latestUserTimestamp = DateTime(2026, 6, 5, 13);
      final latestUserStableKey =
          'user-${latestUserTimestamp.microsecondsSinceEpoch}';
      addTearDown(scrollController.dispose);

      final container = ProviderContainer(
        overrides: [
          hasMoreMessagesProvider.overrideWith((ref) => false),
          scrollControllerProvider.overrideWith((ref) => scrollController),
          chatBottomOverlayHeightProvider.overrideWith((ref) => 220),
          chatSendStateForGroupProvider.overrideWith(
            (ref, groupId) => ChatSendStateNotifier()
              ..update(
                phase: ChatSendPhase.preparing,
                isGenerating: false,
              ),
          ),
        ],
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        container.dispose();
      });

      container.read(selectedMessagesNotifierProvider).setMessages([
        for (var i = 0; i < 10; i++) ...[
          _buildMessage(
            id: i * 2 + 1,
            timestamp: DateTime(2026, 6, 5, 12, i),
            text: 'Older user $i',
            role: MessageRole.user,
            contentType: MessageContentType.plainText,
          ),
          _buildMessage(
            id: i * 2 + 2,
            timestamp: DateTime(2026, 6, 5, 12, i, 20),
            text: List.filled(8, 'Older assistant $i').join(' '),
            role: MessageRole.assistant,
            contentType: MessageContentType.plainText,
          ),
        ],
        _buildMessage(
          id: 101,
          timestamp: latestUserTimestamp,
          text: 'Latest user message',
          role: MessageRole.user,
          contentType: MessageContentType.plainText,
        ),
      ]);
      container.read(pendingPinnedUserMessageStableKeyProvider.notifier).state =
          latestUserStableKey;

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: const Scaffold(
              body: SizedBox(
                height: 520,
                child: ChatMessageList(),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      await tester.pump();
      await tester.pump();
      await tester.pump();
      await tester.pump();

      final firstExtraInset =
          container.read(chatMessageListExtraBottomInsetProvider);

      container.read(selectedMessagesNotifierProvider).addMessage(
            _buildMessage(
              id: 102,
              timestamp: DateTime(2026, 6, 5, 13, 0, 30),
              text: List.filled(40, 'assistant growth').join(' '),
              role: MessageRole.assistant,
              contentType: MessageContentType.plainText,
            ),
          );
      await tester.pump();
      await tester.pump();

      final nextExtraInset =
          container.read(chatMessageListExtraBottomInsetProvider);

      expect(firstExtraInset, greaterThan(0));
      expect(nextExtraInset, lessThan(firstExtraInset));
      expect(nextExtraInset, greaterThanOrEqualTo(0));
    });

    testWidgets('idle phase can render explicit testing status copy',
        (tester) async {
      await _pumpMessageList(
        tester,
        messages: [
          _buildMessage(
            text: '帮我总结一下',
            role: MessageRole.user,
            contentType: MessageContentType.plainText,
          ),
        ],
        sendPhase: ChatSendPhase.idle,
        sendStatusText: '测试边界状态',
      );

      expect(find.byKey(const ValueKey('latest-message-running-tail')),
          findsOneWidget);
      expect(find.text('测试边界状态'), findsOneWidget);
    });

    testWidgets('preparing phase after assistant output shows planning text',
        (tester) async {
      await _pumpMessageList(
        tester,
        messages: [
          _buildMessage(
            text: 'OpenAI 最近有什么新闻？',
            role: MessageRole.user,
            contentType: MessageContentType.plainText,
          ),
          _buildMessage(
            text: '准备执行工具',
            role: MessageRole.assistant,
            contentType: MessageContentType.toolInvocation,
            payloadJson: const ToolInvocation(
              toolName: 'web_search',
              arguments: {'query': 'OpenAI latest news'},
              status: ToolInvocationStatus.proposed,
              summary: '准备执行工具：联网搜索',
              requiresConfirmation: false,
            ).toJson(),
          ),
        ],
        sendPhase: ChatSendPhase.preparing,
      );

      expect(find.byKey(const ValueKey('latest-message-running-tail')),
          findsOneWidget);
      expect(find.text('正在规划下一步'), findsOneWidget);
    });

    testWidgets('preparing phase uses transient retry status text when present',
        (tester) async {
      await _pumpMessageList(
        tester,
        messages: [
          _buildMessage(
            text: 'OpenAI 最近有什么新闻？',
            role: MessageRole.user,
            contentType: MessageContentType.plainText,
          ),
          _buildMessage(
            text: '准备执行工具',
            role: MessageRole.assistant,
            contentType: MessageContentType.toolInvocation,
            payloadJson: const ToolInvocation(
              toolName: 'web_search',
              arguments: {'query': 'OpenAI latest news'},
              status: ToolInvocationStatus.proposed,
              summary: '准备执行工具：联网搜索',
              requiresConfirmation: false,
            ).toJson(),
          ),
        ],
        sendPhase: ChatSendPhase.preparing,
        sendStatusText: '请求超时，正在重试 1/5',
      );

      expect(find.byKey(const ValueKey('latest-message-running-tail')),
          findsOneWidget);
      expect(find.text('请求超时，正在重试 1/5'), findsOneWidget);
      expect(find.text('正在规划下一步'), findsNothing);
    });

    testWidgets('final answer merges persisted page reads and citation links',
        (tester) async {
      const answer = '结论 [编号](https://a.example/#part)，'
          '也可参见[另一个](https://b.example)。';
      await _pumpMessageList(tester, messages: [
        _buildMessage(
          id: 1,
          text: '查一下',
          role: MessageRole.user,
          contentType: MessageContentType.plainText,
        ),
        _buildMessage(
          id: 2,
          text: '已读取',
          role: MessageRole.assistant,
          contentType: MessageContentType.toolResult,
          payloadJson: {
            ...const ToolResult(
              toolName: 'fetch_webpage',
              status: ToolExecutionStatus.success,
              summary: '已读取',
              data: {
                'url': 'https://a.example/',
                'title': '已读页面',
                'processedContent': '正文',
              },
            ).toJson(),
            'agentTurnId': 8,
          },
        ),
        _buildMessage(
          id: 3,
          text: answer,
          role: MessageRole.assistant,
          contentType: MessageContentType.plainText,
          payloadJson: const {'isFinalAnswer': true, 'agentTurnId': 8},
        ),
      ]);
      await tester.pumpAndSettle();

      final block = tester.widget<FinalResponseBlock>(_findCompletedFinalBlock());
      expect(block.text, answer);
      expect(block.references!.sources.map((s) => s.title), ['已读页面', '另一个']);
      expect(block.references!.sources.map((s) => s.retrieved), [true, false]);
      final sources = find.byTooltip('查看来源（2 个）');
      expect(sources, findsOneWidget);
      expect(find.text('已读页面'), findsNothing);
      await tester.tap(sources);
      await tester.pumpAndSettle();
      expect(find.text('已读页面'), findsOneWidget);
      expect(find.text('已读并引用'), findsOneWidget);
      expect(find.text('仅引用'), findsOneWidget);
    });

    testWidgets('tool result renders as collapsed summary row', (tester) async {
      await _pumpMessageList(
        tester,
        messages: [
          _buildMessage(
            text: 'Tool fallback text',
            role: MessageRole.assistant,
            contentType: MessageContentType.toolResult,
            payloadJson: const ToolResult(
              toolName: 'search_chat_history',
              status: ToolExecutionStatus.success,
              summary: '已执行：搜索历史记录',
              data: {'matchCount': 2},
            ).toJson(),
          ),
        ],
      );

      expect(find.byType(ToolInlineStepRow), findsOneWidget);
      expect(find.text('已执行：搜索历史记录'), findsOneWidget);
      expect(find.byType(AnimatedSwitcher), findsOneWidget);
    });

    testWidgets('saved questions with equal timestamps retain their own rows',
        (tester) async {
      final shared = DateTime(2026, 1, 1);
      await _pumpMessageList(tester, messages: [
        for (var i = 1; i <= 2; i++)
          _buildMessage(
            id: i,
            text: 'question $i',
            role: MessageRole.user,
            timestamp: shared,
            contentType: MessageContentType.plainText,
          ),
      ]);

      final sliver = tester.widget<SliverList>(find.descendant(
        of: find.byType(ChatMessageList),
        matching: find.byType(SliverList),
      ));
      for (final row in tester.widgetList<ChatTimelineRow>(
        find.byType(ChatTimelineRow),
      )) {
        final key = ValueKey('timeline-block-${row.item.stableKey}');
        expect(sliver.delegate.findIndexByKey(key), row.item.userMessage!.id);
      }
      expect(find.byType(ChatTimelineRow), findsNWidgets(2));
    });

    testWidgets('ambiguous timeline keys cannot relocate a sliver child',
        (tester) async {
      final shared = DateTime(2026, 1, 1);
      final distinct = shared.add(const Duration(seconds: 1));
      await _pumpMessageList(tester, messages: [
        for (var i = 1; i <= 3; i++)
          _buildMessage(
            text: 'question $i',
            role: MessageRole.user,
            timestamp: i < 3 ? shared : distinct,
            contentType: MessageContentType.plainText,
          ),
      ]);

      final sliver = tester.widget<SliverList>(find.descendant(
        of: find.byType(ChatMessageList),
        matching: find.byType(SliverList),
      ));
      final delegate = sliver.delegate as SliverChildBuilderDelegate;
      final rows =
          tester.widgetList<ChatTimelineRow>(find.byType(ChatTimelineRow));
      final keys = rows
          .map((row) => ValueKey('timeline-block-${row.item.stableKey}'))
          .toList();
      expect(keys, hasLength(3));
      expect(keys[0], keys[1]);
      expect(delegate.findIndexByKey(keys.first), isNull);
      // The header takes slot zero. A collision must not disable other keys.
      expect(delegate.findIndexByKey(keys.last), 3);
    });

    testWidgets('appending a reply animates only the new timeline row',
        (tester) async {
      final start = DateTime(2026, 1, 1);
      await _pumpMessageList(tester, messages: [
        _buildMessage(
          id: 1,
          text: '早先的问题',
          role: MessageRole.user,
          timestamp: start,
          contentType: MessageContentType.plainText,
        ),
      ]);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ChatMessageList)),
        listen: false,
      );
      final messages = container.read(selectedMessagesNotifierProvider);
      messages.addMessage(_buildMessage(
        id: 2,
        text: '答复',
        role: MessageRole.assistant,
        timestamp: start.add(const Duration(seconds: 1)),
        contentType: MessageContentType.plainText,
      ));
      await tester.pump();
      Iterable<bool> flags() => tester
          .widgetList<ChatTimelineRow>(find.byType(ChatTimelineRow))
          .map((row) => row.shouldAnimate);
      expect(flags(), [false, true]);
      final growth = find.byType(MessageGrowthAnimation);
      final entrance = tester.element(growth);
      double opacity() => tester
          .widget<Opacity>(
              find.descendant(of: growth, matching: find.byType(Opacity)).first)
          .opacity;
      await tester.pump(const Duration(milliseconds: 40));
      final middle = opacity();
      expect(middle, inExclusiveRange(0, 1));
      messages.appendToMessage(2, '增量');
      await tester.pump();
      expect(flags(), [false, false]);
      expect(tester.element(growth), same(entrance));
      expect(opacity(), middle);
      await tester.pump(const Duration(milliseconds: 40));
      expect(opacity(), inExclusiveRange(middle, 1));
      await tester.pump(const Duration(milliseconds: 180));
      expect(opacity(), 1);
      messages.setMessages([...container.read(messagesProvider)]);
      await tester.pump();
      expect(flags(), [false, false]);
      expect(opacity(), 1);
      expect(find.textContaining('答复增量'), findsOneWidget);
    });

    ChatMessage question(int id) => _buildMessage(
          id: id,
          role: MessageRole.user,
          text: '问题 $id',
          timestamp: DateTime(2026, 1, 1, 10, id),
          contentType: MessageContentType.plainText,
        );

    testWidgets('opening a preparing conversation does not replay its question',
        (tester) async {
      await _pumpMessageList(
        tester,
        messages: [question(1)],
        sendPhase: ChatSendPhase.preparing,
      );
      expect(find.text('问题 1'), findsOneWidget);
      expect(find.byType(MessageGrowthAnimation), findsNothing);
    });

    testWidgets('paging, leaving history and switching groups skip entrances',
        (tester) async {
      await _pumpMessageList(tester, messages: [question(2), question(3)]);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ChatMessageList)),
        listen: false,
      );
      final growth = find.byType(MessageGrowthAnimation);
      expect(growth, findsNothing);
      final messages = container.read(selectedMessagesNotifierProvider);
      messages.insertMessages(0, [question(1)]);
      await tester.pump();
      expect(growth, findsNothing);
      final window = container.read(readingWindowProvider.notifier);
      window.state = (
        messages: [question(1)],
        hasOlder: false,
        hasNewer: true,
      );
      await tester.pump();
      messages.addMessage(question(4));
      await tester.pump();
      expect(growth, findsNothing);
      window.state = null;
      await tester.pump();
      expect(growth, findsNothing);
      messages.addMessage(question(5));
      await tester.pump();
      expect(growth, findsOneWidget);
      container.read(currentGroupProvider.notifier).state =
          ChatGroup(id: 2, title: '另一段对话');
      container.read(selectedMessagesNotifierProvider).setMessages(
          [for (var id = 1; id <= 5; id++) question(id)]);
      await tester.pump();
      expect(growth, findsNothing);
    });

    testWidgets('newly appended assistant row uses restrained growth motion',
        (tester) async {
      await _pumpMessageList(tester, messages: [
        _buildMessage(
          id: 1,
          text: '先前消息',
          role: MessageRole.assistant,
          contentType: MessageContentType.plainText,
        ),
      ]);
      expect(find.byType(MessageGrowthAnimation), findsNothing);
      final container = ProviderScope.containerOf(
          tester.element(find.byType(ChatMessageList)), listen: false);
      container.read(selectedMessagesNotifierProvider).addMessage(_buildMessage(
        id: 2,
        text: '新消息',
        role: MessageRole.assistant,
        contentType: MessageContentType.plainText,
      ));
      await tester.pump();

      final animation = tester.widget<MessageGrowthAnimation>(
        find.byType(MessageGrowthAnimation).last,
      );
      expect(animation.offsetY, 6);
      expect(animation.beginScale, 1);
      final growth = find.byType(MessageGrowthAnimation);
      final message = tester.element(find.text('新消息'));
      double opacity() => tester
          .widget<Opacity>(
              find.descendant(of: growth, matching: find.byType(Opacity)).first)
          .opacity;
      void expectSettled() {
        expect(tester.element(find.text('新消息')), same(message));
        expect(opacity(), 1);
        final transform = tester.widget<Transform>(
            find.descendant(of: growth, matching: find.byType(Transform)).first);
        expect(transform.transform.isIdentity(), isTrue);
        expect(tester.hasRunningAnimations, isFalse);
      }

      await tester.pump(const Duration(milliseconds: 40));
      expect(opacity(), inExclusiveRange(0, 1));
      final dispatcher = tester.platformDispatcher;
      addTearDown(dispatcher.clearAccessibilityFeaturesTestValue);
      dispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      await tester.pump();
      expectSettled();
      dispatcher.clearAccessibilityFeaturesTestValue();
      await tester.pump();
      expectSettled();
      await tester.pump(const Duration(milliseconds: 40));
      expectSettled();
    });

    testWidgets('scrolling to a missed live append never replays its entrance',
        (tester) async {
      await _pumpMessageList(tester, messages: [
        for (var id = 1; id <= 48; id++) question(id),
      ]);
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ChatMessageList)),
        listen: false,
      );
      final scroll = container.read(scrollControllerProvider);
      scroll.jumpTo(0);
      await tester.pumpAndSettle();
      container.read(selectedMessagesNotifierProvider).addMessage(question(49));
      await tester.pump();
      expect(find.text('问题 49'), findsNothing);
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pump();
      expect(find.text('问题 49'), findsOneWidget);
      expect(find.byType(MessageGrowthAnimation), findsNothing);
    });

    testWidgets(
        'completed assistant markdown block exposes a stable timeline key',
        (tester) async {
      await _pumpMessageList(
        tester,
        messages: [
          ChatMessage(
            id: 1,
            text: '问题',
            role: MessageRole.user,
            status: MessageStatus.completed,
            contentType: MessageContentType.plainText,
          ),
          ChatMessage(
            id: 2,
            text: '# Title\n\nParagraph',
            role: MessageRole.assistant,
            status: MessageStatus.completed,
            contentType: MessageContentType.plainText,
          ),
        ],
      );

      expect(
        find.byKey(const ValueKey('timeline-block-0_1-analysis-1')),
        findsOneWidget,
      );
    });

    RuntimeStreamingPreviewState previewForCall(
      String call, {
      int second = 0,
      String source = '<div>1</div>',
    }) {
      final start = DateTime(2026, 5, 29, 14);
      final updated = start.add(Duration(seconds: second));
      return RuntimeStreamingPreviewState(messages: [
        RuntimeStreamingPreviewMessage(
          messageId: 'preview_message',
          createdAt: start,
          updatedAt: updated,
          blocks: [
            RuntimeStreamingPreviewBlock(
              contentBlockId: 'preview_message:block:0',
              blockType: StreamingContentBlockType.toolUse,
              createdAt: start,
              updatedAt: updated,
              toolUseId: call,
              toolName: 'create_visualization',
              text: jsonEncode({
                'id': 'demo',
                'type': 'html',
                'title': 'Demo',
                'source': source,
              }),
            ),
          ],
        ),
      ]);
    }

    Future<RuntimeStreamingPreviewController> pumpPreview(
        WidgetTester tester) async {
      await _pumpMessageList(
        tester,
        messages: [
          _buildMessage(
            id: 1,
            text: '做个 artifact',
            role: MessageRole.user,
            contentType: MessageContentType.plainText,
          ),
        ],
        runtimePreviewState: previewForCall('call_1'),
      );
      return ProviderScope.containerOf(
        tester.element(find.byType(ChatMessageList)),
        listen: false,
      ).read(selectedRuntimeStreamingPreviewNotifierProvider);
    }

    testWidgets(
        'runtime preview block keeps the same timeline row key when updatedAt changes',
        (tester) async {
      final notifier = await pumpPreview(tester);
      final preview = find.byType(ArtifactPreviewSurface);
      final row =
          find.ancestor(of: preview, matching: find.byType(ChatTimelineRow));
      final initialRow = tester.element(row);
      final initialPreview = tester.element(preview);

      const update = '<div>12</div>';
      notifier.state = previewForCall('call_1', second: 1, source: update);
      await tester.pump();

      expect(tester.widget<ArtifactPreviewSurface>(preview).source, update);
      expect(tester.element(row), same(initialRow));
      expect(tester.element(preview), same(initialPreview));
    });

    testWidgets(
        'runtime artifact preview row key uses provider call logical identity',
        (tester) async {
      final notifier = await pumpPreview(tester);
      final preview = find.byType(ArtifactPreviewSurface);
      final row =
          find.ancestor(of: preview, matching: find.byType(ChatTimelineRow));
      final initialRow = tester.element(row);
      expect(tester.widget<ArtifactPreviewSurface>(preview).providerCallId,
          'call_1');

      notifier.state = previewForCall('call_1', second: 1);
      await tester.pump();
      expect(tester.element(row), same(initialRow));

      // Identical document, block and timestamps from a different call.
      notifier.state = previewForCall('call_2', second: 1);
      await tester.pump();

      expect(tester.widget<ArtifactPreviewSurface>(preview).providerCallId,
          'call_2');
      expect(tester.element(row), isNot(same(initialRow)));
    });

    testWidgets(
        'artifact preview element stays stable when final response is appended after it',
        (tester) async {
      final container = ProviderContainer(
        overrides: [
          hasMoreMessagesProvider.overrideWith((ref) => false),
          chatSendStateForGroupProvider.overrideWith(
            (ref, groupId) => ChatSendStateNotifier()
              ..update(
                phase: ChatSendPhase.streamingResponse,
                isGenerating: true,
              ),
          ),
        ],
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        container.dispose();
      });

      container.read(selectedMessagesNotifierProvider).setMessages([
        ChatMessage(
          id: 1,
          text: '做个 artifact',
          role: MessageRole.user,
          status: MessageStatus.completed,
          contentType: MessageContentType.plainText,
          timestamp: DateTime(2026, 5, 29, 14, 0, 0),
        ),
      ]);
      container.read(selectedRuntimeStreamingPreviewNotifierProvider).state =
          RuntimeStreamingPreviewState(
        messages: [
          RuntimeStreamingPreviewMessage(
            messageId: 'preview_message',
            createdAt: DateTime(2026, 5, 29, 14, 0, 0),
            updatedAt: DateTime(2026, 5, 29, 14, 0, 1),
            blocks: [
              RuntimeStreamingPreviewBlock(
                contentBlockId: 'preview_message:tool:call_preview_1',
                blockType: StreamingContentBlockType.toolUse,
                createdAt: DateTime(2026, 5, 29, 14, 0, 0),
                updatedAt: DateTime(2026, 5, 29, 14, 0, 1),
                toolUseId: 'call_preview_1',
                toolName: 'create_visualization',
                text:
                    '{"id":"demo-artifact","type":"html","title":"Demo","source":"<div>1</div>"}',
              ),
            ],
          ),
        ],
      );

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: const Scaffold(
              body: ChatMessageList(),
            ),
          ),
        ),
      );
      await tester.pump();

      final previewFinder = find.byType(ArtifactPreviewSurface);
      final initialElement = tester.element(previewFinder);
      final original = container.read(runtimeStreamingPreviewStateProvider);
      final message = original.messages.single;
      final block = message.blocks.single;
      final controller =
          container.read(selectedRuntimeStreamingPreviewNotifierProvider);
      void appendHtml(String partial) {
        controller.state = original.copyWith(messages: [
          message.copyWith(blocks: [
            block.copyWith(
              text:
                  '{"id":"demo-artifact","type":"html","title":"Demo","source":"$partial',
            ),
          ]),
        ]);
      }

      appendHtml('<div>');
      await tester.pump();
      final placeholder = container.read(chatTimelineProjectionProvider);
      appendHtml('<div>12');
      await tester.pump();
      // A growing document is available to diagnostics without invalidating
      // the entire timeline until something visible changes.
      expect(
          container
              .read(runtimeStreamingPreviewStateProvider)
              .messages
              .single
              .blocks
              .single
              .text,
          endsWith('<div>12'));
      expect(container.read(chatTimelineProjectionProvider), same(placeholder));
      // Commit the changed markup first. Only the following text append
      // should retain the very same surface with this updated source.
      appendHtml('<div>12</div>');
      await tester.pump();
      final updatedSurface =
          tester.widget<ArtifactPreviewSurface>(previewFinder);
      expect(updatedSurface.source, '<div>12</div>');
      expect(tester.element(previewFinder), same(initialElement));

      container.read(selectedRuntimeStreamingPreviewNotifierProvider).state =
          RuntimeStreamingPreviewState(
        messages: [
          RuntimeStreamingPreviewMessage(
            messageId: 'preview_message',
            createdAt: DateTime(2026, 5, 29, 14, 0, 0),
            updatedAt: DateTime(2026, 5, 29, 14, 0, 2),
            blocks: [
              RuntimeStreamingPreviewBlock(
                contentBlockId: 'preview_message:tool:call_preview_1',
                blockType: StreamingContentBlockType.toolUse,
                createdAt: DateTime(2026, 5, 29, 14, 0, 0),
                updatedAt: DateTime(2026, 5, 29, 14, 0, 1),
                toolUseId: 'call_preview_1',
                toolName: 'create_visualization',
                text:
                    '{"id":"demo-artifact","type":"html","title":"Demo","source":"<div>12</div>"}',
              ),
              RuntimeStreamingPreviewBlock(
                contentBlockId: 'preview_message:block:1:text',
                blockType: StreamingContentBlockType.text,
                createdAt: DateTime(2026, 5, 29, 14, 0, 1),
                updatedAt: DateTime(2026, 5, 29, 14, 0, 2),
                text: '这是最终回答',
              ),
            ],
          ),
        ],
      );

      await tester.pump();

      expect(
        find.byKey(const ValueKey('timeline-block-artifact:call_preview_1')),
        findsOneWidget,
      );
      expect(
        identical(initialElement, tester.element(previewFinder)),
        isTrue,
      );
      expect(tester.widget<ArtifactPreviewSurface>(previewFinder),
          same(updatedSurface));
      expect(container.read(chatTimelineProjectionProvider),
          isNot(same(placeholder)));
    });

    testWidgets(
        'assistant row keeps the same element when earlier timeline rows are inserted',
        (tester) async {
      final container = ProviderContainer(
        overrides: [
          hasMoreMessagesProvider.overrideWith((ref) => false),
          chatSendStateForGroupProvider.overrideWith(
            (ref, groupId) => ChatSendStateNotifier()
              ..update(
                phase: ChatSendPhase.idle,
                isGenerating: false,
              ),
          ),
        ],
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        container.dispose();
      });

      container.read(selectedMessagesNotifierProvider).setMessages([
        ChatMessage(
          id: 30,
          text: '当前问题',
          role: MessageRole.user,
          status: MessageStatus.completed,
          contentType: MessageContentType.plainText,
          timestamp: DateTime(2026, 5, 29, 14, 0, 0),
        ),
        ChatMessage(
          id: 31,
          text: '当前回答',
          role: MessageRole.assistant,
          status: MessageStatus.completed,
          contentType: MessageContentType.plainText,
          timestamp: DateTime(2026, 5, 29, 14, 0, 2),
        ),
      ]);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: const Scaffold(
              body: ChatMessageList(),
            ),
          ),
        ),
      );
      await tester.pump();

      final initialElement = tester.element(
        find.byKey(const ValueKey('timeline-block-0_30-analysis-1')),
      );

      container.read(selectedMessagesNotifierProvider).setMessages([
        ChatMessage(
          id: 10,
          text: '更早的问题',
          role: MessageRole.user,
          status: MessageStatus.completed,
          contentType: MessageContentType.plainText,
          timestamp: DateTime(2026, 5, 29, 13, 59, 0),
        ),
        ChatMessage(
          id: 11,
          text: '更早的回答',
          role: MessageRole.assistant,
          status: MessageStatus.completed,
          contentType: MessageContentType.plainText,
          timestamp: DateTime(2026, 5, 29, 13, 59, 30),
        ),
        ChatMessage(
          id: 30,
          text: '当前问题',
          role: MessageRole.user,
          status: MessageStatus.completed,
          contentType: MessageContentType.plainText,
          timestamp: DateTime(2026, 5, 29, 14, 0, 0),
        ),
        ChatMessage(
          id: 31,
          text: '当前回答',
          role: MessageRole.assistant,
          status: MessageStatus.completed,
          contentType: MessageContentType.plainText,
          timestamp: DateTime(2026, 5, 29, 14, 0, 2),
        ),
      ]);
      await tester.pump();

      expect(
        identical(
          initialElement,
          tester.element(
            find.byKey(const ValueKey('timeline-block-0_30-analysis-1')),
          ),
        ),
        isTrue,
      );
    });

    testWidgets(
        'adding a later streaming message does not downgrade previous completed markdown block',
        (tester) async {
      final container = ProviderContainer(
        overrides: [
          hasMoreMessagesProvider.overrideWith((ref) => false),
          chatSendStateForGroupProvider.overrideWith(
            (ref, groupId) => ChatSendStateNotifier()
              ..update(
                phase: ChatSendPhase.idle,
                isGenerating: false,
              ),
          ),
        ],
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        container.dispose();
      });

      container.read(selectedMessagesNotifierProvider).setMessages([
        ChatMessage(
          id: 1,
          text: '问题一',
          role: MessageRole.user,
          status: MessageStatus.completed,
          contentType: MessageContentType.plainText,
        ),
        ChatMessage(
          id: 2,
          text: '# Title\n\nParagraph',
          role: MessageRole.assistant,
          status: MessageStatus.completed,
          contentType: MessageContentType.plainText,
        ),
      ]);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: const Scaffold(
              body: ChatMessageList(),
            ),
          ),
        ),
      );

      expect(_findCompletedFinalBlock(), findsOneWidget);
      expect(_findStreamingFinalBlock(), findsNothing);
      expect(find.text('Title'), findsOneWidget);

      container.read(selectedMessagesNotifierProvider).addMessage(
            ChatMessage(
              id: 3,
              text: '问题二',
              role: MessageRole.user,
              status: MessageStatus.completed,
              contentType: MessageContentType.plainText,
            ),
          );
      container.read(selectedMessagesNotifierProvider).addMessage(
            ChatMessage(
              id: 4,
              text: '还在生成',
              role: MessageRole.assistant,
              status: MessageStatus.generating,
              contentType: MessageContentType.plainText,
            ),
          );
      container.read(selectedChatSendNotifierProvider).update(
            phase: ChatSendPhase.streamingResponse,
            isGenerating: true,
          );
      await tester.pump();

      // Two final-response blocks coexist after the second turn starts:
      // the first turn's completed answer plus the streaming answer for the
      // new turn. Phase is differentiated by the `isStreaming` flag instead
      // of two widget types.
      expect(_findCompletedFinalBlock(), findsOneWidget);
      expect(_findStreamingFinalBlock(), findsOneWidget);
      expect(
        find.byKey(const ValueKey('timeline-block-0_1-analysis-1')),
        findsOneWidget,
      );
      expect(find.text('Title'), findsOneWidget);
    });

    testWidgets('latest tool workflow shows running tail on the tool block',
        (tester) async {
      await _pumpMessageList(
        tester,
        messages: [
          _buildMessage(
            text: 'Custom invocation',
            role: MessageRole.assistant,
            contentType: MessageContentType.toolInvocation,
            payloadJson: const ToolInvocation(
              toolName: 'web_search',
              arguments: {'query': 'OpenAI latest news'},
              status: ToolInvocationStatus.running,
              summary: '正在执行工具：联网搜索',
              requiresConfirmation: false,
            ).toJson(),
          ),
        ],
        sendPhase: ChatSendPhase.executingTool,
      );

      expect(find.byKey(const ValueKey('latest-message-running-tail')),
          findsOneWidget);
      expect(find.text('正在联网搜索'), findsOneWidget);
    });

    testWidgets('parallel active tools degrade to generic running text',
        (tester) async {
      await _pumpMessageList(
        tester,
        messages: [
          _buildMessage(
            text: '帮我查一下并读取网页',
            role: MessageRole.user,
            contentType: MessageContentType.plainText,
          ),
          _buildMessage(
            text: '正在执行工具：联网搜索',
            role: MessageRole.assistant,
            contentType: MessageContentType.toolInvocation,
            payloadJson: const ToolInvocation(
              toolName: 'web_search',
              arguments: {'query': 'OpenAI latest news'},
              status: ToolInvocationStatus.running,
              summary: '正在执行工具：联网搜索',
              requiresConfirmation: false,
            ).toJson(),
          ),
          _buildMessage(
            text: '正在执行工具：读取网页',
            role: MessageRole.assistant,
            contentType: MessageContentType.toolInvocation,
            payloadJson: const ToolInvocation(
              toolName: 'fetch_webpage',
              arguments: {'url': 'https://openai.com'},
              status: ToolInvocationStatus.running,
              summary: '正在执行工具：读取网页',
              requiresConfirmation: false,
            ).toJson(),
          ),
        ],
        sendPhase: ChatSendPhase.executingTool,
      );

      expect(find.byKey(const ValueKey('latest-message-running-tail')),
          findsOneWidget);
      expect(find.text('正在执行工具'), findsOneWidget);
    });

    testWidgets('single remaining tool keeps specific text after other result',
        (tester) async {
      await _pumpMessageList(
        tester,
        messages: [
          _buildMessage(
            text: '帮我查一下并读取网页',
            role: MessageRole.user,
            contentType: MessageContentType.plainText,
          ),
          _buildMessage(
            text: '正在执行工具：联网搜索',
            role: MessageRole.assistant,
            contentType: MessageContentType.toolInvocation,
            payloadJson: const ToolInvocation(
              toolName: 'web_search',
              arguments: {'query': 'OpenAI latest news'},
              status: ToolInvocationStatus.running,
              summary: '正在执行工具：联网搜索',
              requiresConfirmation: false,
            ).toJson(),
          ),
          _buildMessage(
            text: '正在执行工具：读取网页',
            role: MessageRole.assistant,
            contentType: MessageContentType.toolInvocation,
            payloadJson: const ToolInvocation(
              toolName: 'fetch_webpage',
              arguments: {'url': 'https://openai.com'},
              status: ToolInvocationStatus.running,
              summary: '正在执行工具：读取网页',
              requiresConfirmation: false,
            ).toJson(),
          ),
          _buildMessage(
            text: '已找到 5 条结果',
            role: MessageRole.assistant,
            contentType: MessageContentType.toolResult,
            payloadJson: const ToolResult(
              toolName: 'web_search',
              status: ToolExecutionStatus.success,
              summary: '已找到 5 条结果',
            ).toJson(),
          ),
        ],
        sendPhase: ChatSendPhase.executingTool,
      );

      expect(find.byKey(const ValueKey('latest-message-running-tail')),
          findsOneWidget);
      expect(find.text('正在读取网页'), findsOneWidget);
    });

    testWidgets(
        'completed tool falls back to planning text instead of stale tool text',
        (tester) async {
      await _pumpMessageList(
        tester,
        messages: [
          _buildMessage(
            text: '帮我搜一下',
            role: MessageRole.user,
            contentType: MessageContentType.plainText,
          ),
          _buildMessage(
            text: '准备执行工具：联网搜索',
            role: MessageRole.assistant,
            contentType: MessageContentType.toolInvocation,
            payloadJson: const ToolInvocation(
              toolName: 'web_search',
              arguments: {'query': 'OpenAI latest news'},
              status: ToolInvocationStatus.proposed,
              summary: '准备执行工具：联网搜索',
              requiresConfirmation: false,
            ).toJson(),
          ),
          _buildMessage(
            text: '正在执行工具：联网搜索',
            role: MessageRole.assistant,
            contentType: MessageContentType.toolInvocation,
            payloadJson: const ToolInvocation(
              toolName: 'web_search',
              arguments: {'query': 'OpenAI latest news'},
              status: ToolInvocationStatus.running,
              summary: '正在执行工具：联网搜索',
              requiresConfirmation: false,
            ).toJson(),
          ),
        ],
        sendPhase: ChatSendPhase.executingTool,
      );
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ChatMessageList)),
        listen: false,
      );
      final running = container.read(activeTurnStatusPresentationProvider)!;
      expect(running.phase, ActiveTurnStatusPhase.executingTool);
      expect(running.toolName, 'web_search');
      expect(find.textContaining(running.text), findsOneWidget);

      container.read(selectedMessagesNotifierProvider).addMessage(_buildMessage(
            text: '已找到 5 条结果',
            role: MessageRole.assistant,
            contentType: MessageContentType.toolResult,
            payloadJson: const ToolResult(
              toolName: 'web_search',
              status: ToolExecutionStatus.success,
              summary: '已找到 5 条结果',
            ).toJson(),
          ));
      await tester.pump();
      final theme = Theme.of(tester.element(find.byType(ChatMessageList)));
      await tester.pump(theme.extension<AppMotion>()!.standard);

      final next = container.read(activeTurnStatusPresentationProvider)!;
      expect(next.phase, ActiveTurnStatusPhase.planning);
      expect(next.text.trim(), isNotEmpty);
      expect(next.text, isNot(running.text));
      expect(find.textContaining(next.text), findsOneWidget);
      expect(find.textContaining(running.text), findsNothing);
    });

    testWidgets('external action tool result renders as inline step row',
        (tester) async {
      await _pumpMessageList(
        tester,
        messages: [
          _buildMessage(
            text: 'Reminder created',
            role: MessageRole.assistant,
            contentType: MessageContentType.toolResult,
            payloadJson: const ToolResult(
              toolName: 'create_reminder',
              status: ToolExecutionStatus.success,
              summary: '已发起提醒创建：设计评审',
              data: {
                'title': '设计评审',
                'dueAt': '明天 09:00',
              },
            ).toJson(),
          ),
        ],
      );

      expect(find.byType(ToolInlineStepRow), findsOneWidget);
      expect(find.text('已发起提醒创建：设计评审'), findsOneWidget);
    });

    testWidgets('actionable tool failure renders as exception card',
        (tester) async {
      await _pumpMessageList(
        tester,
        messages: [
          _buildMessage(
            text: 'Search failed',
            role: MessageRole.assistant,
            contentType: MessageContentType.toolResult,
            payloadJson: const ToolResult(
              toolName: 'web_search',
              status: ToolExecutionStatus.failure,
              summary: '联网搜索失败',
              data: {
                'query': 'latest openai',
                'reason': 'missing_api_key',
              },
              errorMessage: 'missing_api_key',
            ).toJson(),
          ),
        ],
      );

      expect(find.byType(WebSearchToolResultCard), findsOneWidget);
      expect(find.textContaining('latest openai'), findsOneWidget);
    });

    testWidgets(
        'unregistered tool invocation renders compact fallback workflow row',
        (tester) async {
      await _pumpMessageList(
        tester,
        messages: [
          _buildMessage(
            text: 'Invocation fallback text',
            role: MessageRole.assistant,
            contentType: MessageContentType.toolInvocation,
            payloadJson: const ToolInvocation(
              toolName: 'Read',
              arguments: {'file_path': 'README.md'},
              status: ToolInvocationStatus.running,
              summary: '正在执行工具：读取文件',
              requiresConfirmation: false,
            ).toJson(),
          ),
        ],
        registry: const ToolUiRendererRegistry(renderers: []),
      );

      expect(find.byType(ToolWorkflowCard), findsNothing);
      expect(find.byType(ToolInlineStepRow), findsOneWidget);
      expect(find.text('正在执行工具：读取文件'), findsWidgets);
    });

    testWidgets('registered tool renderer overrides workflow fallback', (
      tester,
    ) async {
      await _pumpMessageList(
        tester,
        messages: [
          _buildMessage(
            text: 'Custom invocation',
            role: MessageRole.assistant,
            contentType: MessageContentType.toolInvocation,
            payloadJson: const ToolInvocation(
              toolName: 'Write',
              arguments: {'file_path': 'docs/plan.md'},
              status: ToolInvocationStatus.running,
              summary: '准备写入 docs/plan.md',
              requiresConfirmation: false,
            ).toJson(),
          ),
        ],
        registry: const ToolUiRendererRegistry(
          renderers: [_FakeWriteWorkflowRenderer()],
        ),
      );

      expect(find.text('custom workflow renderer'), findsOneWidget);
      expect(find.byType(ToolWorkflowCard), findsNothing);
    });

    testWidgets(
        'create artifact guideline shows a lightweight hint instead of fallback workflow card',
        (tester) async {
      await _pumpMessageList(
        tester,
        messages: [
          _buildMessage(
            text: '读取 artifact guideline',
            role: MessageRole.assistant,
            contentType: MessageContentType.toolInvocation,
            payloadJson: const ToolInvocation(
              toolName: 'create_visualization__guideline',
              arguments: {},
              status: ToolInvocationStatus.running,
              summary: '正在读取 artifact guideline',
              requiresConfirmation: false,
            ).toJson(),
          ),
          _buildMessage(
            text: '已返回 artifact guideline',
            role: MessageRole.assistant,
            contentType: MessageContentType.toolResult,
            payloadJson: const ToolResult(
              toolName: 'create_visualization__guideline',
              status: ToolExecutionStatus.success,
              summary: '已返回 artifact guideline',
              data: {
                'host': {'rootSelector': '#artifact-root'},
                'tokens': {'surface': 'artifactSurface'},
              },
            ).toJson(),
          ),
        ],
      );
      await tester.pumpAndSettle();

      expect(find.byType(CompactToolRow), findsAtLeastNWidgets(1));
      expect(find.text('已加载可视化规范'), findsAtLeastNWidgets(1));
      expect(find.byType(ToolWorkflowCard), findsNothing);
      expect(find.text('#artifact-root'), findsNothing);
      expect(find.text('artifactSurface'), findsNothing);
    });

    testWidgets('renderer phase visibility can hide proposed workflow blocks', (
      tester,
    ) async {
      await _pumpMessageList(
        tester,
        messages: [
          _buildMessage(
            text: 'Custom invocation',
            role: MessageRole.assistant,
            contentType: MessageContentType.toolInvocation,
            payloadJson: const ToolInvocation(
              toolName: 'Write',
              arguments: {'file_path': 'docs/plan.md'},
              status: ToolInvocationStatus.proposed,
              summary: '准备写入 docs/plan.md',
              requiresConfirmation: false,
            ).toJson(),
          ),
        ],
        registry: const ToolUiRendererRegistry(
          renderers: [_FakeHideProposedWorkflowRenderer()],
        ),
      );

      expect(find.text('custom workflow renderer'), findsNothing);
      expect(find.byType(ToolWorkflowCard), findsNothing);
    });

    testWidgets('write proposed phase stays hidden with real renderer', (
      tester,
    ) async {
      await _pumpMessageList(
        tester,
        messages: [
          _buildMessage(
            text: '准备写入 docs/plan.md',
            role: MessageRole.assistant,
            contentType: MessageContentType.toolInvocation,
            payloadJson: const ToolInvocation(
              toolName: 'Write',
              arguments: {'file_path': 'docs/plan.md'},
              status: ToolInvocationStatus.proposed,
              summary: '准备写入 docs/plan.md',
              requiresConfirmation: false,
            ).toJson(),
          ),
        ],
      );

      expect(find.byType(ToolWorkflowCard), findsNothing);
      expect(find.text('准备写入 docs/plan.md'), findsNothing);
    });

    testWidgets('web search proposed phase stays hidden with real renderer', (
      tester,
    ) async {
      await _pumpMessageList(
        tester,
        messages: [
          _buildMessage(
            text: '准备搜索 OpenAI 最新消息',
            role: MessageRole.assistant,
            contentType: MessageContentType.toolInvocation,
            payloadJson: const ToolInvocation(
              toolName: 'web_search',
              arguments: {'query': 'latest openai'},
              status: ToolInvocationStatus.proposed,
              summary: '准备搜索 OpenAI 最新消息',
              requiresConfirmation: false,
            ).toJson(),
          ),
        ],
      );

      expect(find.byType(ToolWorkflowCard), findsNothing);
      expect(find.text('准备搜索 OpenAI 最新消息'), findsNothing);
    });

    testWidgets('ask user question proposed workflow stays hidden',
        (tester) async {
      await _pumpMessageList(
        tester,
        messages: [
          _buildMessage(
            text: '请先补充信息',
            role: MessageRole.assistant,
            contentType: MessageContentType.toolInvocation,
            payloadJson: const {
              'toolName': 'ask_user_question',
              'arguments': {
                'questions': [
                  {
                    'id': 'storage_layer',
                    'header': 'Storage',
                    'question': 'Which storage layer should we use?',
                    'multiSelect': false,
                    'options': [],
                  },
                ],
              },
              'status': 'proposed',
              'summary': '请先补充信息',
              'requiresConfirmation': false,
            },
          ),
        ],
      );

      expect(find.byType(ToolWorkflowCard), findsNothing);
      expect(find.text('请先补充信息'), findsNothing);
    });

    testWidgets('ask user question prompt renders compact placeholder card',
        (tester) async {
      await _pumpMessageList(
        tester,
        messages: [
          _buildMessage(
            text: '需要更多信息',
            role: MessageRole.assistant,
            contentType: MessageContentType.askUserQuestionPrompt,
            payloadJson: const {
              'type': 'prompt',
              'agentTurnId': 42,
              'status': 'awaitingResponse',
              'questions': [
                {
                  'id': 'storage_layer',
                  'header': 'Storage',
                  'question': 'Which storage layer should we use?',
                  'multiSelect': false,
                  'options': [],
                },
              ],
            },
          ),
        ],
      );

      expect(find.byType(AskUserQuestionTimelineCard), findsOneWidget);
      expect(find.text('等待你补充信息'), findsOneWidget);
    });

    testWidgets('ask user question result renders compact answer card',
        (tester) async {
      await _pumpMessageList(
        tester,
        messages: [
          _buildMessage(
            text: '已提交答案',
            role: MessageRole.assistant,
            contentType: MessageContentType.askUserQuestionResult,
            payloadJson: const {
              'type': 'result',
              'agentTurnId': 42,
              'status': 'submitted',
              'questions': [
                {
                  'id': 'storage_layer',
                  'header': 'Storage',
                  'question': 'Which storage layer should we use?',
                  'multiSelect': false,
                  'options': [],
                },
                {
                  'id': 'offline_mode',
                  'header': 'Offline',
                  'question': 'Do we need offline mode?',
                  'multiSelect': false,
                  'options': [],
                },
              ],
              'submittedAnswers': {
                'answersByQuestionId': {
                  'storage_layer': 'SQLite',
                  'offline_mode': '',
                },
              },
            },
          ),
        ],
      );

      expect(find.byType(AskUserQuestionResultCard), findsOneWidget);
      expect(find.text('已补充本回合信息'), findsOneWidget);
      expect(find.text('Which storage layer should we use?'), findsOneWidget);
      expect(find.text('Do we need offline mode?'), findsOneWidget);
      expect(find.text('SQLite'), findsOneWidget);
      expect(find.text('已跳过'), findsOneWidget);
      expect(find.text('storage_layer'), findsNothing);
      expect(find.text('offline_mode'), findsNothing);
    });

    testWidgets(
        'action confirmation renders workflow card without inline actions', (
      tester,
    ) async {
      await _pumpMessageList(
        tester,
        messages: [
          _buildMessage(
            text: 'Confirmation fallback text',
            role: MessageRole.assistant,
            contentType: MessageContentType.actionConfirmation,
            payloadJson: const ToolInvocation(
              toolName: 'create_reminder',
              arguments: {'title': '交周报'},
              status: ToolInvocationStatus.awaitingConfirmation,
              summary: '准备执行工具：创建提醒',
              requiresConfirmation: true,
            ).toJson(),
          ),
        ],
      );

      expect(find.byType(ToolInlineStepRow), findsOneWidget);
      expect(find.text('待确认'), findsOneWidget);
      expect(find.text('继续'), findsNothing);
    });

    testWidgets(
        'action confirmation keeps workflow status from execution policy payload',
        (tester) async {
      await _pumpMessageList(
        tester,
        messages: [
          _buildMessage(
            text: 'Confirmation fallback text',
            role: MessageRole.assistant,
            contentType: MessageContentType.actionConfirmation,
            payloadJson: {
              ...const ToolInvocation(
                toolName: 'create_reminder',
                arguments: {'title': '交周报'},
                status: ToolInvocationStatus.awaitingConfirmation,
                summary: '准备执行工具：创建提醒',
                requiresConfirmation: false,
              ).toJson(),
              'executionPolicy': 'require_confirmation',
              'toolAccess': const {
                'toolName': 'create_reminder',
                'executionPolicy': 'require_confirmation',
                'isVisibleToPlanner': true,
              },
            },
          ),
        ],
      );

      expect(find.byType(ToolInlineStepRow), findsOneWidget);
      expect(find.text('待确认'), findsOneWidget);
      expect(find.text('继续'), findsNothing);
    });

    testWidgets('invalid tool result payload falls back to plain text', (
      tester,
    ) async {
      await _pumpMessageList(
        tester,
        messages: [
          _buildMessage(
            text: 'Tool fallback text',
            role: MessageRole.assistant,
            contentType: MessageContentType.toolResult,
            payloadJson: {'unexpected': true},
          ),
        ],
      );

      expect(find.byType(ToolResultSummaryRow), findsNothing);
      expect(find.text('Tool fallback text'), findsOneWidget);
    });

    testWidgets('user messages render as anchor bubbles', (tester) async {
      await _pumpMessageList(
        tester,
        messages: [
          _buildMessage(
            text: 'User message',
            role: MessageRole.user,
            contentType: MessageContentType.toolResult,
          ),
        ],
      );

      expect(find.byType(UserAnchorBubble), findsOneWidget);
      expect(find.text('User message'), findsOneWidget);
    });

    testWidgets(
        'multi-turn conversations keep the latest turn anchor near the top', (
      tester,
    ) async {
      await _pumpMessageList(
        tester,
        messages: [
          _buildMessage(
            text: 'older user',
            timestamp: DateTime.utc(2026, 1, 1, 0, 1),
            role: MessageRole.user,
            contentType: MessageContentType.plainText,
          ),
          _buildMessage(
            text: 'older assistant',
            timestamp: DateTime.utc(2026, 1, 1, 0, 2),
            role: MessageRole.assistant,
            contentType: MessageContentType.plainText,
          ),
          _buildMessage(
            text: 'newer user',
            timestamp: DateTime.utc(2026, 1, 1, 0, 3),
            role: MessageRole.user,
            contentType: MessageContentType.plainText,
          ),
          _buildMessage(
            text: 'newer assistant',
            timestamp: DateTime.utc(2026, 1, 1, 0, 4),
            role: MessageRole.assistant,
            contentType: MessageContentType.plainText,
          ),
        ],
      );

      final replies = tester
          .widgetList<ChatTimelineRow>(find.byType(ChatTimelineRow))
          .where((row) => row.item.block != null);
      expect(
        replies.map((row) => (row.item.block!.turnId, row.item.block!.text)),
        [('0_user_1', 'older assistant'), ('0_user_2', 'newer assistant')],
      );

      final listBounds = tester.getRect(find.byType(ChatMessageList));
      final latestTurnTop = tester.getTopLeft(find.text('newer user')).dy;

      expect(latestTurnTop, lessThan(listBounds.center.dy));
    });

    testWidgets(
        'short conversations stay in the upper half instead of docking to the bottom',
        (tester) async {
      await _pumpMessageList(
        tester,
        messages: [
          _buildMessage(
            text: 'Short user turn',
            role: MessageRole.user,
            contentType: MessageContentType.plainText,
          ),
          _buildMessage(
            text: 'Short assistant turn',
            role: MessageRole.assistant,
            contentType: MessageContentType.plainText,
          ),
        ],
      );

      final listBounds = tester.getRect(find.byType(ChatMessageList));
      final bubbleTop = tester.getTopLeft(find.byType(UserAnchorBubble)).dy;

      expect(bubbleTop, lessThan(listBounds.center.dy));
    });

    testWidgets('finishing the first reply preserves the reading position',
        (tester) async {
      await _pumpMessageList(tester, messages: const []);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ChatMessageList)),
        listen: false,
      );
      final selection = container.read(currentGroupProvider.notifier);
      final draft = ChatGroup(title: 'New conversation');
      selection.state = draft;
      await tester.pump();

      // The first send can persist the draft and add the first user row
      // before a frame has rendered the newly assigned group ID.
      selection.state = draft.copyWith(id: 19);
      final send = container.read(selectedChatSendNotifierProvider);
      final messages = container.read(selectedMessagesNotifierProvider);
      send.setPhase(ChatSendPhase.preparing);
      messages.addMessage(_buildMessage(
        id: 1,
        text: 'Explain this',
        role: MessageRole.user,
        contentType: MessageContentType.plainText,
      ));
      await tester.pump();
      send.update(phase: ChatSendPhase.streamingResponse, isGenerating: true);
      messages.addMessage(_buildMessage(
        id: 2,
        text: List.generate(90, (i) => 'Paragraph $i').join('\n\n'),
        role: MessageRole.assistant,
        contentType: MessageContentType.plainText,
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      final scroll = container.read(scrollControllerProvider);
      expect(scroll.position.maxScrollExtent, greaterThan(500));
      scroll.jumpTo(200);
      await tester.pump();

      send.update(phase: ChatSendPhase.idle, isGenerating: false);
      await tester.pumpAndSettle();
      expect(scroll.offset, closeTo(200, 0.1));

      // A subsequent switch to a saved conversation still opens at the end.
      selection.state = ChatGroup(id: 20, title: 'Saved conversation');
      container.read(selectedMessagesNotifierProvider).setMessages([
        _buildMessage(
          id: 3,
          text: 'Older question',
          role: MessageRole.user,
          contentType: MessageContentType.plainText,
        ),
        _buildMessage(
          id: 4,
          text: List.generate(70, (i) => 'Old paragraph $i').join('\n\n'),
          role: MessageRole.assistant,
          contentType: MessageContentType.plainText,
        ),
      ]);
      await tester.pumpAndSettle();
      expect(scroll.position.maxScrollExtent, greaterThan(500));
      expect(scroll.position.extentAfter, closeTo(0, 0.1));
    });

    testWidgets('adding a new user message does not auto-scroll the timeline',
        (tester) async {
      final scrollController = ScrollController();
      final container = ProviderContainer(
        overrides: [
          hasMoreMessagesProvider.overrideWith((ref) => false),
          scrollControllerProvider.overrideWith((ref) => scrollController),
          chatSendStateForGroupProvider.overrideWith(
            (ref, groupId) => ChatSendStateNotifier()
              ..update(
                phase: ChatSendPhase.idle,
                isGenerating: false,
              ),
          ),
        ],
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        container.dispose();
        scrollController.dispose();
      });

      final baseTime = DateTime(2026, 5, 31, 12);
      container.read(selectedMessagesNotifierProvider).setMessages([
        for (var i = 0; i < 24; i++) ...[
          _buildMessage(
            id: i * 2 + 1,
            timestamp: baseTime.add(Duration(minutes: i * 2)),
            text: 'older user $i',
            role: MessageRole.user,
            contentType: MessageContentType.plainText,
          ),
          _buildMessage(
            id: i * 2 + 2,
            timestamp: baseTime.add(Duration(minutes: i * 2 + 1)),
            text: 'older assistant $i',
            role: MessageRole.assistant,
            contentType: MessageContentType.plainText,
          ),
        ],
      ]);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: const Scaffold(body: ChatMessageList()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final initialOffset = scrollController.offset;
      final targetOffset = (initialOffset + 180)
          .clamp(0.0, scrollController.position.maxScrollExtent);
      scrollController.jumpTo(targetOffset);
      await tester.pump();

      container.read(selectedMessagesNotifierProvider).addMessage(
            _buildMessage(
              text: 'new user turn',
              role: MessageRole.user,
              contentType: MessageContentType.plainText,
            ),
          );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      expect(scrollController.offset, closeTo(targetOffset, 0.1));
    });

    testWidgets(
        'floating visibility follows the active anchor and clears on completion during a scroll',
        (tester) async {
      final scrollController = ScrollController();
      final status = StateProvider<ActiveTurnStatusPresentation?>(
        (ref) => const ActiveTurnStatusPresentation(
          phase: ActiveTurnStatusPhase.planning,
          text: '正在规划下一步',
          turnId: 'turn-scroll',
          sourceMessageId: 48,
          sourceKind: ActiveTurnStatusSourceKind.toolEvent,
          allowFloating: true,
        ),
      );
      final container = ProviderContainer(
        overrides: [
          hasMoreMessagesProvider.overrideWith((ref) => false),
          scrollControllerProvider.overrideWith((ref) => scrollController),
          chatSendStateForGroupProvider.overrideWith(
            (ref, groupId) => ChatSendStateNotifier()
              ..update(
                phase: ChatSendPhase.preparing,
                isGenerating: false,
              ),
          ),
          activeTurnStatusPresentationProvider.overrideWith(
            (ref) => ref.watch(status),
          ),
        ],
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        container.dispose();
        scrollController.dispose();
      });

      final baseTime = DateTime(2026, 5, 31, 12);
      container.read(selectedMessagesNotifierProvider).setMessages([
        for (var i = 0; i < 24; i++) ...[
          _buildMessage(
            id: i * 2 + 1,
            timestamp: baseTime.add(Duration(minutes: i * 2)),
            text: 'older user $i',
            role: MessageRole.user,
            contentType: MessageContentType.plainText,
          ),
          _buildMessage(
            id: i * 2 + 2,
            timestamp: baseTime.add(Duration(minutes: i * 2 + 1)),
            text: 'older assistant $i',
            role: MessageRole.assistant,
            contentType: MessageContentType.plainText,
          ),
        ],
      ]);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: const Scaffold(
              body: SizedBox(
                height: 720,
                child: ChatMessageList(),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      await tester.pump();
      await tester.pump();
      await tester.pump();

      scrollController.jumpTo(scrollController.position.minScrollExtent);
      await tester.pump();
      await tester.pump();

      expect(
        container.read(activeTurnStatusFloatingVisibilityProvider),
        isTrue,
      );

      // Queue a scroll measurement, then complete the reply before layout.
      scrollController.jumpTo(100);
      container.read(status.notifier).state = null;
      await tester.pump();
      final floating = container.read(activeTurnStatusFloatingStateProvider);
      expect(floating.turnId, isNull);
      expect(floating.isFloating, isFalse);
      expect(container.read(scrollToBottomButtonVisibleProvider), isTrue);
      scrollController.jumpTo(scrollController.position.maxScrollExtent);
      expect(container.read(scrollToBottomButtonVisibleProvider), isFalse);
    });

    testWidgets('floating visibility stays stable while returning near inline',
        (tester) async {
      final scrollController = ScrollController();
      final container = ProviderContainer(
        overrides: [
          hasMoreMessagesProvider.overrideWith((ref) => false),
          scrollControllerProvider.overrideWith((ref) => scrollController),
          chatSendStateForGroupProvider.overrideWith(
            (ref, groupId) => ChatSendStateNotifier()
              ..update(
                phase: ChatSendPhase.preparing,
                isGenerating: false,
              ),
          ),
          activeTurnStatusPresentationProvider.overrideWith(
            (ref) => const ActiveTurnStatusPresentation(
              phase: ActiveTurnStatusPhase.planning,
              text: '正在规划下一步',
              turnId: 'turn-scroll-back',
              sourceMessageId: 48,
              sourceKind: ActiveTurnStatusSourceKind.toolEvent,
              allowFloating: true,
            ),
          ),
        ],
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        container.dispose();
        scrollController.dispose();
      });

      final baseTime = DateTime(2026, 5, 31, 12);
      container.read(selectedMessagesNotifierProvider).setMessages([
        for (var i = 0; i < 24; i++) ...[
          _buildMessage(
            id: i * 2 + 1,
            timestamp: baseTime.add(Duration(minutes: i * 2)),
            text: 'older user $i',
            role: MessageRole.user,
            contentType: MessageContentType.plainText,
          ),
          _buildMessage(
            id: i * 2 + 2,
            timestamp: baseTime.add(Duration(minutes: i * 2 + 1)),
            text: 'older assistant $i',
            role: MessageRole.assistant,
            contentType: MessageContentType.plainText,
          ),
        ],
      ]);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: const Scaffold(
              body: SizedBox(
                height: 420,
                child: ChatMessageList(),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      // Target the timeline even when an inline document has its own scrollable.
      final timeline = find.byWidgetPredicate(
        (widget) =>
            widget is Scrollable && widget.controller == scrollController,
      );
      await tester.scrollUntilVisible(
        find.byKey(
          const ValueKey('latest-message-running-tail'),
          skipOffstage: false,
        ),
        300,
        scrollable: timeline,
      );
      await tester.pump();
      await tester.pump();
      if (container.read(activeTurnStatusFloatingVisibilityProvider)) {
        await tester.pump(const Duration(milliseconds: 220));
        await tester.pump();
      }

      scrollController.jumpTo(scrollController.position.minScrollExtent);
      await tester.pump();
      await tester.pump();
      expect(
        container.read(activeTurnStatusFloatingVisibilityProvider),
        isTrue,
      );

      await tester.scrollUntilVisible(
        find.byKey(
          const ValueKey('latest-message-running-tail'),
          skipOffstage: false,
        ),
        300,
        scrollable: timeline,
      );
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 220));
      await tester.pump();
      expect(
        container.read(activeTurnStatusFloatingVisibilityProvider),
        isTrue,
        reason:
            'near-threshold inline recovery keeps the floating host mounted',
      );
    });

    testWidgets(
        'floating visibility updates when the active row grows after inline expansion',
        (tester) async {
      final scrollController = ScrollController();
      final container = ProviderContainer(
        overrides: [
          hasMoreMessagesProvider.overrideWith((ref) => false),
          scrollControllerProvider.overrideWith((ref) => scrollController),
          activeTurnStatusPresentationProvider.overrideWith(
            (ref) => const ActiveTurnStatusPresentation(
              phase: ActiveTurnStatusPhase.planning,
              text: '测试边界状态',
              turnId: 'turn-expand',
              sourceMessageId: 2,
              sourceKind: ActiveTurnStatusSourceKind.toolEvent,
              allowFloating: true,
            ),
          ),
        ],
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        container.dispose();
        scrollController.dispose();
      });

      container.read(selectedMessagesNotifierProvider).setMessages([
        ChatMessage(
          id: 1,
          text: '问题',
          role: MessageRole.user,
          status: MessageStatus.completed,
          contentType: MessageContentType.plainText,
        ),
        ChatMessage(
          id: 2,
          text: '这是回答',
          role: MessageRole.assistant,
          status: MessageStatus.completed,
          contentType: MessageContentType.plainText,
          reasoningContent:
              List.filled(80, '这里是额外展开后的长分析内容，会把状态条顶到屏幕外').join('\n'),
        ),
      ]);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: const Scaffold(
              body: SizedBox(
                height: 180,
                child: ChatMessageList(),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      // Start with the inline status offscreen. A restored history can
      // already be at its final position on the very first frame.
      scrollController.jumpTo(scrollController.position.minScrollExtent);
      await tester.pump();
      await tester.pump();
      expect(container.read(activeTurnStatusFloatingVisibilityProvider), isTrue);

      scrollController.jumpTo(scrollController.position.maxScrollExtent);
      await tester.pump();
      await tester.pump();

      expect(
        container.read(activeTurnStatusFloatingVisibilityProvider),
        isTrue,
        reason: 'inline recovery can pass through the exit grace',
      );
      await tester.pump(const Duration(milliseconds: 220));
      await tester.pump();
      expect(
        container.read(activeTurnStatusFloatingVisibilityProvider),
        isFalse,
      );

      // Keep the compact header in the reading area below the top inset,
      // so the viewport anchors the row being expanded instead of the answer.
      await Scrollable.ensureVisible(
        tester.element(find.text('思考过程', skipOffstage: false)),
        alignment: .5,
      );
      await tester.pump();
      await tester.tap(find.text('思考过程'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));

      final listRect = tester.getRect(find.byType(ChatMessageList));
      // The answer and its running tail can be outside the sliver cache.
      expect(tester.getRect(find.byType(ProcessGroup)).bottom,
          greaterThan(listRect.bottom));
      expect(
          find
              .byKey(const ValueKey('latest-message-running-tail'))
              .hitTestable(),
          findsNothing);

      expect(
        container.read(activeTurnStatusFloatingVisibilityProvider),
        isTrue,
      );
    });

    testWidgets(
        'assistant text does not expose removed structured output action',
        (tester) async {
      await _pumpMessageList(
        tester,
        messages: [
          _buildMessage(
            text: 'Assistant message',
            role: MessageRole.assistant,
            contentType: MessageContentType.plainText,
          ),
        ],
      );

      await tester.longPress(find.text('Assistant message').first);
      await tester.pumpAndSettle();

      expect(find.text('结构化整理（调试）'), findsNothing);
      expect(find.text('删除'), findsNothing);
    });

    testWidgets(
        'completed final response long press does not open legacy copy menu',
        (tester) async {
      await _pumpMessageList(
        tester,
        messages: [
          _buildMessage(
            text: '最终答案内容',
            role: MessageRole.assistant,
            contentType: MessageContentType.plainText,
          ),
        ],
      );

      await tester.longPress(find.text('最终答案内容').first);
      await tester.pumpAndSettle();

      expect(find.byType(CupertinoActionSheet), findsNothing);
      expect(find.text('删除'), findsNothing);
    });

    testWidgets('analysis block long press does not open legacy copy menu', (
      tester,
    ) async {
      await _pumpMessageList(
        tester,
        messages: [
          _buildMessage(
            id: 1,
            text: '用户问题',
            role: MessageRole.user,
            contentType: MessageContentType.plainText,
          ),
          _buildMessage(
            id: 2,
            text: '分析内容',
            role: MessageRole.assistant,
            contentType: MessageContentType.plainText,
          ),
        ],
      );

      await tester.longPress(find.text('分析内容').first);
      await tester.pumpAndSettle();

      expect(find.byType(CupertinoActionSheet), findsNothing);
      expect(find.text('删除'), findsNothing);
    });

    testWidgets(
        'tool-use analysis block long press does not open legacy copy menu',
        (tester) async {
      await _pumpMessageList(
        tester,
        messages: [
          _buildMessage(
            text: '',
            role: MessageRole.assistant,
            contentType: MessageContentType.plainText,
            reasoningContent: '需要先读取文件。',
            payloadJson: const {'reasoningScope': 'tool_use'},
          ),
        ],
      );

      await tester.tap(find.text('思考过程'));
      await tester.pumpAndSettle();
      await tester.longPress(find.text('需要先读取文件。').first);
      await tester.pumpAndSettle();

      expect(find.byType(CupertinoActionSheet), findsNothing);
      expect(find.text('删除'), findsNothing);
    });

    testWidgets('reusing a user message keeps history and does not send',
        (tester) async {
      final controller = TextEditingController();
      addTearDown(controller.dispose);
      final message = _buildMessage(
        id: 42,
        text: '这周读哪本书？',
        role: MessageRole.user,
        contentType: MessageContentType.plainText,
      );
      await _pumpMessageList(tester, textController: controller, messages: [message]);
      await tester.longPress(find.text(message.text).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('重新编辑'));
      await tester.pumpAndSettle();
      expect(controller.text, message.text);
      expect(controller.selection.baseOffset, message.text.length);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ChatMessageList)),
      );
      expect(container.read(messagesProvider), [message]);
      expect(container.read(composerDocumentControllerProvider).plainText, message.text);
      controller.text = '另一份草稿';
      await tester.longPress(find.text(message.text).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('重新编辑'));
      await tester.pumpAndSettle();
      expect(controller.text, '另一份草稿');
    });

    testWidgets('quote adds only selected text and preserves the draft',
        (tester) async {
      final controller = TextEditingController(text: '还剩多少？');
      addTearDown(controller.dispose);
      await _pumpMessageList(tester, textController: controller, messages: [
        _buildMessage(
          text: '预计金额\n\n**Budget** 已更新\n\n'
              '```component\n{"type":"metric","label":"合计","value":23,"unit":"元"}\n```',
          role: MessageRole.assistant,
          contentType: MessageContentType.plainText,
          payloadJson: const {'isFinalAnswer': true},
          reasoningContent: '不应出现在引用里的过程',
        ),
      ]);
      await tester.pumpAndSettle();
      expect(find.text('引用追问'), findsNothing);
      expect(find.byTooltip('引用追问'), findsOneWidget);
      expect(find.byTooltip('复制全文'), findsOneWidget);
      await tester.longPressAt(
        tester.getTopLeft(find.text('Budget 已更新')) + const Offset(8, 12),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('引用追问'));
      await tester.pump();
      expect(controller.text, '> Budget\n\n还剩多少？');
      expect(controller.selection.baseOffset, controller.text.length);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ChatMessageList)),
      );
      expect(container.read(composerDocumentControllerProvider).plainText,
          controller.text);
      expect(container.read(messagesProvider), hasLength(1));
    });

    for (final status in [MessageStatus.failed, MessageStatus.interrupted]) {
      testWidgets('review the request after ${status.name} without replaying it',
          (tester) async {
        final controller = TextEditingController();
        addTearDown(controller.dispose);
        await _pumpMessageList(tester, textController: controller, messages: [
          _buildMessage(
            id: 1,
            text: '告诉我明天的安排',
            role: MessageRole.user,
            timestamp: DateTime(2026),
            contentType: MessageContentType.plainText,
          ),
          _buildMessage(
            id: 2,
            text: '执行未完成',
            role: MessageRole.assistant,
            timestamp: DateTime(2026, 1, 2),
            status: status,
            contentType: MessageContentType.plainText,
          ),
        ]);
        await tester.pumpAndSettle();
        expect(find.byTooltip('引用追问'), findsNothing);
        expect(find.text('重新编辑问题'), findsNothing);
        await tester.tap(find.byTooltip('重新编辑问题'));
        await tester.pump();
        expect(controller.text, '告诉我明天的安排');
        expect(find.text('执行未完成'), findsOneWidget);
      });
    }

    testWidgets('user anchor does not expose structured output action', (
      tester,
    ) async {
      await _pumpMessageList(
        tester,
        messages: [
          _buildMessage(
            text: 'User message',
            role: MessageRole.user,
            contentType: MessageContentType.plainText,
          ),
        ],
      );

      await tester.longPress(find.text('User message').first);
      await tester.pumpAndSettle();

      expect(find.text('结构化整理（调试）'), findsNothing);
      expect(find.text('复制'), findsOneWidget);
      expect(find.text('删除'), findsOneWidget);
      expect(find.byType(CupertinoActionSheet), findsNothing);
      await tester.tapAt(const Offset(8, 8));
      await tester.pumpAndSettle();
      expect(find.text('删除'), findsNothing);
      expect(find.text('User message'), findsOneWidget);
    });
  });
}

Future<void> _pumpMessageList(
  WidgetTester tester, {
  required List<ChatMessage> messages,
  RuntimeStreamingPreviewState runtimePreviewState =
      const RuntimeStreamingPreviewState(),
  ActiveTurnStatusPresentation? activeTurnStatus,
  TextEditingController? textController,
  FocusNode? focusNode,
  ToolUiRendererRegistry? registry,
  AppSettingsRepository? repository,
  ChatSendPhase sendPhase = ChatSendPhase.idle,
  String? sendStatusText,
}) async {
  final container = ProviderContainer(
    overrides: [
      hasMoreMessagesProvider.overrideWith((ref) => false),
      featuredDebugTestCasesProvider.overrideWith(
        (ref) => fail('The conversation must not load debug suggestions'),
      ),
      if (textController != null)
        textControllerProvider.overrideWith((ref) => textController),
      if (focusNode != null) focusNodeProvider.overrideWith((ref) => focusNode),
      if (repository != null)
        appSettingsRepositoryProvider.overrideWithValue(repository),
      chatSendStateForGroupProvider.overrideWith(
        (ref, groupId) => ChatSendStateNotifier()
          ..update(
            phase: sendPhase,
            isGenerating: sendPhase == ChatSendPhase.streamingResponse,
            statusText: sendStatusText,
          ),
      ),
      runtimeStreamingPreviewForGroupProvider.overrideWith(
        (ref, groupId) =>
            RuntimeStreamingPreviewController(ref)..state = runtimePreviewState,
      ),
      if (activeTurnStatus != null)
        activeTurnStatusPresentationProvider.overrideWith(
          (ref) => activeTurnStatus,
        ),
      if (registry != null)
        toolUiRendererRegistryProvider.overrideWith((ref) => registry),
    ],
  );
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    container.dispose();
  });

  container.read(selectedMessagesNotifierProvider).setMessages(messages);

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(
          body: ChatMessageList(),
        ),
      ),
    ),
  );
}

ChatMessage _buildMessage({
  required String text,
  required MessageRole role,
  required MessageContentType contentType,
  MessageStatus status = MessageStatus.completed,
  Map<String, dynamic>? payloadJson,
  String? reasoningContent,
  int? id,
  DateTime? timestamp,
}) {
  return ChatMessage(
    id: id,
    text: text,
    role: role,
    timestamp: timestamp,
    status: status,
    reasoningContent: reasoningContent,
    contentType: contentType,
    payloadJson: payloadJson,
  );
}

class _FakeWriteWorkflowRenderer extends ToolUiRenderer {
  const _FakeWriteWorkflowRenderer();

  @override
  Widget? buildResult(
    BuildContext context, {
    required ToolResult result,
    required ChatMessage? sourceMessage,
  }) {
    return null;
  }

  @override
  Widget? buildWorkflowStep(
    BuildContext context, {
    required List<ToolWorkflowStep> steps,
    required ChatMessage? sourceMessage,
    required bool isExpanded,
    required VoidCallback? onTap,
  }) {
    return const Text('custom workflow renderer');
  }

  @override
  bool supportsResult(String toolName) => false;

  @override
  bool supportsWorkflowStep(String toolName) => toolName == 'Write';
}

class _FakeHideProposedWorkflowRenderer extends ToolUiRenderer {
  const _FakeHideProposedWorkflowRenderer();

  @override
  Widget? buildResult(
    BuildContext context, {
    required ToolResult result,
    required ChatMessage? sourceMessage,
  }) {
    return null;
  }

  @override
  Widget? buildWorkflowStep(
    BuildContext context, {
    required List<ToolWorkflowStep> steps,
    required ChatMessage? sourceMessage,
    required bool isExpanded,
    required VoidCallback? onTap,
  }) {
    return const Text('custom workflow renderer');
  }

  @override
  bool supportsResult(String toolName) => false;

  @override
  bool supportsWorkflowStep(String toolName) => toolName == 'Write';

  @override
  ToolPhaseVisibility visibilityForPhase(
    String toolName,
    ToolPresentationEventPhase phase,
  ) {
    if (toolName == 'Write' && phase == ToolPresentationEventPhase.proposed) {
      return ToolPhaseVisibility.hidden;
    }
    return ToolPhaseVisibility.visible;
  }
}
