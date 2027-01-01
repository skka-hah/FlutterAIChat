@Tags(['widget'])
library;

import 'package:ai_chat/models/chat/tool_workflow_step.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/services/presentation/turn_sources.dart';
import 'package:ai_chat/services/tool_result_context_projector.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/tools/handlers/delegate_readonly_tool_handler.dart';
import 'package:ai_chat/widgets/tool_renderers/delegate_readonly_tool_renderer.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const renderer = DelegateReadonlyToolUiRenderer();

  testWidgets('renders running workflow and opens subagent detail sheet on tap',
      (tester) async {
    const runningStep = ToolWorkflowStep(
      turnId: '1',
      stepId: 'step-1',
      toolName: DelegateReadonlyToolHandler.name,
      title: '委派只读子任务',
      summary: 'running',
      status: ToolWorkflowStepStatus.running,
      requiresConfirmation: false,
      details: {
        'tasks': [
          {'profile': 'web_research', 'goal': '调研 A 方案价格'},
          {'profile': 'web_research', 'goal': '调研 B 方案价格'},
        ],
      },
    );

    const result = ToolResult(
      toolName: DelegateReadonlyToolHandler.name,
      status: ToolExecutionStatus.success,
      summary: '子任务完成 1/2',
      data: {
        'delegationStarted': true,
        'subagents': [
          {
            'status': 'completed',
            'profile': 'web_research',
            'goal': '调研 A 方案价格',
            'answer': 'A Pro 为每月 29 美元。',
            'usedSideModel': true,
            'webSources': [
              {
                'url': 'https://alpha.example/pricing',
                'title': 'Alpha Pricing',
              },
            ],
          },
          {
            'status': 'timed_out',
            'profile': 'web_research',
            'goal': '调研 B 方案价格',
          },
        ],
      },
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: Builder(
            builder: (context) => renderer.buildWorkflowStep(
              context,
              steps: [runningStep],
              sourceMessage: null,
              isExpanded: false,
              onTap: null,
            )!,
          ),
        ),
      ),
    );
    expect(find.textContaining('2 项子任务 · 网页调研'), findsOneWidget);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: Builder(
            builder: (context) => renderer.buildResult(
              context,
              result: result,
              sourceMessage: null,
            )!,
          ),
        ),
      ),
    );
    expect(find.textContaining('完成 1/2 · 1 份来源'), findsOneWidget);
    expect(find.text('部分完成'), findsOneWidget);

    await tester.tap(find.textContaining('完成 1/2 · 1 份来源'));
    await tester.pumpAndSettle();

    expect(find.text('子任务查证详情'), findsOneWidget);
    expect(find.text('调研 A 方案价格'), findsOneWidget);
    expect(find.textContaining('辅助模型'), findsOneWidget);
    expect(find.text('超时'), findsOneWidget);
  });

  test('projects subagent webSources to planner context and TurnSources', () {
    const result = ToolResult(
      toolName: DelegateReadonlyToolHandler.name,
      status: ToolExecutionStatus.success,
      summary: '子任务完成 1/1',
      data: {
        'delegationStarted': true,
        'subagents': [
          {
            'status': 'completed',
            'profile': 'web_research',
            'goal': 'Check Alpha pricing',
            'answer': 'Alpha Pro costs \$29/month.',
            'webSources': [
              {
                'url': 'https://short.example/alpha',
                'finalUrl': 'https://alpha.example/plans/pro',
                'title': 'Alpha Pro Pricing',
              },
            ],
          },
        ],
      },
    );

    final projected =
        const ToolResultContextProjector().projectToContextText(result)!;
    expect(projected, contains('[web_research]'));
    expect(projected, contains('Check Alpha pricing'));
    expect(
      projected,
      contains('Web source: Alpha Pro Pricing (https://alpha.example/plans/pro)'),
    );

    final toolMessage = ChatMessage(
      text: '子任务完成 1/1',
      role: MessageRole.assistant,
      contentType: MessageContentType.toolResult,
      payloadJson: {
        'agentTurnId': 9,
        'toolName': DelegateReadonlyToolHandler.name,
        'status': 'success',
        'data': result.data,
      },
    );
    final refs = referencesForTurn(
      answer: 'Confirmed at [Alpha](https://short.example/alpha).',
      messages: [toolMessage],
      turnId: 9,
    );
    expect(refs.sources, hasLength(1));
    expect(
      refs.sources.single.uri.toString(),
      'https://alpha.example/plans/pro',
    );
    expect(refs.sources.single.title, 'Alpha Pro Pricing');
    expect(refs.sources.single.cited, isTrue);
    expect(refs.sources.single.retrieved, isTrue);
  });
}
