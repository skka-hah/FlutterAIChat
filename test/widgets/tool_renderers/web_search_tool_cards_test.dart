import 'dart:convert';

import 'package:ai_chat/models/chat/tool_phase_visibility.dart';
import 'package:ai_chat/models/chat/tool_presentation_event.dart';
import 'package:ai_chat/models/chat/tool_workflow_step.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:ai_chat/widgets/tool_renderers/tool_running_effects.dart';
import 'package:ai_chat/widgets/tool_renderers/web_search_tool_result_card.dart';
import 'package:ai_chat/widgets/tool_renderers/web_search_tool_workflow_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

void main() {
  group('image_search tool cards', () {
    const renderer = WebSearchToolUiRenderer();

    testWidgets('only shows the query while gathering images', (tester) async {
      const step = ToolWorkflowStep(
        stepId: 'image-1',
        turnId: 'turn-1',
        toolName: 'image_search',
        title: '搜索图片',
        summary: '搜索图片',
        status: ToolWorkflowStepStatus.running,
        requiresConfirmation: false,
        details: {'query': '海边日落'},
      );
      expect(step.isContextGatheringTool, isTrue);
      expect(renderer.supportsWorkflowStep(step.toolName), isTrue);
      expect(
        renderer.visibilityForPhase(
          step.toolName,
          ToolPresentationEventPhase.proposed,
        ),
        ToolPhaseVisibility.hidden,
      );
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(body: WebSearchToolWorkflowCard(steps: [step])),
      ));
      expect(find.text('搜索图片'), findsOneWidget);
      expect(find.text('海边日落'), findsOneWidget);
      expect(find.text('执行中'), findsOneWidget);
      expect(find.text('无可用图片'), findsNothing);
      final mark = tester.widget<ActionMark>(find.byType(ActionMark));
      expect(mark.glyph, ActionGlyph.imageSearch);
      expect(mark.running, isTrue);
    });

    testWidgets(
        'distinguishes candidate counts, no results and failed searches',
        (tester) async {
      expect(renderer.supportsResult('image_search'), isTrue);
      for (final (data, status, label) in [
        (
          {
            'images': [
              {'url': 'https://example.org/1.jpg', 'description': '图一'},
              {'url': 'https://example.org/2.jpg', 'description': '图二'},
            ],
          },
          ToolExecutionStatus.success,
          '2 张'
        ),
        ({'images': []}, ToolExecutionStatus.success, '无可用图片'),
        ({'reason': 'network_error'}, ToolExecutionStatus.failure, '失败'),
      ]) {
        await tester.pumpWidget(MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: WebSearchToolResultCard(
              result: ToolResult(
                toolName: 'image_search',
                status: status,
                data: {'query': '海边日落', ...data},
              ),
            ),
          ),
        ));
        expect(find.text('搜索图片'), findsOneWidget);
        expect(find.text('海边日落'), findsOneWidget);
        expect(find.text(label), findsOneWidget);
        expect(find.text('查看来源'), findsNothing);
        expect(find.byTooltip('查看搜索结果'), findsNothing);
        expect(find.byType(Image), findsNothing);
        expect(find.textContaining('example.org'), findsNothing);
        final mark = tester.widget<ActionMark>(find.byType(ActionMark));
        expect(mark.glyph, ActionGlyph.imageSearch);
        expect(mark.running, isFalse);
      }
    });
  });

  group('web_search tool cards', () {
    testWidgets('a partial batch keeps successful sources accessible',
        (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      Future<void> show(Widget card) => tester.pumpWidget(MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(body: card),
          ));
      await show(const WebSearchToolWorkflowCard(steps: [
        ToolWorkflowStep(
          stepId: 'search',
          turnId: 'turn',
          toolName: 'web_search',
          title: '联网搜索',
          summary: '联网搜索',
          status: ToolWorkflowStepStatus.running,
          requiresConfirmation: false,
          details: {
            'queries': ['展览', '开放时间']
          },
        ),
      ]));
      expect(find.text('展览 · 开放时间'), findsOneWidget);
      expect(
          tester.widget<ActionMark>(find.byType(ActionMark)).running, isTrue);
      await show(const WebSearchToolResultCard(
        result: ToolResult(
          toolName: 'web_search',
          status: ToolExecutionStatus.success,
          data: {
            'query': '展览 · 开放时间',
            'queryOutcomes': [
              {'query': '展览', 'status': 'failure', 'reason': 'search_timeout'},
              {'query': '开放时间', 'status': 'success', 'resultCount': 1},
            ],
            'results': [
              {'title': '开放公告', 'url': 'https://example.org/hours'},
            ],
          },
        ),
      ));
      await tester.pumpAndSettle();
      expect(
          tester.widget<ActionMark>(find.byType(ActionMark)).running, isFalse);
      expect(find.text('部分失败'), findsOneWidget);
      expect(find.text('完成'), findsNothing);
      await tester.tap(find.byTooltip('查看搜索结果'));
      await tester.pumpAndSettle();
      expect(find.text('开放公告'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('large text keeps the source action and its status usable',
        (tester) async {
      tester.view.physicalSize = const Size(320, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.light(),
        builder: (_, child) => MediaQuery.withClampedTextScaling(
          minScaleFactor: 2,
          maxScaleFactor: 2,
          child: child!,
        ),
        home: const Scaffold(
          body: WebSearchToolResultCard(
            result: ToolResult(
              toolName: 'web_search',
              status: ToolExecutionStatus.success,
              data: {
                'query': '南京近代建筑散步指南和沿途的书店',
                'results': [
                  {'title': '沿途的书店', 'url': 'https://example.org/map'},
                ],
              },
            ),
          ),
        ),
      ));
      final row = find.byTooltip('查看搜索结果');
      expect(tester.getSize(row).height, greaterThanOrEqualTo(44));
      expect(find.text('完成'), findsNothing);
      expect(
          tester.widget<Icon>(find.byIcon(LucideIcons.check)).semanticLabel,
          '完成');
      await tester.tap(find.textContaining('南京'));
      await tester.pumpAndSettle();
      expect(find.text('沿途的书店'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('only navigable candidates launch and failures stay visible',
        (tester) async {
      const link = 'https://example.org/map?city=nanjing#start';
      final launched = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/url_launcher'),
        (call) async {
          launched.add(call.arguments['url'] as String);
          return false;
        },
      );
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.dark(),
        home: const Scaffold(
          body: WebSearchToolResultCard(
            result: ToolResult(
              toolName: 'web_search',
              status: ToolExecutionStatus.success,
              data: {
                'results': [
                  {'url': link},
                  {'title': '本地文件', 'url': 'file:example.txt'},
                  {'title': '账户页面', 'url': 'https://name@example.org/map'},
                ],
              },
            ),
          ),
        ),
      ));
      await tester.tap(find.byTooltip('查看搜索结果'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('本地文件'));
      await tester.tap(find.text('账户页面'));
      await tester.pumpAndSettle();
      expect(launched, isEmpty);
      expect(find.textContaining('city=nanjing'), findsNothing);
      await tester.tap(find.text('example.org/map'));
      await tester.pumpAndSettle();
      expect(launched, [link]);
      expect(find.text('无法打开此来源，请检查浏览器设置。'), findsOneWidget);
    });

    testWidgets('workflow card summarizes query without exposing max results', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(
            body: WebSearchToolWorkflowCard(
              steps: [
                ToolWorkflowStep(
                  stepId: 'web-1',
                  turnId: 'turn-1',
                  toolName: 'web_search',
                  title: '联网搜索',
                  summary: '准备搜索 OpenAI latest',
                  status: ToolWorkflowStepStatus.running,
                  requiresConfirmation: false,
                  details: {
                    'query': 'OpenAI latest',
                    'maxResults': 5,
                  },
                ),
              ],
            ),
          ),
        ),
      );

      expect(find.text('联网搜索'), findsOneWidget);
      expect(find.text('OpenAI latest'), findsOneWidget);
      expect(find.textContaining('最多'), findsNothing);

      final mark = tester.widget<ActionMark>(find.byType(ActionMark));
      expect(mark.glyph, ActionGlyph.webSearch);
      expect(mark.running, isTrue);
      expect(find.byType(RunningSweepSurface), findsNothing);
    });

    testWidgets('result card shows overview first and sources after expand', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(
            body: WebSearchToolResultCard(
              result: ToolResult(
                toolName: 'web_search',
                status: ToolExecutionStatus.success,
                summary: '已执行联网搜索',
                data: {
                  'query': 'OpenAI latest',
                  'results': [
                    {
                      'title': 'OpenAI News',
                      'source': 'openai.com',
                      'snippet': 'Latest OpenAI update',
                      'url': 'https://openai.com/news',
                    },
                  ],
                },
              ),
            ),
          ),
        ),
      );

      expect(find.textContaining('OpenAI latest'), findsOneWidget);
      expect(find.textContaining('1 条结果'), findsOneWidget);
      expect(find.byTooltip('查看搜索结果'), findsOneWidget);
      expect(find.text('查看来源'), findsNothing);
      final mark = tester.widget<ActionMark>(find.byType(ActionMark));
      expect(mark.glyph, ActionGlyph.webSearch);
      expect(mark.running, isFalse);
      expect(find.text('openai.com'), findsNothing);
      expect(find.text('OpenAI News'), findsNothing);

      await tester.tap(find.byTooltip('查看搜索结果'));
      await tester.pumpAndSettle();

      expect(find.text('1 条结果'), findsOneWidget);
      expect(find.text('OpenAI News'), findsOneWidget);
      expect(find.text('Latest OpenAI update'), findsOneWidget);
    });

    testWidgets('search candidates repair saved titles and multiline snippets',
        (tester) async {
      const snippet = '阿尔卑斯山\n欧洲  山地';
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.dark(),
        home: Scaffold(
          body: WebSearchToolResultCard(
            result: ToolResult(
              toolName: 'web_search',
              status: ToolExecutionStatus.success,
              data: {
                'results': [
                  {
                    'title': latin1.decode(utf8.encode('山脉研究')),
                    'snippet': latin1.decode(utf8.encode(snippet)),
                    'url': 'https://example.org/mountains',
                  },
                  {'title': '无效�', 'url': 'https://example.com'},
                ],
              },
            ),
          ),
        ),
      ));
      expect(find.text('2 条结果'), findsOneWidget);
      await tester.tap(find.byTooltip('查看搜索结果'));
      await tester.pumpAndSettle();
      expect(find.text('山脉研究'), findsOneWidget);
      expect(find.text(snippet), findsOneWidget);
      expect(find.text('example.com'), findsOneWidget);
      expect(find.text('无效�'), findsNothing);
    });
  });
}
