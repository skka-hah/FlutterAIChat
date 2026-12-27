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
            onContinue: () => approved = invocation.arguments['file_path'] as String?,
          ),
        ),
      ));
      expect(find.text('notes/old/draft.md'), findsOneWidget);
      expect(find.textContaining('/workspaces/'), findsNothing);
      await tester.tap(find.text('继续'));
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
      expect(find.text('继续，以后不再确认'), findsNothing);
      await tester.tap(find.text('拒绝'));
      expect(rejected, isTrue);
    });

    testWidgets('renders invocation summary and three actions', (tester) async {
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
      expect(find.text('继续'), findsOneWidget);
      expect(find.text('取消'), findsOneWidget);
      expect(find.text('继续，以后不再确认'), findsOneWidget);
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

      await tester.tap(find.text('继续'));
      await tester.pump();
      await tester.tap(find.text('取消'));
      await tester.pump();
      await tester.tap(find.text('继续，以后不再确认'));
      await tester.pump();

      expect(continued, isTrue);
      expect(cancelled, isTrue);
      expect(trusted, isTrue);
    });
  });
}
