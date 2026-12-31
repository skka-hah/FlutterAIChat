import 'package:ai_chat/models/chat/tool_workflow_step.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:ai_chat/widgets/tool_renderers/generate_image_tool_renderer.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

void main() {
  group('generate_image tool cards', () {
    testWidgets('parameter values scale with the surrounding reading text',
        (tester) async {
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(
          body: MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(2)),
            child: SingleChildScrollView(
              child: SizedBox(
                width: 248,
                child: GenerateImageParameterDetails(
                  data: {'prompt': '白色的房子', 'size': '1024x1024'},
                  emptyPromptFallback: '',
                ),
              ),
            ),
          ),
        ),
      ));
      final value =
          tester.widget<RichText>(_findRichTextContaining('Size：1024x1024'));
      expect(value.textScaler.scale(13), 26);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'workflow reserves a canvas and keeps generation parameters collapsed',
        (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(
            body: GenerateImageToolWorkflowCard(
              steps: [
                ToolWorkflowStep(
                  stepId: 'img-1',
                  turnId: 'turn-1',
                  toolName: 'generate_image',
                  title: '生成图片',
                  summary: '准备生成图片',
                  status: ToolWorkflowStepStatus.running,
                  requiresConfirmation: false,
                  details: {
                    'prompt': 'A cinematic whale floating above a neon city',
                    'model': 'gpt-image-2',
                    'provider': 'beehears',
                    'size': '1024x1024',
                    'quality': 'high',
                  },
                ),
              ],
              isExpanded: false,
            ),
          ),
        ),
      );

      expect(find.text('正在绘制'), findsOneWidget);
      final mark = tester.widget<ActionMark>(find.byType(ActionMark));
      expect(mark.glyph, ActionGlyph.imageGeneration);
      expect(mark.running, isTrue);
      expect(find.text('执行中'), findsNothing);
      expect(find.text('生成图片'), findsNothing);
      expect(find.byKey(const ValueKey('image-generation-canvas')),
          findsOneWidget);
      expect(find.textContaining('cinematic whale'), findsNothing);
      expect(find.textContaining('gpt-image-2'), findsNothing);
    });

    testWidgets('workflow card expanded state shows parameter details', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(
            body: GenerateImageToolWorkflowCard(
              steps: [
                ToolWorkflowStep(
                  stepId: 'img-1',
                  turnId: 'turn-1',
                  toolName: 'generate_image',
                  title: '生成图片',
                  summary: '准备生成图片',
                  status: ToolWorkflowStepStatus.completed,
                  requiresConfirmation: false,
                  details: {
                    'prompt': 'A cinematic whale floating above a neon city',
                    'model': 'gpt-image-2',
                    'provider': 'beehears',
                    'size': '1024x1024',
                    'quality': 'high',
                    'background': 'transparent',
                  },
                ),
              ],
              isExpanded: true,
            ),
          ),
        ),
      );

      expect(find.text('Prompt'), findsOneWidget);
      expect(find.text('输入参数'), findsOneWidget);
      expect(_findRichTextContaining('Size：1024x1024'), findsOneWidget);
      expect(_findRichTextContaining('Quality：high'), findsOneWidget);
      expect(_findRichTextContaining('Background：transparent'), findsOneWidget);
    });

    testWidgets('result card toggles parameter details inline', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(
            body: GenerateImageToolResultCard(
              result: ToolResult(
                toolName: 'generate_image',
                status: ToolExecutionStatus.success,
                summary: '已生成图片',
                data: {
                  'prompt': 'A cinematic whale floating above a neon city',
                  'model': 'gpt-image-2',
                  'provider': 'beehears',
                  'size': '1024x1024',
                  'quality': 'high',
                  'generatedImages': [
                    {'fileName': 'generated-image-1.png'},
                  ],
                },
              ),
            ),
          ),
        ),
      );

      expect(find.text('已生成图片'), findsOneWidget);
      expect(find.text('完成'), findsNothing);
      expect(
          tester.widget<Icon>(find.byIcon(LucideIcons.check)).semanticLabel,
          '完成');
      final mark = tester.widget<ActionMark>(find.byType(ActionMark));
      expect(mark.glyph, ActionGlyph.imageGeneration);
      expect(mark.running, isFalse);
      expect(find.textContaining('cinematic whale'), findsNothing);
      expect(find.textContaining('gpt-image-2'), findsNothing);
      expect(
          find.byKey(const ValueKey('image-generation-canvas')), findsNothing);
      await tester.tap(find.byType(GenerateImageToolResultCard));
      await tester.pumpAndSettle();

      expect(find.text('Prompt'), findsOneWidget);
      expect(_findRichTextContaining('Size：1024x1024'), findsOneWidget);
      expect(_findRichTextContaining('Quality：high'), findsOneWidget);
      expect(_findRichTextContaining('Count：1'), findsOneWidget);
      expect(_findRichTextContaining('Model：gpt-image-2 (beehears)'),
          findsOneWidget);
      expect(find.textContaining('cinematic whale'), findsOneWidget);
    });
  });
}

Finder _findRichTextContaining(String text) {
  return find.byWidgetPredicate((widget) {
    if (widget is! RichText) {
      return false;
    }
    return widget.text.toPlainText().contains(text);
  });
}
