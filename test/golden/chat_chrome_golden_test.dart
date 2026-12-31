@Tags(['golden'])
library;

import 'package:ai_chat/models/chat/send_message_request.dart';
import 'package:ai_chat/models/chat/tool_card_presentation_model.dart';
import 'package:ai_chat/models/chat/tool_card_presentation_variant.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/session/context_usage_category.dart';
import 'package:ai_chat/models/session/context_usage_top_item.dart';
import 'package:ai_chat/models/session/context_window_segment.dart';
import 'package:ai_chat/models/session/context_window_snapshot.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/services/follow_up_dispatch_queue.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/widgets/chat_blocks/tool_inline_step_row.dart';
import 'package:ai_chat/widgets/chat_follow_up_strip.dart';
import 'package:ai_chat/widgets/context_window/context_window_bottom_sheet.dart';
import 'package:ai_chat/widgets/settings/settings_row.dart';
import 'package:ai_chat/widgets/settings/settings_summary_group.dart';
import 'package:ai_chat/widgets/settings/settings_value_badge.dart';
import 'package:ai_chat/widgets/shared/app_compact_switch.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'golden_test_harness.dart';

ContextWindowSnapshot _buildContextWindowSnapshot() {
  return const ContextWindowSnapshot(
    modelName: 'Claude Sonnet 4',
    maxContextTokens: 200000,
    effectiveInputBudget: 160000,
    autoCompactTriggerTokens: 136000,
    totalEstimatedInputTokens: 84200,
    plannerInputUsageRatio: 0.619,
    totalWindowUsageRatio: 0.421,
    effectiveInputUsageRatio: 0.526,
    plannerReserveTokens: 24000,
    didCompactHistory: true,
    snapshotCoveredUntilTurnId: 12,
    recentCompletedTurnCount: 4,
    segments: [
      ContextWindowSegment(
        type: ContextWindowSegmentType.systemPrompt,
        label: '系统提示',
        estimatedTokens: 6200,
        shareOfTotalWindow: 0.031,
        shareOfEffectiveInput: 0.039,
        isPlannerVisible: true,
      ),
      ContextWindowSegment(
        type: ContextWindowSegmentType.historySummary,
        label: '历史摘要',
        estimatedTokens: 14000,
        shareOfTotalWindow: 0.070,
        shareOfEffectiveInput: 0.088,
        isPlannerVisible: true,
      ),
      ContextWindowSegment(
        type: ContextWindowSegmentType.recentCompletedTurns,
        label: '近期对话',
        estimatedTokens: 42000,
        shareOfTotalWindow: 0.210,
        shareOfEffectiveInput: 0.262,
        isPlannerVisible: true,
      ),
      ContextWindowSegment(
        type: ContextWindowSegmentType.currentTurnTranscript,
        label: '本轮对话',
        estimatedTokens: 22000,
        shareOfTotalWindow: 0.110,
        shareOfEffectiveInput: 0.137,
        isPlannerVisible: true,
      ),
      ContextWindowSegment(
        type: ContextWindowSegmentType.reservedOutput,
        label: '回答预留',
        estimatedTokens: 16000,
        shareOfTotalWindow: 0.080,
        shareOfEffectiveInput: 0.100,
        isPlannerVisible: false,
      ),
      ContextWindowSegment(
        type: ContextWindowSegmentType.freeHeadroom,
        label: '剩余可用空间',
        estimatedTokens: 91800,
        shareOfTotalWindow: 0.459,
        shareOfEffectiveInput: 0.474,
        isPlannerVisible: false,
      ),
    ],
    categories: [
      ContextUsageCategory(
        type: ContextUsageCategoryType.recentConversation,
        label: '近期对话',
        estimatedTokens: 42000,
        shareOfTotalWindow: 0.210,
      ),
      ContextUsageCategory(
        type: ContextUsageCategoryType.toolResults,
        label: '工具结果',
        estimatedTokens: 22000,
        shareOfTotalWindow: 0.110,
      ),
      ContextUsageCategory(
        type: ContextUsageCategoryType.historySummary,
        label: '历史摘要',
        estimatedTokens: 14000,
        shareOfTotalWindow: 0.070,
      ),
      ContextUsageCategory(
        type: ContextUsageCategoryType.systemSettings,
        label: '系统与设定',
        estimatedTokens: 6200,
        shareOfTotalWindow: 0.031,
      ),
    ],
    topItems: [
      ContextUsageTopItem(
        toolName: 'Read',
        objectLabel: 'docs/architecture/streaming-pipeline.md',
        estimatedTokens: 12400,
        shareOfTotalWindow: 0.062,
      ),
      ContextUsageTopItem(
        toolName: 'fetch_webpage',
        objectLabel: 'https://docs.example.com/releases/v2?token=secret',
        estimatedTokens: 6800,
        shareOfTotalWindow: 0.034,
      ),
    ],
  );
}

FollowUpDispatchQueue _buildFollowUpQueue() {
  final queue = FollowUpDispatchQueue();
  queue.enqueue(
    groupId: 1,
    request: const SendMessageRequest(
      text: '先只检查本次改动涉及的模块',
      dispatchMode: SendMessageDispatchMode.steer,
    ),
  );
  queue.enqueue(
    groupId: 1,
    request: const SendMessageRequest(
      text: '完成后整理一份回归摘要发我',
      dispatchMode: SendMessageDispatchMode.queue,
    ),
  );
  queue.recover(
    1,
    const SendMessageRequest(
      text: '上次中断的追问内容，支持一键放回输入框',
    ),
  );
  return queue;
}

Widget _buildToolInlineStepsShowcase() {
  return const Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      ToolInlineStepRow(
        model: ToolCardPresentationModel(
          toolName: 'web_search',
          variant: ToolCardPresentationVariant.inlineStep,
          title: '搜索 Flutter 3.35 视觉回归指南',
          summary: '已整理 6 条相关结果，准备交叉核对版本变更说明。',
          statusLabel: '已完成',
        ),
      ),
      SizedBox(height: 8),
      ToolInlineStepRow(
        model: ToolCardPresentationModel(
          toolName: 'Read',
          variant: ToolCardPresentationVariant.inlineStep,
          title: '读取 test/golden/golden_test_harness.dart',
          summary: '确认字体加载与视口重置约定。',
          statusLabel: '124 行',
        ),
      ),
      SizedBox(height: 8),
      ToolInlineStepRow(
        model: ToolCardPresentationModel(
          toolName: 'Write',
          variant: ToolCardPresentationVariant.inlineStep,
          title: '生成回归基线检查清单',
          summary: '保存至 reports/visual_baseline.md，等待最终审阅。',
          statusLabel: '已保存',
        ),
      ),
    ],
  );
}

Widget _buildSettingsSummaryShowcase() {
  return SettingsSummaryGroup(
    title: '模型与对话',
    headerTrailing: const SettingsValueBadge(
      label: '已就绪',
      tone: SettingsValueBadgeTone.success,
    ),
    children: [
      SettingsRow(
        title: '默认对话模型',
        subtitle: '自动同步主对话与辅助总结能力',
        leading: const Icon(Icons.auto_awesome_outlined),
        trailing: const SettingsValueBadge(
          label: 'Claude Sonnet 4',
          tone: SettingsValueBadgeTone.active,
        ),
        onTap: () {},
      ),
      SettingsRow.toggle(
        title: '自动生成对话标题',
        subtitle: '首轮完成后使用侧模型提炼简短标题',
        leading: const Icon(Icons.short_text_rounded),
        trailing: AppCompactSwitch(
          value: true,
          onChanged: (_) {},
        ),
      ),
      const SettingsRow(
        title: '上下文安全余量',
        subtitle: '达到阈值后自动压缩较早历史',
        leading: Icon(Icons.data_usage_rounded),
        trailing: SettingsValueBadge(
          label: '68% 触发',
          tone: SettingsValueBadgeTone.neutral,
        ),
      ),
    ],
  );
}

void main() {
  group('Chat Chrome Goldens', () {
    final pairThemes = <({String key, AppThemeSpec spec})>[
      (key: 'light', spec: AppThemeSpec.light()),
      (key: 'dark', spec: AppThemeSpec.dark()),
    ];

    for (final entry in pairThemes) {
      testWidgets('tool inline step rows - ${entry.key} theme', (tester) async {
        await pumpGoldenScene(
          tester,
          theme: entry.spec,
          surfaceSize: const Size(390, 280),
          child: _buildToolInlineStepsShowcase(),
        );

        await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile('goldens/tool_inline_step_rows_${entry.key}.png'),
        );
      });

      testWidgets('context window bottom sheet - ${entry.key} theme',
          (tester) async {
        await pumpGoldenScene(
          tester,
          theme: entry.spec,
          surfaceSize: const Size(390, 680),
          padding: EdgeInsets.zero,
          child: ContextWindowBottomSheet(
            snapshot: _buildContextWindowSnapshot(),
          ),
        );

        await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile('goldens/context_window_sheet_${entry.key}.png'),
        );
      });

      testWidgets('chat follow up strip - ${entry.key} theme', (tester) async {
        final queue = _buildFollowUpQueue();
        addTearDown(queue.dispose);

        await pumpGoldenScene(
          tester,
          theme: entry.spec,
          surfaceSize: const Size(390, 260),
          providerOverrides: <Override>[
            currentGroupProvider.overrideWith(
              (ref) => ChatGroup(id: 1, title: 'Release Review'),
            ),
            followUpDispatchQueueProvider(1).overrideWith((ref) => queue),
            sendPhaseProvider.overrideWithValue(ChatSendPhase.streamingResponse),
            chatBackendCapabilitiesProvider.overrideWithValue(
              const ChatBackendCapabilities(
                canQueueInput: true,
                canSteer: true,
                canStop: true,
                canAttachFiles: true,
              ),
            ),
            activePendingToolConfirmationProvider.overrideWithValue(null),
            activeChatBackendPendingInteractionProvider.overrideWithValue(null),
            voiceInputControllerProvider.overrideWithValue(null),
          ],
          child: const Align(
            alignment: Alignment.bottomCenter,
            child: ChatFollowUpStrip(),
          ),
        );

        await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile('goldens/chat_follow_up_strip_${entry.key}.png'),
        );
      });

      testWidgets('settings summary group - ${entry.key} theme',
          (tester) async {
        await pumpGoldenScene(
          tester,
          theme: entry.spec,
          surfaceSize: const Size(390, 340),
          child: SingleChildScrollView(
            child: _buildSettingsSummaryShowcase(),
          ),
        );

        await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile('goldens/settings_summary_group_${entry.key}.png'),
        );
      });
    }
  });
}
