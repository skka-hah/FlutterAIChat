import 'dart:async';

import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/tool/tool_invocation.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/tool_confirmation/tool_confirmation_bottom_bar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('ToolConfirmationBottomBar', () {
    testWidgets('file approvals show the target while preserving its identity',
        (tester) async {
      const target = '/workspaces/old-id/notes/old/draft.md';
      const invocation = ToolInvocation(
        toolName: 'Delete',
        arguments: {'file_path': target},
        status: ToolInvocationStatus.awaitingConfirmation,
        summary: '请确认执行工具：删除文件',
        requiresConfirmation: true,
      );
      String? approved;
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.dark(),
        home: Scaffold(
          body: ToolConfirmationBottomBar(
            message: ChatMessage(id: 1, role: MessageRole.assistant, text: ''),
            invocation: invocation,
            onContinue: () =>
                approved = invocation.arguments['file_path'] as String?,
          ),
        ),
      ));
      expect(find.text('notes/old/draft.md'), findsOneWidget);
      expect(find.textContaining('/workspaces/'), findsNothing);
      await tester.tap(find.text('仅本次允许'));
      expect(approved, target);
    });

    testWidgets('shows backend approval reason and one-time decisions',
        (tester) async {
      var rejected = false;
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: ToolConfirmationBottomBar.backend(
            toolName: 'Write',
            summary: 'Confirmation requested by the backend',
            onContinue: () {},
            onCancel: () => rejected = true,
          ),
        ),
      ));
      expect(find.text('写入文件'), findsOneWidget);
      expect(
          find.text('Confirmation requested by the backend'), findsOneWidget);
      expect(find.text('仅本次允许'), findsOneWidget);
      expect(find.textContaining('始终允许'), findsNothing);
      await tester.tap(find.text('拒绝'));
      expect(rejected, isTrue);
    });

    testWidgets(
        'renders invocation summary and omits unavailable persistent trust',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: ToolConfirmationBottomBar(
              message: ChatMessage(
                id: 1,
                text: '准备执行工具',
                role: MessageRole.assistant,
              ),
              invocation: const ToolInvocation(
                toolName: 'Write',
                arguments: {'file_path': '/workspaces/.default/draft.md'},
                status: ToolInvocationStatus.awaitingConfirmation,
                summary: '准备写入 /workspaces/.default/draft.md',
                requiresConfirmation: true,
              ),
            ),
          ),
        ),
      );

      expect(find.text('写入文件'), findsOneWidget);
      expect(find.text('准备写入 draft.md'), findsOneWidget);
      expect(find.text('draft.md'), findsNothing);
      expect(find.text('仅本次允许'), findsOneWidget);
      expect(find.text('拒绝'), findsOneWidget);
      expect(find.textContaining('始终允许'), findsNothing);
    });

    testWidgets('invokes callbacks from all action buttons', (tester) async {
      var continued = false;
      var cancelled = false;
      var trusted = false;

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: ToolConfirmationBottomBar(
              message: ChatMessage(
                id: 1,
                text: '准备执行工具',
                role: MessageRole.assistant,
              ),
              invocation: const ToolInvocation(
                toolName: 'Edit',
                arguments: {'file_path': 'main.dart'},
                status: ToolInvocationStatus.awaitingConfirmation,
                summary: '准备编辑 main.dart',
                requiresConfirmation: true,
              ),
              onContinue: () => continued = true,
              onCancel: () => cancelled = true,
              onContinueAndTrust: () => trusted = true,
            ),
          ),
        ),
      );

      await tester.tap(find.text('仅本次允许'));
      await tester.pump();
      await tester.tap(find.text('拒绝'));
      await tester.pump();
      await tester.tap(find.textContaining('始终允许'));
      await tester.pump();

      expect(continued, isTrue);
      expect(cancelled, isTrue);
      expect(trusted, isTrue);
    });

    testWidgets('Skill creation reviews the exact instructions before approval',
        (tester) async {
      const instructions = '  ## 处理流程\n提取重点。\n核对原文。  ';
      final confirmation = Completer<void>();
      var approved = 0;
      await _openProposal(
        tester,
        tool: 'create_skill',
        arguments: const {
          'name': 'weekly-review',
          'description': '整理每周计划的完成情况',
          'instructions': instructions,
        },
        confirm: () {
          approved++;
          return confirmation.future;
        },
      );
      expect(find.text('创建 Skill'), findsOneWidget);
      expect(find.text('weekly-review'), findsOneWidget);
      expect(find.text('整理每周计划的完成情况'), findsOneWidget);
      expect(find.text(instructions), findsNothing);
      expect(find.textContaining('始终允许'), findsNothing);

      final preview = find.widgetWithText(TextButton, '查看完整指令');
      expect(tester.getSize(preview).height, greaterThanOrEqualTo(44));
      await tester.tap(preview);
      await tester.pumpAndSettle();
      expect(find.text('Skill 指令'), findsOneWidget);
      expect(find.widgetWithText(SelectableText, instructions), findsOneWidget);
      expect(
          find.widgetWithText(SelectableText, '整理每周计划的完成情况'), findsOneWidget);
      expect(approved, 0);

      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      final approve = find.widgetWithText(FilledButton, '确认创建');
      await tester.tap(approve);
      await tester.tap(approve);
      await tester.pump();
      expect(approved, 1);
      expect(tester.widget<FilledButton>(approve).onPressed, isNull);
      expect(tester.widget<TextButton>(preview).onPressed, isNull);
      expect(find.text('正在提交决定'), findsOneWidget);
      confirmation.complete();
      await tester.pumpAndSettle();
    });

    testWidgets('task review shows the local schedule and supports rejection',
        (tester) async {
      const prompt = '  整理读书笔记。\n按章节提炼问题。  ';
      var declined = 0;
      await _openProposal(
        tester,
        tool: 'create_personal_task',
        arguments: {
          'title': '复习准备',
          'prompt': prompt,
          'runAt': DateTime(2031, 4, 18, 9, 20, 37).toUtc().toIso8601String(),
          'modelLabel': '测试供应商 · 测试模型',
        },
        deny: () => declined++,
      );
      expect(find.text('安排个人任务'), findsOneWidget);
      expect(find.text('复习准备'), findsOneWidget);
      expect(find.text('2031-04-18 09:20:37（本机时间）'), findsOneWidget);
      expect(find.text('可在计划时间后的 30 分钟内启动'), findsOneWidget);
      expect(find.text('执行模型 测试供应商 · 测试模型'), findsOneWidget);
      expect(find.textContaining('始终允许'), findsNothing);
      await tester.tap(find.text('查看完整任务'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(SelectableText, prompt), findsOneWidget);
      expect(declined, 0);
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('拒绝'));
      await tester.pumpAndSettle();
      expect(declined, 1);
    });

    testWidgets('time without a zone cannot be approved', (tester) async {
      await _openProposal(
        tester,
        tool: 'create_personal_task',
        arguments: const {
          'title': '无法确定的任务',
          'prompt': '整理提纲',
          'runAt': '2031-04-18T09:20:00',
        },
      );
      final approve = find.widgetWithText(FilledButton, '确认安排');
      expect(tester.widget<FilledButton>(approve).onPressed, isNull);
      expect(find.text('提案内容不完整。拒绝后可请助手重新生成。'), findsOneWidget);
      expect(find.text('查看完整任务'), findsNothing);
    });
  });
}

Future<void> _openProposal(
  WidgetTester tester, {
  required String tool,
  required Map<String, dynamic> arguments,
  FutureOr<void> Function()? confirm,
  VoidCallback? deny,
}) async {
  await tester.binding.setSurfaceSize(const Size(390, 844));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(MaterialApp(
    theme: AppTheme.light(),
    home: Scaffold(
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: ToolConfirmationBottomBar(
          message: ChatMessage(id: 1, role: MessageRole.assistant, text: ''),
          invocation: ToolInvocation(
            toolName: tool,
            arguments: arguments,
            status: ToolInvocationStatus.awaitingConfirmation,
            summary: '准备创建',
            requiresConfirmation: true,
          ),
          onContinue: confirm ?? () => fail('Unexpected approval'),
          onCancel: deny ?? () => fail('Unexpected rejection'),
          onContinueAndTrust: () => fail('Persistent trust is unavailable'),
        ),
      ),
    ),
  ));
  await tester.pumpAndSettle();
}
