import 'package:ai_chat/models/chat/tool_phase_visibility.dart';
import 'package:ai_chat/models/chat/tool_presentation_event.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:ai_chat/widgets/tool_renderers/compact_tool_row_renderer.dart';
import 'package:ai_chat/widgets/tool_renderers/create_artifact_guideline_tool_renderer.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('CreateArtifactGuidelineToolUiRenderer', () {
    test('hides non-result phases and keeps result phase visible', () {
      const renderer = CreateArtifactGuidelineToolUiRenderer();

      expect(
        renderer.visibilityForPhase(
          'create_visualization__guideline',
          ToolPresentationEventPhase.proposed,
        ),
        ToolPhaseVisibility.hidden,
      );
      expect(
        renderer.visibilityForPhase(
          'create_visualization__guideline',
          ToolPresentationEventPhase.running,
        ),
        ToolPhaseVisibility.hidden,
      );
      expect(
        renderer.visibilityForPhase(
          'create_visualization__guideline',
          ToolPresentationEventPhase.result,
        ),
        ToolPhaseVisibility.visible,
      );
    });

    testWidgets('application guidance uses its own concise label',
        (tester) async {
      const renderer = CreateArtifactGuidelineToolUiRenderer.application();
      const name = 'create_application__guideline';
      expect(renderer.supportsResult(name), isTrue);
      expect(
          renderer.supportsResult('create_visualization__guideline'), isFalse);
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.dark(),
        home: Scaffold(
            body: Builder(
                builder: (context) => renderer.buildResult(
                      context,
                      result: const ToolResult(
                        toolName: name,
                        status: ToolExecutionStatus.success,
                        summary: 'SDK internals',
                      ),
                      sourceMessage: null,
                    )!)),
      ));
      expect(find.text('已加载应用规范'), findsOneWidget);
      expect(find.text('SDK internals'), findsNothing);
      expect(tester.widget<ActionMark>(find.byType(ActionMark)).glyph,
          ActionGlyph.artifactGuide);
    });

    testWidgets('does not claim the guideline loaded after a failure',
        (tester) async {
      const renderer = CreateArtifactGuidelineToolUiRenderer();
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
            body: Builder(
                builder: (context) => renderer.buildResult(
                      context,
                      result: const ToolResult(
                        toolName: 'create_visualization__guideline',
                        status: ToolExecutionStatus.failure,
                      ),
                      sourceMessage: null,
                    )!)),
      ));
      expect(find.text('已加载可视化规范'), findsNothing);
      expect(find.text('失败'), findsOneWidget);
    });

    testWidgets('renders a compact guideline hint for successful result',
        (tester) async {
      const renderer = CreateArtifactGuidelineToolUiRenderer();

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: Builder(
              builder: (context) =>
                  renderer.buildResult(
                    context,
                    result: const ToolResult(
                      toolName: 'create_visualization__guideline',
                      status: ToolExecutionStatus.success,
                      summary: '已返回 artifact guideline',
                    ),
                    sourceMessage: null,
                  ) ??
                  const SizedBox.shrink(),
            ),
          ),
        ),
      );

      expect(find.byType(CompactToolRow), findsOneWidget);
      final mark = tester.widget<ActionMark>(find.byType(ActionMark));
      expect(mark.glyph, ActionGlyph.artifactGuide);
      expect(mark.running, isFalse);
      expect(find.text('已加载可视化规范'), findsOneWidget);
      expect(find.text('完成'), findsOneWidget);
    });
  });
}
