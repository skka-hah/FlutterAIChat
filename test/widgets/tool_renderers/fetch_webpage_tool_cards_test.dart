import 'dart:convert';

import 'package:ai_chat/models/chat/tool_workflow_step.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:ai_chat/widgets/tool_renderers/fetch_webpage_tool_result_card.dart';
import 'package:ai_chat/widgets/tool_renderers/fetch_webpage_tool_workflow_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('fetch_webpage tool cards', () {
    testWidgets('page details open the final URL without printing its query',
        (tester) async {
      const destination = 'https://walk.example.org/map?q=hidden#route';
      final opened = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/url_launcher'),
        (call) async {
          opened.add(call.arguments['url'] as String);
          return true;
        },
      );
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(
          body: FetchWebpageToolResultCard(
            result: ToolResult(
              toolName: 'fetch_webpage',
              status: ToolExecutionStatus.success,
              data: {
                'url': 'https://example.org/start',
                'finalUrl': destination,
                'processedContent': '散步指南',
              },
            ),
          ),
        ),
      ));
      await tester.tap(find.text('example.org'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('来源与细节'));
      await tester.pumpAndSettle();
      expect(find.text('https://walk.example.org/map'), findsOneWidget);
      expect(find.textContaining('hidden'), findsNothing);
      expect(opened, isEmpty);
      await tester.tap(find.text('walk.example.org/map'));
      await tester.pumpAndSettle();
      expect(opened, [destination]);
      expect(find.text('网页详情'), findsNothing);
    });

    testWidgets('only an executing page read animates its page mark',
        (tester) async {
      for (final status in ToolWorkflowStepStatus.values) {
        final step = ToolWorkflowStep(
          stepId: 'page',
          turnId: 'turn',
          toolName: 'fetch_webpage',
          title: '',
          summary: '',
          status: status,
          requiresConfirmation: false,
        );
        await tester.pumpWidget(MaterialApp(
          theme: AppTheme.dark(),
          home: Scaffold(body: FetchWebpageToolWorkflowCard(steps: [step])),
        ));
        final mark = tester.widget<ActionMark>(find.byType(ActionMark));
        expect(mark.glyph, ActionGlyph.webpage);
        expect(mark.running, status == ToolWorkflowStepStatus.running);
        if (!mark.running) await tester.pumpAndSettle();
      }
    });

    testWidgets('workflow card shows host and prompt summary', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(
            body: FetchWebpageToolWorkflowCard(
              steps: [
                ToolWorkflowStep(
                  stepId: 'fetch-1',
                  turnId: 'turn-1',
                  toolName: 'fetch_webpage',
                  title: '读取网页',
                  summary: '准备读取网页',
                  status: ToolWorkflowStepStatus.running,
                  requiresConfirmation: false,
                  details: {
                    'url': 'https://flutter.dev/docs',
                    'prompt': '提取和键盘焦点丢失相关的信息',
                  },
                ),
              ],
            ),
          ),
        ),
      );

      expect(find.text('读取网页'), findsOneWidget);
      expect(find.text('flutter.dev'), findsOneWidget);
      expect(find.textContaining('键盘焦点丢失'), findsOneWidget);
      expect(find.text('https://flutter.dev/docs'), findsNothing);
    });

    testWidgets('completed workflow card stays compact before result card', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(
            body: FetchWebpageToolWorkflowCard(
              steps: [
                ToolWorkflowStep(
                  stepId: 'fetch-1',
                  turnId: 'turn-1',
                  toolName: 'fetch_webpage',
                  title: '读取网页',
                  summary: '已返回网页处理结果',
                  status: ToolWorkflowStepStatus.completed,
                  requiresConfirmation: false,
                  details: {
                    'url': 'https://flutter.dev/docs',
                    'prompt': '提取和焦点丢失相关的信息',
                    'resultPreview': '页面提到频繁 rebuild 可能导致焦点丢失。',
                  },
                ),
              ],
            ),
          ),
        ),
      );

      await tester.tap(find.text('flutter.dev'));
      await tester.pumpAndSettle();

      expect(find.text('flutter.dev'), findsOneWidget);
      expect(find.textContaining('焦点丢失'), findsOneWidget);
      expect(find.text('网页详情'), findsNothing);
    });

    testWidgets(
        'result card collapsed state shows host prompt and result preview', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(
            body: FetchWebpageToolResultCard(
              result: ToolResult(
                toolName: 'fetch_webpage',
                status: ToolExecutionStatus.success,
                summary: '已返回网页处理结果',
                data: {
                  'url': 'https://flutter.dev/docs',
                  'host': 'flutter.dev',
                  'prompt': '提取和焦点丢失相关的信息',
                  'resultPreview': '页面提到频繁 rebuild 可能导致焦点丢失。',
                  'processedContent':
                      '页面提到频繁 rebuild 可能导致焦点丢失，并建议减少输入节点被替换的次数。',
                },
              ),
            ),
          ),
        ),
      );

      expect(find.text('flutter.dev'), findsOneWidget);
      expect(find.textContaining('焦点丢失'), findsWidgets);
      expect(find.textContaining('频繁 rebuild'), findsOneWidget);
      expect(find.byTooltip('查看详情'), findsOneWidget);
      final mark = tester.widget<ActionMark>(find.byType(ActionMark));
      expect(mark.glyph, ActionGlyph.webpage);
      expect(mark.running, isFalse);
    });

    testWidgets(
        'result card opens bottom sheet and shows markdown content sections', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(
            body: FetchWebpageToolResultCard(
              result: ToolResult(
                toolName: 'fetch_webpage',
                status: ToolExecutionStatus.success,
                summary: '已返回网页处理结果',
                data: {
                  'url': 'https://flutter.dev/docs',
                  'host': 'flutter.dev',
                  'prompt': '提取和焦点丢失相关的信息',
                  'resultPreview': '页面提到频繁 rebuild 可能导致焦点丢失。',
                  'processedContent':
                      '## Heading\n\n- item 1\n- item 2\n\n页面提到频繁 rebuild 可能导致焦点丢失，并建议减少输入节点被替换的次数。',
                  'rawExcerpt': 'When the input node is replaced too often...',
                },
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('flutter.dev'));
      await tester.pumpAndSettle();

      expect(find.text('flutter.dev'), findsWidgets);
      expect(find.text('网页详情'), findsOneWidget);
      expect(find.text('读取要求'), findsNothing);
      expect(find.text('来源与细节'), findsOneWidget);
      expect(find.text('Heading'), findsOneWidget);
      expect(find.text('item 1'), findsOneWidget);
      expect(find.textContaining('When the input node'), findsNothing);
      await tester.tap(find.text('来源与细节'));
      await tester.pumpAndSettle();
      expect(find.text('读取要求'), findsOneWidget);
      expect(find.text('提取和焦点丢失相关的信息'), findsNWidgets(2));
      expect(find.text('原始摘录'), findsOneWidget);
      expect(find.textContaining('When the input node'), findsOneWidget);
    });

    testWidgets('saved page titles and previews are repaired only for display',
        (tester) async {
      const title = '海洋生态';
      const preview = '潮间带\n物种  观察';
      final storedTitle = latin1.decode(utf8.encode(title));
      final storedPreview = latin1.decode(utf8.encode(preview));
      final result = ToolResult(
        toolName: 'fetch_webpage',
        status: ToolExecutionStatus.success,
        data: {
          'url': 'https://example.org/ocean',
          'title': storedTitle,
          'resultPreview': storedPreview,
          'rawExcerpt': storedPreview,
        },
      );
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.dark(),
        home: Scaffold(body: FetchWebpageToolResultCard(result: result)),
      ));
      expect(find.text(preview), findsOneWidget);
      await tester.tap(find.byTooltip('查看详情'));
      await tester.pumpAndSettle();
      expect(find.text(title), findsOneWidget);
      await tester.tap(find.text('来源与细节'));
      await tester.pumpAndSettle();
      expect(find.text('标题'), findsOneWidget);
      expect(find.text(title), findsNWidgets(2));
      expect(find.text('原始摘录'), findsOneWidget);
      expect(find.text(preview), findsWidgets);
      expect(result.data['title'], storedTitle);
      expect(result.data['resultPreview'], storedPreview);
    });

    testWidgets(
        'unreadable titles fall back to host and long text stays intact',
        (tester) async {
      final article = latin1.decode(utf8.encode('例' * 180));
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: FetchWebpageToolResultCard(
            result: ToolResult(
              toolName: 'fetch_webpage',
              status: ToolExecutionStatus.success,
              data: {
                'url': 'https://example.org/page',
                'title': '坏�',
                'processedContent': article,
              },
            ),
          ),
        ),
      ));
      expect(find.text(article), findsOneWidget);
      await tester.tap(find.byTooltip('查看详情'));
      await tester.pumpAndSettle();
      expect(find.text('example.org'), findsOneWidget);
      expect(find.text('example.org/page'), findsOneWidget);
      expect(find.textContaining('坏�'), findsNothing);
    });
  });
}
