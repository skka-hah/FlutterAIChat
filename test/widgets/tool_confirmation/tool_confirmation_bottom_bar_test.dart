import 'dart:async';

import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/tool/tool_invocation.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/tool_confirmation/tool_confirmation_bottom_bar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('ToolConfirmationBottomBar', () {
    testWidgets(
        'delete approval shows permanent effect and only one-time action',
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
            onContinueAndTrust: () => fail('Delete cannot be trusted globally'),
          ),
        ),
      ));
      expect(find.text('notes/old/draft.md'), findsOneWidget);
      expect(find.textContaining('/workspaces/'), findsNothing);
      expect(find.textContaining('永久删除'), findsOneWidget);
      expect(find.textContaining('始终允许'), findsNothing);
      await tester.tap(find.text('确认删除'));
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
        trust: () => fail('Skill creation requires individual approval'),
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

    testWidgets('personality permission previews the proposed text',
        (tester) async {
      final text = '  # 工作偏好\n${'优先给出依据。\n' * 65}  ';
      var approved = 0;
      await _openProposal(
        tester,
        tool: 'update_assistant_personality',
        arguments: {'text': text, 'expectedRevision': 'base-revision'},
        confirm: () => approved++,
        trust: () => fail('One-time approval must not grant persistent trust'),
      );

      expect(find.text('更新性格'), findsOneWidget);
      expect(find.text('本次将写入以下性格描述。'), findsOneWidget);
      expect(find.widgetWithText(SelectableText, text), findsOneWidget);
      final review = find.byKey(const ValueKey('assistant-personality-review'));
      final scrollables =
          find.descendant(of: review, matching: find.byType(Scrollable));
      expect(
          tester
              .state<ScrollableState>(scrollables.first)
              .position
              .maxScrollExtent,
          greaterThan(0));
      expect(find.text('base-revision'), findsNothing);
      expect(find.text('始终允许「更新性格」'), findsOneWidget);
      expect(approved, 0);

      await tester.tap(find.text('仅本次允许'));
      expect(approved, 1);
    });

    testWidgets(
        'persistent personality permission uses the trust callback once',
        (tester) async {
      final pending = Completer<void>();
      var grants = 0;
      var approvalPresses = 0;
      await _openProposal(
        tester,
        tool: 'update_assistant_personality',
        arguments: const {'text': '先给结论。', 'expectedRevision': 'base-revision'},
        trust: () {
          grants++;
          return pending.future;
        },
        onApprovalPointerDown: (_) => approvalPresses++,
      );

      final alwaysAllow = find.widgetWithText(TextButton, '始终允许「更新性格」');
      final allowOnce = find.widgetWithText(FilledButton, '仅本次允许');
      final reject = find.widgetWithText(OutlinedButton, '拒绝');
      expect(
        find.ancestor(
          of: alwaysAllow,
          matching: find.byWidgetPredicate((widget) =>
              widget is Semantics &&
              widget.properties.hint == '以后小伴可以直接修改性格，可在设置撤销'),
        ),
        findsOneWidget,
      );
      expect(tester.getSize(alwaysAllow).height, greaterThanOrEqualTo(44));
      await tester.tap(alwaysAllow);
      await tester.tap(alwaysAllow);
      await tester.pump();
      expect(grants, 1);
      expect(approvalPresses, 1);
      expect(tester.widget<TextButton>(alwaysAllow).onPressed, isNull);
      expect(tester.widget<FilledButton>(allowOnce).onPressed, isNull);
      expect(tester.widget<OutlinedButton>(reject).onPressed, isNull);
      expect(find.text('正在提交决定'), findsOneWidget);

      pending.complete();
      await tester.pumpAndSettle();
      expect(find.text('正在提交决定'), findsNothing);
    });

    testWidgets('clearing a personality shows its effect before permission',
        (tester) async {
      var denied = false;
      await _openProposal(
        tester,
        tool: 'update_assistant_personality',
        arguments: const {'text': '', 'expectedRevision': 'base-revision'},
        deny: () => denied = true,
      );

      expect(find.text('本次修改将清空性格描述。'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, '仅本次允许'), findsOneWidget);
      expect(find.textContaining('始终允许'), findsNothing);
      await tester.tap(find.text('拒绝'));
      expect(denied, isTrue);
    });

    testWidgets('incomplete personality proposal cannot grant permission',
        (tester) async {
      await _openProposal(
        tester,
        tool: 'update_assistant_personality',
        arguments: const {'text': '先给结论。'},
        trust: () => fail('Incomplete proposal cannot grant persistent trust'),
      );

      expect(find.textContaining('提案内容不完整'), findsOneWidget);
      expect(
          tester
              .widget<FilledButton>(find.widgetWithText(FilledButton, '仅本次允许'))
              .onPressed,
          isNull);
      expect(
          tester
              .widget<TextButton>(find.widgetWithText(TextButton, '始终允许「更新性格」'))
              .onPressed,
          isNull);
    });
  });
}

Future<void> _openProposal(
  WidgetTester tester, {
  required String tool,
  required Map<String, dynamic> arguments,
  FutureOr<void> Function()? confirm,
  VoidCallback? deny,
  FutureOr<void> Function()? trust,
  ValueChanged<PointerDownEvent>? onApprovalPointerDown,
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
          onContinueAndTrust: trust,
          onApprovalPointerDown: onApprovalPointerDown,
        ),
      ),
    ),
  ));
  await tester.pumpAndSettle();
}
