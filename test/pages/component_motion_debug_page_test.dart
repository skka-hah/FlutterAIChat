import 'package:ai_chat/pages/component_motion_debug_page.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/widgets/chat_blocks/artifact_preview_surface.dart';
import 'package:ai_chat/widgets/chat_blocks/tool_workflow_card.dart';
import 'package:ai_chat/widgets/chat_blocks/unified_turn_status_bar.dart';
import 'package:ai_chat/widgets/shared/app_carousel.dart';
import 'package:ai_chat/widgets/shared/app_chat_icons.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

void main() {
  testWidgets('component motion debug page shows the initial running previews',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: const ComponentMotionDebugPage(),
      ),
    );

    await tester.pump();

    expect(find.text('组件与动效调试'), findsOneWidget);
    expect(find.text('模型回复状态提示'), findsOneWidget);
    expect(find.text('Tool Workflow 运行卡片'), findsOneWidget);
    expect(find.text('Artifact Preview'), findsOneWidget);
    expect(find.byType(UnifiedTurnStatusBar), findsNWidgets(2));
    expect(find.byType(ToolWorkflowCard), findsOneWidget);
    expect(find.byType(ArtifactPreviewSurface), findsOneWidget);
    expect(
      find.byKey(const Key('artifact-preview-sweep-shell')),
      findsOneWidget,
    );
    expect(find.widgetWithText(ChoiceChip, '等待用户'), findsOneWidget);
  });

  testWidgets('component motion debug page can switch status text length',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: const ComponentMotionDebugPage(),
      ),
    );

    await tester.pump();

    expect(find.text('正在规划下一步'), findsWidgets);

    await tester.tap(find.widgetWithText(ChoiceChip, '长文案'));
    await tester.pump();

    expect(find.textContaining('正在分析工具返回结果并组织最终回复'), findsWidgets);
  });

  testWidgets('component motion debug page can replay artifact runtime loading',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: const ComponentMotionDebugPage(),
      ),
    );

    await tester.pump();

    await tester.ensureVisible(
      find.byKey(const ValueKey('component-motion-artifact-replay')),
    );
    await tester.pump();
    await tester
        .tap(find.byKey(const ValueKey('component-motion-artifact-replay')));
    await tester.pump();

    expect(find.byType(ArtifactPreviewSurface), findsOneWidget);
  });

  testWidgets('component motion debug page previews a quiet user wait',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: const ComponentMotionDebugPage(),
      ),
    );

    await tester.pump();

    await tester.tap(find.widgetWithText(ChoiceChip, '等待用户'));
    await tester.pump();
    expect(find.text('等待确认'), findsNWidgets(2));
    expect(find.text('正在规划下一步'), findsNothing);
    expect(find.byIcon(LucideIcons.circlePause), findsNWidgets(2));
  });

  Future<void> preview(WidgetTester tester, String tab,
      {bool systemReduce = false, AppThemeSpec? spec}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
        theme: AppTheme.fromSpec(spec ?? AppThemeSpec.light()),
        home: MediaQuery(
          data: MediaQueryData.fromView(tester.view)
              .copyWith(disableAnimations: systemReduce),
          child: const ComponentMotionDebugPage(),
        )));
    await tester.tap(find.text(tab));
    await tester.pumpAndSettle();
  }

  for (final spec in AppThemeSpec.builtInThemes()) {
    testWidgets('${spec.id} send and stop stay visible on the sample button',
        (tester) async {
      await preview(tester, '基础组件', spec: spec);
      for (final action in [AppChatIcon.send, AppChatIcon.stop]) {
        final glyph = find.byIcon(action.icon);
        final ink = tester.widget<Icon>(glyph).color ??
            IconTheme.of(tester.element(glyph)).color!;
        final button = find.byKey(const ValueKey('chat-input-send-button'));
        expect(tester.getSize(button).shortestSide, greaterThanOrEqualTo(44));
        final fill = find.descendant(
            of: button, matching: find.byType(AnimatedContainer));
        final surface = (tester.widget<AnimatedContainer>(fill).decoration!
                as BoxDecoration)
            .color!;
        final ratio =
            (ink.computeLuminance() + .05) / (surface.computeLuminance() + .05);
        expect(ratio, greaterThanOrEqualTo(3));
        await tester.tap(glyph);
        await tester.pumpAndSettle();
      }
    });
  }

  testWidgets(
      'failure and stop cancel the timed sample and retry keeps the route',
      (tester) async {
    await preview(tester, '任务交互');
    await tester.tap(find.text('老街寻味'));
    await tester.tap(find.text('生成行程'));
    await tester.pump();
    await tester.tap(find.text('失败'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 3));
    expect(find.text('未完成'), findsOneWidget);
    expect(find.text('周末行程.md'), findsNothing);
    await tester.tap(find.text('重试'));
    await tester.pump();
    await tester.tap(find.text('停止演示'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 3));
    expect(find.text('待你处理'), findsOneWidget);
    await tester.tap(find.text('生成行程'));
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    await tester.tap(find.text('周末行程.md'));
    await tester.pumpAndSettle();
    expect(find.textContaining('河坊街'), findsOneWidget);
  });

  testWidgets(
      'sample handoff keeps choices on collapse and exposes a file only on completion',
      (tester) async {
    await preview(tester, '任务交互');
    expect(find.text('待你处理'), findsOneWidget);
    await tester.tap(find.text('老街寻味'));
    await tester.pumpAndSettle();
    final handle = find.byKey(const ValueKey('motion-task-grip'));
    final start = tester.getCenter(handle);
    final drag = await tester.startGesture(start);
    await drag.moveBy(const Offset(0, 54));
    await tester.pump();
    expect(tester.getCenter(handle).dy, greaterThan(start.dy + 30));
    await drag.up();
    await tester.pumpAndSettle();
    expect(find.text('生成行程'), findsNothing);
    await tester.tap(find.text('继续处理 1 项'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('生成行程'));
    await tester.pump();
    expect(find.text('进行中'), findsOneWidget);
    expect(find.text('周末行程.md'), findsNothing);
    await tester.pump(const Duration(milliseconds: 2400));
    await tester.pumpAndSettle();
    expect(find.text('已完成'), findsOneWidget);
    await tester.tap(find.text('周末行程.md'));
    await tester.pumpAndSettle();
    expect(find.textContaining('河坊街'), findsOneWidget);
    await tester.tap(find.byTooltip('重播当前示例'));
    await tester.pumpAndSettle();
    expect(find.text('待你处理'), findsOneWidget);
    expect(find.text('周末行程.md'), findsNothing);
  });

  testWidgets(
      'sample motion override stays local and cannot undo system reduction',
      (tester) async {
    await preview(tester, '任务交互', systemReduce: true);
    expect(
        tester
            .widget<FilterChip>(find.widgetWithText(FilterChip, '系统已减动'))
            .onSelected,
        isNull);
    await tester.tap(find.text('执行中'));
    await tester.pumpAndSettle();
    expect(find.text('进行中'), findsOneWidget);
    await tester.tap(find.text('待处理'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('收起任务示例'));
    await tester.pump();
    expect(find.text('继续处理 1 项'), findsOneWidget);
  });

  testWidgets(
      'controls sample supports retry, validation and leaving a pending save',
      (tester) async {
    await preview(tester, '基础组件');
    await tester.tap(find.text('减少动态效果'));
    await tester.pumpAndSettle();
    expect(MediaQuery.disableAnimationsOf(tester.element(find.text('目录与反馈'))),
        isTrue);
    await tester.tap(find.text('失败'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('出行资料'), findsOneWidget);
    await tester.tap(find.byTooltip('切换为停止'));
    await tester.pump();
    expect(find.byTooltip('切换为发送'), findsOneWidget);
    final field = find.byKey(const ValueKey('sample-note'));
    await tester.enterText(field, ' ');
    await tester.pumpAndSettle();
    expect(find.text('请输入备注'), findsOneWidget);
    await tester.enterText(field, '测试');
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('保存示例'));
    await tester.tap(find.text('保存示例'));
    await tester.pump();
    expect(tester.widget<TextField>(field).readOnly, isTrue);
    await tester.tap(find.text('任务交互'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 3));
    expect(tester.takeException(), isNull);
    expect(find.text('待你处理'), findsOneWidget);
  });

  testWidgets(
      'suggestions fill only the local note and carousel follows a swipe',
      (tester) async {
    await preview(tester, '基础组件');
    final field = find.byKey(const ValueKey('sample-note'));
    await tester.enterText(field, '/');
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('老街寻味'), findsNothing);
    expect(tester.testTextInput.isVisible, isTrue);
    await tester.enterText(field, '');
    await tester.enterText(field, '/');
    await tester.pumpAndSettle();
    await tester.tap(find.text('老街寻味'));
    await tester.pumpAndSettle();
    final draft = tester.widget<TextField>(field).controller!;
    expect(draft.text, '上午逛河坊街');
    expect(draft.selection.baseOffset, draft.text.length);
    await tester.ensureVisible(find.byType(AppCarousel));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(AppCarousel), const Offset(-240, 0));
    await tester.pumpAndSettle();
    expect(find.text('午后'), findsOneWidget);
    expect(draft.text, '上午逛河坊街');
  });
}
