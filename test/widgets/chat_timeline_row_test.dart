import 'package:ai_chat/models/artifact/artifact_turn_projection.dart';
import 'package:ai_chat/models/artifact/artifact_type.dart';
import 'package:ai_chat/models/chat/active_turn_status_presentation.dart';
import 'package:ai_chat/models/chat/assistant_turn_block.dart';
import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/models/chat/tool_workflow_step.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/providers/chat_dependency_providers.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:ai_chat/widgets/chat_blocks/tool_inline_step_row.dart';
import 'package:ai_chat/widgets/chat_blocks/tool_workflow_card.dart';
import 'package:ai_chat/widgets/chat_blocks/unified_turn_status_bar.dart';
import 'package:ai_chat/widgets/chat_timeline/chat_timeline_item.dart';
import 'package:ai_chat/widgets/chat_timeline/chat_timeline_row.dart';
import 'package:ai_chat/services/chat_block_builder.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ai_chat/services/tool_ui_renderer_registry.dart';
import 'package:ai_chat/widgets/tool_renderers/edit_tool_renderer.dart';

void main() {
  const transparentPngDataUrl =
      'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJ'
      'AAAADUlEQVR42mP8z8BQDwAFgwJ/lXc1PwAAAABJRU5ErkJggg==';

  testWidgets('a live artifact owns its status but keeps the floating anchor',
      (tester) async {
    final now = DateTime.now();
    final anchor = GlobalKey();
    final block = AssistantTurnBlock(
      id: 'visual',
      turnId: 'turn',
      type: AssistantTurnBlockType.artifact,
      sequence: 1,
      createdAt: now,
      updatedAt: now,
      artifactProjection: ArtifactTurnProjection(
        artifactId: 'demo',
        turnId: 'turn',
        title: 'Overview',
        type: ArtifactType.html,
        isRuntimePreview: true,
        sourcePath: 'runtime://demo',
        source: '',
        createdAt: now,
        updatedAt: now,
      ),
    );
    Widget row(String? tool, {bool floating = false}) => ProviderScope(
          child: MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(
              body: ChatTimelineRow(
                item: ChatTimelineItem(
                  stableKey: 'artifact',
                  type: ChatTimelineItemType.assistantBlock,
                  block: block,
                  statusAnchorKey: anchor,
                  hideInlineStatus: floating,
                  activeStatus: ActiveTurnStatusPresentation(
                    phase: ActiveTurnStatusPhase.streamingResponse,
                    text: tool == null ? '正在生成回复' : '正在生成页面',
                    turnId: 'turn',
                    toolName: tool,
                    sourceKind: ActiveTurnStatusSourceKind.runtimePreview,
                    allowFloating: true,
                  ),
                ),
                blockBuilder: ChatBlockBuilder(),
                currentGroupId: 1,
                onLongPressMessage: (_, __) {},
              ),
            ),
          ),
        );

    await tester.pumpWidget(row('create_visualization'));
    expect(find.byKey(anchor), findsOneWidget);
    expect(
      tester.getRect(find.byKey(anchor)).contains(tester.getCenter(find.text('生成中'))),
      isTrue,
    );
    expect(find.byType(UnifiedTurnStatusBar), findsNothing);
    final initialBounds = tester.getRect(find.byKey(anchor));
    await tester.pumpWidget(row('create_visualization', floating: true));
    expect(tester.getRect(find.byKey(anchor)), initialBounds);
    expect(TickerMode.of(tester.element(find.text('生成中'))), isFalse);
    await tester.pumpWidget(row('create_visualization'));
    expect(TickerMode.of(tester.element(find.text('生成中'))), isTrue);
    await tester.pumpWidget(row(null));
    expect(find.byType(UnifiedTurnStatusBar), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'tool workflow row renders as compact inline step when no workflow renderer is registered',
    (tester) async {
      final sourceMessage = ChatMessage(
        id: 1,
        text: '准备写入文件',
        role: MessageRole.assistant,
        contentType: MessageContentType.toolInvocation,
      );
      final block = AssistantTurnBlock(
        id: 'turn-1-workflow-1',
        turnId: 'turn-1',
        type: AssistantTurnBlockType.toolWorkflow,
        sequence: 1,
        createdAt: DateTime(2026, 4, 28, 10, 0, 0),
        updatedAt: DateTime(2026, 4, 28, 10, 0, 0),
        status: ToolWorkflowStepStatus.running.name,
        title: '准备写入文件',
        text: '准备写入文件',
        workflowSteps: const [
          ToolWorkflowStep(
            stepId: 'step-1',
            turnId: 'turn-1',
            toolName: 'unknown_tool',
            title: '准备写入文件',
            summary: '准备写入文件',
            status: ToolWorkflowStepStatus.running,
            requiresConfirmation: false,
          ),
        ],
      );

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(
              body: ChatTimelineRow(
                item: ChatTimelineItem(
                  stableKey: 'workflow-row',
                  type: ChatTimelineItemType.assistantBlock,
                  sourceMessage: sourceMessage,
                  sourceMessages: [sourceMessage],
                  block: block,
                ),
                blockBuilder: ChatBlockBuilder(),
                currentGroupId: 1,
                onLongPressMessage: (_, __) {},
              ),
            ),
          ),
        ),
      );

      expect(find.byType(ToolWorkflowCard), findsNothing);
      expect(find.byType(ToolInlineStepRow), findsOneWidget);
    },
  );

  testWidgets(
    'edit workflow row does not fall back to default workflow card when renderer hides it',
    (tester) async {
      final sourceMessage = ChatMessage(
        id: 11,
        text: '准备编辑文件',
        role: MessageRole.assistant,
        contentType: MessageContentType.toolInvocation,
      );
      final block = AssistantTurnBlock(
        id: 'turn-edit-workflow-1',
        turnId: 'turn-edit',
        type: AssistantTurnBlockType.toolWorkflow,
        sequence: 1,
        createdAt: DateTime(2026, 6, 2, 10, 0, 0),
        updatedAt: DateTime(2026, 6, 2, 10, 0, 0),
        status: ToolWorkflowStepStatus.running.name,
        title: '准备编辑文件',
        text: '准备编辑文件',
        workflowSteps: const [
          ToolWorkflowStep(
            stepId: 'edit-step-1',
            turnId: 'turn-edit',
            toolName: 'Edit',
            title: '准备编辑文件',
            summary: '准备编辑文件',
            status: ToolWorkflowStepStatus.running,
            requiresConfirmation: false,
          ),
        ],
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            toolUiRendererRegistryProvider.overrideWithValue(
              const ToolUiRendererRegistry(
                renderers: [EditToolUiRenderer()],
              ),
            ),
          ],
          child: MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(
              body: ChatTimelineRow(
                item: ChatTimelineItem(
                  stableKey: 'edit-workflow-row',
                  type: ChatTimelineItemType.assistantBlock,
                  sourceMessage: sourceMessage,
                  sourceMessages: [sourceMessage],
                  block: block,
                ),
                blockBuilder: ChatBlockBuilder(),
                currentGroupId: 1,
                onLongPressMessage: (_, __) {},
              ),
            ),
          ),
        ),
      );

      expect(find.byType(ToolWorkflowCard), findsNothing);
      expect(find.byType(SizedBox), findsWidgets);
    },
  );

  testWidgets('unexecuted steps cannot render a file preview or a failure',
      (tester) async {
    final now = DateTime.now();
    final source = ChatMessage(
      id: 2,
      text: '前一步没有完成',
      role: MessageRole.assistant,
      contentType: MessageContentType.toolResult,
    );
    final block = AssistantTurnBlock(
      id: 'turn-3-result-2',
      turnId: 'turn-3',
      type: AssistantTurnBlockType.toolResultSummary,
      sequence: 2,
      createdAt: now,
      updatedAt: now,
      toolResult: const ToolResult(
        toolName: 'Write',
        status: ToolExecutionStatus.failure,
        summary: '前一步没有完成',
        errorMessage: 'tool_not_executed',
      ),
    );
    await tester.pumpWidget(ProviderScope(
      child: MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(body: ChatTimelineRow(
          item: ChatTimelineItem(
            stableKey: 'skipped',
            type: ChatTimelineItemType.assistantBlock,
            sourceMessage: source,
            sourceMessages: [source],
            block: block,
          ),
          blockBuilder: ChatBlockBuilder(),
          currentGroupId: 1,
          onLongPressMessage: (_, __) {},
        )),
      ),
    ));
    expect(find.text('未执行'), findsOneWidget);
    expect(find.text('写入失败'), findsNothing);
    expect(find.text('已新建'), findsNothing);
  });

  testWidgets(
    'tool result row renders from typed projection without ToolResult.fromJson in row layer',
    (tester) async {
      final now = DateTime.now();
      final invocation = ChatMessage(
        id: 1,
        text: '正在搜索聊天记录',
        timestamp: now.subtract(const Duration(milliseconds: 100)),
        role: MessageRole.assistant,
        contentType: MessageContentType.toolInvocation,
        payloadJson: const {
          'toolName': 'search_chat_history',
          'status': 'running',
          'stepId': 'lookup',
        },
      );
      final sourceMessage = ChatMessage(
        id: 2,
        timestamp: now,
        text: '已执行：搜索历史记录',
        role: MessageRole.assistant,
        contentType: MessageContentType.toolResult,
      );
      final block = AssistantTurnBlock(
        id: 'turn-2-result-1',
        turnId: 'turn-2',
        type: AssistantTurnBlockType.toolResultSummary,
        sequence: 1,
        createdAt: DateTime(2026, 4, 28, 10, 0, 1),
        updatedAt: DateTime(2026, 4, 28, 10, 0, 1),
        status: ToolExecutionStatus.success.name,
        title: 'search_chat_history',
        text: '已执行：搜索历史记录',
        toolResult: const ToolResult(
          toolName: 'search_chat_history',
          status: ToolExecutionStatus.success,
          summary: '已执行：搜索历史记录',
          data: {'matchCount': 1},
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(
              body: ChatTimelineRow(
                item: ChatTimelineItem(
                  stableKey: 'result-row',
                  type: ChatTimelineItemType.assistantBlock,
                  sourceMessage: sourceMessage,
                  sourceMessages: [invocation, sourceMessage],
                  block: block,
                ),
                blockBuilder: ChatBlockBuilder(),
                currentGroupId: 1,
                onLongPressMessage: (_, __) {},
              ),
            ),
          ),
        ),
      );

      expect(find.byType(ToolInlineStepRow), findsOneWidget);
      // A fast result must be static on its first frame.
      final mark = tester.widget<ActionMark>(find.byType(ActionMark));
      expect(mark.glyph, ActionGlyph.history);
      expect(mark.running, isFalse);
      expect(find.text('执行中'), findsNothing);
    },
  );

  testWidgets(
    'user bubble row keeps image attachments on the user side',
    (tester) async {
      final sourceMessage = ChatMessage(
        id: 3,
        text: '看这张图',
        role: MessageRole.user,
        attachments: [
          ChatAttachment.image(
            localId: 'att-1',
            fileName: 'demo.png',
            mimeType: 'image/png',
            status: ChatAttachmentStatus.ready,
          ),
        ],
      );

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(
              body: ChatTimelineRow(
                item: ChatTimelineItem(
                  stableKey: 'user-row',
                  type: ChatTimelineItemType.userBubble,
                  userMessage: sourceMessage,
                  sourceMessage: sourceMessage,
                  sourceMessages: [sourceMessage],
                ),
                blockBuilder: ChatBlockBuilder(),
                currentGroupId: 1,
                onLongPressMessage: (_, __) {},
              ),
            ),
          ),
        ),
      );

      expect(find.text('看这张图'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('chat-message-image-attachments-align')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
      'successful image result keeps actions and details off the timeline',
      (tester) async {
    final message = ChatMessage(
      id: 5,
      text: '已生成图片',
      role: MessageRole.assistant,
      contentType: MessageContentType.toolResult,
      attachments: [
        ChatAttachment.generatedImage(
          localId: 'result-1',
          fileName: 'result.png',
          mimeType: 'image/png',
          dataUrl: transparentPngDataUrl,
        ),
      ],
    );
    final now = DateTime(2026);
    final block = AssistantTurnBlock(
      id: 'image-result',
      turnId: 'turn-image',
      type: AssistantTurnBlockType.toolResultSummary,
      sequence: 1,
      createdAt: now,
      updatedAt: now,
      toolResult: const ToolResult(
        toolName: 'generate_image',
        status: ToolExecutionStatus.success,
        summary: '已生成图片',
        data: {'prompt': 'A blue ribbon', 'size': '1024x1024'},
      ),
    );
    await tester.pumpWidget(ProviderScope(
      child: MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: ChatTimelineRow(
            item: ChatTimelineItem(
              stableKey: block.id,
              type: ChatTimelineItemType.assistantBlock,
              sourceMessage: message,
              sourceMessages: [message],
              block: block,
            ),
            blockBuilder: ChatBlockBuilder(),
            currentGroupId: 1,
            onLongPressMessage: (_, __) {},
          ),
        ),
      ),
    ));
    final photo =
        find.byKey(const ValueKey('chat-message-attachment-preview-result-1'));
    expect(photo, findsOneWidget);
    for (final label in ['已生成图片', '完成', '保存', '分享', '生成详情', 'A blue ribbon']) {
      expect(find.text(label), findsNothing);
    }
    // The test binding can leave image decoding pending. Menus must remain
    // usable while the placeholder is animating.
    expect(find.byKey(const ValueKey('image-decoding-canvas')), findsOneWidget);
    final decodingMark = tester.widget<ActionMark>(
      find.descendant(of: photo, matching: find.byType(ActionMark)),
    );
    expect(decodingMark.running, isTrue);
    expect(decodingMark.glyph, ActionGlyph.imageSearch);
    Future<void> finishTransition() async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
    }

    await tester.longPress(photo);
    await finishTransition();
    expect(find.text('保存到相册'), findsOneWidget);
    expect(find.text('分享'), findsOneWidget);
    expect(find.byType(PageView), findsNothing);
    await tester.tap(find.text('生成详情'));
    await finishTransition();
    expect(find.text('A blue ribbon'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await finishTransition();
    await tester.tap(photo);
    await finishTransition();
    expect(find.text('分享'), findsNothing);
    await tester.tap(find.byTooltip('图片操作'));
    await finishTransition();
    expect(find.text('生成详情'), findsOneWidget);
  });

  testWidgets(
    'assistant final response row renders generated image attachments on assistant side',
    (tester) async {
      final sourceMessage = ChatMessage(
        id: 4,
        text: '已生成图片',
        role: MessageRole.assistant,
        attachments: [
          ChatAttachment.generatedImage(
            localId: 'generated-1',
            fileName: 'generated.png',
            mimeType: 'image/png',
            dataUrl: transparentPngDataUrl,
          ),
        ],
      );
      final block = AssistantTurnBlock(
        id: 'turn-image-final-1',
        turnId: 'turn-image',
        type: AssistantTurnBlockType.finalResponse,
        sequence: 1,
        createdAt: DateTime(2026, 6, 12, 10, 0, 0),
        updatedAt: DateTime(2026, 6, 12, 10, 0, 0),
        title: '最终回答',
        text: '已生成图片',
      );

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(
              body: ChatTimelineRow(
                item: ChatTimelineItem(
                  stableKey: 'assistant-generated-image-row',
                  type: ChatTimelineItemType.assistantBlock,
                  sourceMessage: sourceMessage,
                  sourceMessages: [sourceMessage],
                  block: block,
                ),
                blockBuilder: ChatBlockBuilder(),
                currentGroupId: 1,
                onLongPressMessage: (_, __) {},
              ),
            ),
          ),
        ),
      );

      expect(find.text('已生成图片'), findsOneWidget);
      final align = tester.widget<Align>(
        find.byKey(const ValueKey('chat-message-image-attachments-align')),
      );
      expect(align.alignment, Alignment.centerLeft);
      expect(find.byType(Image), findsOneWidget);
    },
  );
}
