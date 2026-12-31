@Tags(['golden'])
library;

import 'package:ai_chat/models/chat/tool_card_presentation_model.dart';
import 'package:ai_chat/models/chat/tool_card_presentation_variant.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/interaction/ask_user_question_item.dart';
import 'package:ai_chat/models/interaction/ask_user_question_option.dart';
import 'package:ai_chat/models/interaction/ask_user_question_request.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/models/tool/tool_invocation.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/widgets/chat_blocks/tool_exception_card.dart';
import 'package:ai_chat/widgets/chat_blocks/tool_outcome_card.dart';
import 'package:ai_chat/widgets/interaction/ask_user_question_card.dart';
import 'package:ai_chat/widgets/markdown/flutter_markdown_impl.dart';
import 'package:ai_chat/widgets/tool_confirmation/tool_confirmation_bottom_bar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'golden_test_harness.dart';

const _sampleRichMarkdown = '''
## Architecture Upgrade Plan

Ship **deterministic UI baselines** with *real typography* and clean token separation.

- Isolate widget goldens under `test/golden/`
- Keep unit tests fast and network-free

```dart
final spec = AppThemeSpec.claude();
expect(spec.id, 'claude');
```

| Layer | Target | Goal |
| --- | --- | --- |
| L1 | Pure Dart | < 20s |
| L3 | Goldens | Pixel diff |
''';

ChatMessage _buildAskQuestionMessage() {
  const request = AskUserQuestionRequest(
    agentTurnId: 42,
    stepId: 7,
    providerCallId: 'call_ask_golden',
    questions: [
      AskUserQuestionItem(
        id: 'deploy_target',
        header: '发布目标',
        question: '请选择本次构建需要验证的发布渠道？',
        multiSelect: false,
        options: [
          AskUserQuestionOption(
            label: 'Standard 预览包',
            description: '仅包含标准聊天能力，适合快速回归检查。',
            isRecommended: true,
          ),
          AskUserQuestionOption(
            label: '全量回归套件',
            description: '同时运行分析、单测与核心界面视觉基线。',
            isRecommended: false,
          ),
          AskUserQuestionOption(
            label: '仅本地调试',
            description: '跳过打包，仅验证当前工作区改动。',
            isRecommended: false,
          ),
        ],
      ),
    ],
  );
  return ChatMessage(
    id: 101,
    role: MessageRole.assistant,
    text: '请选择本次构建需要验证的发布渠道？',
    timestamp: DateTime(2026, 1, 1, 9, 30),
    status: MessageStatus.completed,
    contentType: MessageContentType.askUserQuestionPrompt,
    payloadJson: request.toJson(),
  );
}

({ChatMessage message, ToolInvocation invocation}) _buildConfirmationFixture() {
  const invocation = ToolInvocation(
    toolName: 'Write',
    arguments: {
      'file_path': '/workspaces/.default/reports/release_checklist.md',
      'content': '# Release Checklist\n- Verify golden baselines\n',
    },
    status: ToolInvocationStatus.awaitingConfirmation,
    summary: '写入 /workspaces/.default/reports/release_checklist.md',
    requiresConfirmation: true,
    decisionReason: '需要保存本次发布检查清单到当前工作区。',
    stepId: 9,
    providerCallId: 'call_write_golden',
  );
  final message = ChatMessage(
    id: 202,
    role: MessageRole.assistant,
    text: invocation.summary,
    timestamp: DateTime(2026, 1, 1, 9, 35),
    status: MessageStatus.completed,
    contentType: MessageContentType.toolInvocation,
    payloadJson: invocation.toJson(),
  );
  return (message: message, invocation: invocation);
}

Widget _buildToolCardsShowcase() {
  return const Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      ToolOutcomeCard(
        model: ToolCardPresentationModel(
          toolName: 'Write',
          variant: ToolCardPresentationVariant.outcomeCard,
          title: '已写入发布清单',
          summary: '已保存 12 行检查项并更新工作区记录。',
          statusLabel: '已完成',
          primaryFields: {
            '文件': 'reports/release_checklist.md',
            '摘要': '包含 3 项核心回归检查',
          },
        ),
      ),
      SizedBox(height: 16),
      ToolExceptionCard(
        model: ToolCardPresentationModel(
          toolName: 'fetch_webpage',
          variant: ToolCardPresentationVariant.exceptionCard,
          title: '网页读取超时',
          summary: '目标站点在限定时间内未返回响应，已保留已有搜索线索。',
          statusLabel: '失败',
          primaryFields: {
            '目标': 'https://example.com/status',
            'nextStep': '可直接基于已获取的摘要继续整理，或稍后重试。',
          },
        ),
      ),
    ],
  );
}

void main() {
  group('Core UI Goldens', () {
    final markdownThemes = <({String key, AppThemeSpec spec})>[
      (key: 'light', spec: AppThemeSpec.light()),
      (key: 'dark', spec: AppThemeSpec.dark()),
      (key: 'claude', spec: AppThemeSpec.claude()),
    ];

    for (final entry in markdownThemes) {
      testWidgets('markdown rich content - ${entry.key} theme', (tester) async {
        await pumpGoldenScene(
          tester,
          theme: entry.spec,
          surfaceSize: const Size(390, 560),
          child: const SingleChildScrollView(
            child: FlutterMarkdownImpl(
              data: _sampleRichMarkdown,
              embedded: true,
            ),
          ),
        );

        await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile('goldens/markdown_rich_${entry.key}.png'),
        );
      });
    }

    final pairThemes = <({String key, AppThemeSpec spec})>[
      (key: 'light', spec: AppThemeSpec.light()),
      (key: 'dark', spec: AppThemeSpec.dark()),
    ];

    for (final entry in pairThemes) {
      testWidgets('ask user question card - ${entry.key} theme',
          (tester) async {
        await pumpGoldenScene(
          tester,
          theme: entry.spec,
          surfaceSize: const Size(390, 520),
          child: SingleChildScrollView(
            child: AskUserQuestionCard(
              message: _buildAskQuestionMessage(),
            ),
          ),
        );

        await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile('goldens/ask_user_question_${entry.key}.png'),
        );
      });

      testWidgets('tool confirmation bottom bar - ${entry.key} theme',
          (tester) async {
        final fixture = _buildConfirmationFixture();
        await pumpGoldenScene(
          tester,
          theme: entry.spec,
          surfaceSize: const Size(390, 320),
          child: Align(
            alignment: Alignment.bottomCenter,
            child: ToolConfirmationBottomBar(
              message: fixture.message,
              invocation: fixture.invocation,
              onContinue: () {},
              onCancel: () {},
              onContinueAndTrust: () {},
            ),
          ),
        );

        await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile('goldens/tool_confirmation_${entry.key}.png'),
        );
      });

      testWidgets('tool outcome and exception cards - ${entry.key} theme',
          (tester) async {
        await pumpGoldenScene(
          tester,
          theme: entry.spec,
          surfaceSize: const Size(390, 420),
          child: _buildToolCardsShowcase(),
        );

        await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile('goldens/tool_outcome_cards_${entry.key}.png'),
        );
      });
    }
  });
}
