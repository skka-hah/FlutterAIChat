import 'package:ai_chat/models/chat/assistant_turn_block.dart';
import 'package:ai_chat/models/chat/tool_card_presentation_model.dart';
import 'package:ai_chat/models/chat/tool_card_presentation_variant.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/services/chat_block_builder.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/widgets/chat_blocks/final_response_block.dart';
import 'package:ai_chat/widgets/chat_blocks/tool_inline_step_row.dart';
import 'package:ai_chat/widgets/chat_timeline/chat_timeline_item.dart';
import 'package:ai_chat/widgets/chat_timeline/chat_timeline_row.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

void main() {
  testWidgets(
      'FinalResponseBlock frames failed notices in a distinct error box while normal answers stay bare',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 740));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    var choseModel = false;
    var editedPrompt = false;

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: AppTheme.light(),
          home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(1.4)),
            child: Scaffold(
              body: ListView(
                children: [
                  const FinalResponseBlock(
                    title: '最终回答',
                    text: '这是模型正常生成的回答内容。',
                    isError: false,
                  ),
                  FinalResponseBlock(
                    title: '最终回答',
                    text: '发送失败：请求超时，请检查网络后重试。',
                    isError: true,
                    onChooseModel: () => choseModel = true,
                    onEditPrompt: () => editedPrompt = true,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final cardFinder = find.byKey(const ValueKey('chat-error-notice-card'));
    expect(cardFinder, findsOneWidget);
    expect(find.text('未能完成'), findsOneWidget);
    expect(find.byIcon(LucideIcons.circleAlert), findsOneWidget);
    expect(find.text('发送失败：请求超时，请检查网络后重试。'), findsOneWidget);
    expect(find.text('这是模型正常生成的回答内容。'), findsOneWidget);

    final spec = AppThemeSpec.claude();
    final box = tester.widget<DecoratedBox>(cardFinder);
    final decoration = box.decoration as BoxDecoration;
    expect(decoration.color, spec.toolExceptionSurface);
    expect(decoration.border, isNotNull);

    await tester.tap(find.byTooltip('切换模型'));
    await tester.tap(find.byTooltip('重新编辑问题'));
    await tester.pump();
    expect(choseModel, isTrue);
    expect(editedPrompt, isTrue);
  });

  testWidgets(
      'ChatTimelineRow frames MessageStatus.failed messages in the error box and leaves completed/interrupted unboxed',
      (tester) async {
    ChatTimelineItem buildItem(MessageStatus status, String text, int id) {
      final message = ChatMessage(
        id: id,
        text: text,
        role: MessageRole.assistant,
        timestamp: DateTime(2027, 1, 1, 1, id),
        status: status,
        contentType: MessageContentType.plainText,
      );
      return ChatTimelineItem(
        stableKey: 'msg-$id',
        type: ChatTimelineItemType.assistantBlock,
        block: AssistantTurnBlock(
          id: 'block-$id',
          turnId: 'turn-$id',
          type: AssistantTurnBlockType.finalResponse,
          sequence: 1,
          createdAt: message.timestamp,
          updatedAt: message.timestamp,
          text: text,
        ),
        sourceMessage: message,
      );
    }

    final blockBuilder = ChatBlockBuilder();
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: ListView(
              children: [
                ChatTimelineRow(
                  item: buildItem(MessageStatus.completed, '正常回答', 1),
                  blockBuilder: blockBuilder,
                  currentGroupId: 1,
                  onLongPressMessage: (_, __) {},
                ),
                ChatTimelineRow(
                  item: buildItem(MessageStatus.interrupted, '中途停止的部分回答', 2),
                  blockBuilder: blockBuilder,
                  currentGroupId: 1,
                  onLongPressMessage: (_, __) {},
                ),
                ChatTimelineRow(
                  item: buildItem(MessageStatus.failed, '这轮工具执行未能正常完成', 3),
                  blockBuilder: blockBuilder,
                  currentGroupId: 1,
                  onLongPressMessage: (_, __) {},
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('chat-error-notice-card')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('chat-error-notice-card')),
        matching: find.text('这轮工具执行未能正常完成'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('chat-error-notice-card')),
        matching: find.text('正常回答'),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('chat-error-notice-card')),
        matching: find.text('中途停止的部分回答'),
      ),
      findsNothing,
    );
  });

  testWidgets('ToolInlineStepRow renders failed badge with semantic error icon',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(
          body: ToolInlineStepRow(
            model: ToolCardPresentationModel(
              toolName: 'create_calendar_event',
              variant: ToolCardPresentationVariant.inlineStep,
              title: '创建日历事件',
              summary: '创建失败',
              statusLabel: '失败',
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final spec = AppThemeSpec.claude();
    final icon = tester.widget<Icon>(find.byIcon(LucideIcons.circleAlert));
    expect(icon.color, spec.semantic.state.error);
    expect(find.text('失败'), findsOneWidget);
  });

  testWidgets(
      'FinalResponseBlock shows model settings shortcut only when requested on error notices',
      (tester) async {
    var openedSettings = false;

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: ListView(
              children: [
                FinalResponseBlock(
                  title: '最终回答',
                  text: '连接模型服务器超时，请检查代理或模型设置。',
                  isError: true,
                  onOpenModelSettings: () => openedSettings = true,
                ),
                const FinalResponseBlock(
                  title: '最终回答',
                  text: '当前设备未连接网络。',
                  isError: true,
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byTooltip('模型设置'), findsOneWidget);
    await tester.tap(find.byTooltip('模型设置'));
    await tester.pump();
    expect(openedSettings, isTrue);
  });
}
