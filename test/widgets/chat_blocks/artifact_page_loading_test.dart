import 'dart:typed_data';

import 'package:ai_chat/models/artifact/application_authoring_progress.dart';
import 'package:ai_chat/models/artifact/application_display.dart';
import 'package:ai_chat/models/artifact/application_runtime.dart';
import 'package:ai_chat/models/chat/chat_timeline_projection.dart';
import 'package:ai_chat/models/chat/runtime_streaming_preview_state.dart';
import 'package:ai_chat/models/llm/streaming_message_event.dart';
import 'package:ai_chat/providers/chat_send_state_providers.dart';
import 'package:ai_chat/services/active_turn_status_resolver.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/chat_blocks/artifact_authoring_loading.dart';
import 'package:ai_chat/widgets/chat_blocks/artifact_page_loading.dart';
import 'package:ai_chat/widgets/chat_blocks/unified_turn_status_bar.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const illustration = ValueKey('loading-art');

  tearDown(() {
    ArtifactAuthoringLoading.debugResetSpriteCache();
  });

  Widget scene({
    required ThemeData theme,
    bool generating = true,
    bool reduce = false,
    double height = 440,
    double scale = 1,
    DateTime? progress,
    bool visible = true,
  }) =>
      MaterialApp(
        theme: theme,
        home: MediaQuery(
          data: MediaQueryData(
            disableAnimations: reduce,
            textScaler: TextScaler.linear(scale),
          ),
          child: Scaffold(
            body: SizedBox(
              width: 280,
              child: RepaintBoundary(
                key: illustration,
                child: TickerMode(
                    enabled: visible,
                    child: ArtifactPageLoading(
                      generating: generating,
                      height: height,
                      lastProgressAt: progress,
                    )),
              ),
            ),
          ),
        ),
      );

  Future<Uint8List> capture(WidgetTester tester) async {
    final box =
        tester.renderObject<RenderRepaintBoundary>(find.byKey(illustration));
    final bytes = await tester.runAsync(() async {
      final image = await box.toImage();
      final result = await image.toByteData();
      image.dispose();
      return result!.buffer.asUint8List();
    });
    return bytes!;
  }

  for (final dark in [false, true]) {
    testWidgets(
        'loading continues through pauses and respects reduced motion '
        '(dark=$dark)', (tester) async {
      final theme = dark ? AppTheme.dark() : AppTheme.light();
      await tester.pumpWidget(scene(theme: theme));
      expect(find.text('正在生成'), findsOneWidget);
      final size = tester.getSize(find.byKey(illustration));
      // The entrance is long over. No new HTML is arriving.
      await tester.pump(const Duration(seconds: 9));
      final first = await capture(tester);
      await tester.pump(const Duration(milliseconds: 430));
      expect(await capture(tester), isNot(orderedEquals(first)));
      expect(tester.getSize(find.byKey(illustration)), size);
      await tester.pumpWidget(scene(theme: theme, reduce: true));
      await tester.pumpAndSettle();
      final still = await capture(tester);
      await tester.pump(const Duration(milliseconds: 430));
      expect(await capture(tester), orderedEquals(still));
      expect(tester.binding.transientCallbackCount, 0);
      expect(find.textContaining('预览就绪'), findsOneWidget);

      await tester.pumpWidget(scene(theme: theme, generating: false));
      expect(find.text('正在打开页面'), findsOneWidget);
      expect(find.textContaining('预览就绪'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.binding.transientCallbackCount, 0);
    });
  }

  testWidgets('stalled authoring freezes strokes and resumes on real progress',
      (tester) async {
    await tester.pumpWidget(scene(
        theme: AppTheme.light(),
        progress: DateTime.now().subtract(const Duration(seconds: 21))));
    expect(find.text('等待新内容'), findsOneWidget);
    final first = await capture(tester);
    await tester.pump(const Duration(milliseconds: 430));
    expect(await capture(tester), orderedEquals(first));
    await tester
        .pumpWidget(scene(theme: AppTheme.light(), progress: DateTime.now()));
    expect(find.text('正在生成'), findsOneWidget);
    final resumed = await capture(tester);
    await tester.pump(const Duration(milliseconds: 430));
    expect(await capture(tester), isNot(orderedEquals(resumed)));
    await tester.pumpWidget(scene(
        theme: AppTheme.light(), progress: DateTime.now(), visible: false));
    final offscreen = await capture(tester);
    await tester.pump(const Duration(milliseconds: 430));
    expect(await capture(tester), orderedEquals(offscreen));
    expect(tester.binding.transientCallbackCount, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('cached authoring stops when scrolled outside the viewport',
      (tester) async {
    final scroll = ScrollController();
    await tester.pumpWidget(MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
            body: SizedBox(
                height: 220,
                child:
                    ListView(controller: scroll, cacheExtent: 2000, children: [
                  ArtifactPageLoading(
                      height: 196,
                      generating: true,
                      lastProgressAt: DateTime.now()),
                  const SizedBox(height: 1200)
                ])))));
    await tester.pump();
    expect(tester.binding.transientCallbackCount, greaterThan(0));
    scroll.jumpTo(450);
    await tester.pump();
    await tester.pump();
    expect(
        find.byType(ArtifactPageLoading, skipOffstage: false), findsOneWidget);
    expect(tester.binding.transientCallbackCount, 0);
    scroll.jumpTo(0);
    await tester.pump();
    await tester.pump();
    expect(tester.binding.transientCallbackCount, greaterThan(0));
    await tester.pumpWidget(const SizedBox.shrink());
    scroll.dispose();
  });

  testWidgets('compact restored page leaves room for enlarged type',
      (tester) async {
    await tester
        .pumpWidget(scene(theme: AppTheme.light(), height: 180, scale: 2));
    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.byKey(illustration)).height, 180);
  });

  testWidgets(
      'pre-baked frosted-code sprite is baked once per theme and reused '
      'across animation frames', (tester) async {
    ArtifactAuthoringLoading.debugResetSpriteCache();
    expect(ArtifactAuthoringLoading.debugSpriteBakeCount, 0);

    await tester.pumpWidget(scene(theme: AppTheme.light()));
    expect(ArtifactAuthoringLoading.debugSpriteBakeCount, 1);

    // Advance across multiple animation frames — sprite must be reused with
    // zero additional bakes.
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
    expect(ArtifactAuthoringLoading.debugSpriteBakeCount, 1);

    // Switching to dark theme bakes a new dark palette sprite once even across
    // AnimatedTheme transition frames.
    await tester.pumpWidget(scene(theme: AppTheme.dark()));
    await tester.pump(const Duration(milliseconds: 60));
    await tester.pump(const Duration(milliseconds: 60));
    await tester.pump(const Duration(milliseconds: 120));
    expect(ArtifactAuthoringLoading.debugSpriteBakeCount, 2);

    // Switching back to light theme hits the bounded LRU cache.
    await tester.pumpWidget(scene(theme: AppTheme.light()));
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pump(const Duration(milliseconds: 120));
    expect(ArtifactAuthoringLoading.debugSpriteBakeCount, 2);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'application authoring progress renders title, mode badge, modules, '
      'size and background hint cleanly at 280px and 2x textScale',
      (tester) async {
    final now = DateTime.now();
    const progress = ApplicationAuthoringProgress(
      title: '星际方块',
      description: '霓虹 3D 物理积木沙盒',
      runtime: ApplicationRuntime.reactThree180,
      displayMode: ApplicationDisplayMode.immersive,
      orientation: ApplicationOrientation.landscape,
      modules: [
        ApplicationAuthoringModuleProgress(
          name: 'engine/scene.js',
          receivedCharacters: 3200,
          completed: true,
        ),
        ApplicationAuthoringModuleProgress(
          name: 'components/Hud.jsx',
          receivedCharacters: 4301,
          completed: false,
        ),
      ],
      isWritingSource: false,
      totalCharacters: 14541,
    );

    Widget buildAppLoading({
      required DateTime startedAt,
      required DateTime lastProgressAt,
      double scale = 2.0,
      ApplicationAuthoringProgress appProgress = progress,
    }) =>
        MaterialApp(
          theme: AppTheme.light(),
          home: MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(scale)),
            child: Scaffold(
              body: SingleChildScrollView(
                child: SizedBox(
                  width: 280,
                  child: ArtifactAuthoringLoading(
                    application: true,
                    startedAt: startedAt,
                    lastProgressAt: lastProgressAt,
                    applicationProgress: appProgress,
                  ),
                ),
              ),
            ),
          ),
        );

    final semantics = tester.ensureSemantics();
    // >= 10s elapsed triggers the calm background-switch reassurance hint.
    await tester.pumpWidget(buildAppLoading(
      startedAt: now.subtract(const Duration(seconds: 12)),
      lastProgressAt: now,
    ));

    expect(tester.takeException(), isNull);
    expect(find.text('正在构建 · 星际方块'), findsOneWidget);
    expect(find.bySemanticsLabel('正在构建 · 星际方块'), findsOneWidget);
    expect(find.text('3D · React · 沉浸'), findsOneWidget);
    expect(find.text('霓虹 3D 物理积木沙盒'), findsOneWidget);
    expect(find.text('engine/scene.js'), findsOneWidget);
    expect(find.text('components/Hud.jsx · 4.2 KB'), findsOneWidget);
    expect(
      find.text('已生成 14.2 KB · 可先切换其他对话，完成后会提醒你'),
      findsOneWidget,
    );

    // When elapsed < 10s and entry source is streaming with >5 modules,
    // verify overflow count pill (+N) and entry source chip without overflow.
    final manyModulesProgress = ApplicationAuthoringProgress(
      title: '星际方块',
      runtime: ApplicationRuntime.reactThree180,
      displayMode: ApplicationDisplayMode.immersive,
      modules: [
        for (var i = 1; i <= 6; i++)
          ApplicationAuthoringModuleProgress(
            name: 'modules/part_$i.js',
            receivedCharacters: 1200,
            completed: true,
          ),
      ],
      isWritingSource: true,
      sourceCompleted: false,
      sourceCharacters: 2048,
      totalCharacters: 9216,
    );
    await tester.pumpWidget(buildAppLoading(
      startedAt: now.subtract(const Duration(seconds: 4)),
      lastProgressAt: now,
      appProgress: manyModulesProgress,
    ));

    expect(tester.takeException(), isNull);
    expect(find.text('+3'), findsOneWidget);
    expect(find.text('入口代码 · 2.0 KB'), findsOneWidget);
    expect(find.text('已生成 9.0 KB · 完成后可打开使用'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.binding.transientCallbackCount, 0);
    semantics.dispose();
  });

  testWidgets(
      'ActiveTurnStatusResolver feeds incremental applicationProgress into '
      'UnifiedTurnStatusBar', (tester) async {
    const resolver = ActiveTurnStatusResolver();
    final start = DateTime.now().subtract(const Duration(seconds: 3));
    final update = DateTime.now();
    const rawArgs =
        '{"id":"demo","title":"霓虹赛车","runtime":"react-three",'
        '"display":"immersive","files":{"engine/track.js":"const a=1;"},'
        '"source":"export default function App()';

    final status = resolver.resolve(
      projection: ChatTimelineProjection(
        runtimePreviewState: RuntimeStreamingPreviewState(messages: [
          RuntimeStreamingPreviewMessage(
            messageId: 'm1',
            createdAt: start,
            updatedAt: update,
            isCompleted: false,
            blocks: [
              RuntimeStreamingPreviewBlock(
                contentBlockId: 'app-call-1',
                blockType: StreamingContentBlockType.toolUse,
                toolName: 'create_application',
                toolUseId: 'call-1',
                text: rawArgs,
                createdAt: start,
                updatedAt: update,
                isCompleted: false,
              ),
            ],
          ),
        ]),
      ),
      sendState: const ChatSendState(
        phase: ChatSendPhase.streamingResponse,
        isGenerating: true,
      ),
    )!;

    expect(status.text, '正在创建应用');
    expect(status.applicationProgress, isNotNull);
    expect(status.applicationProgress!.title, '霓虹赛车');
    expect(status.applicationProgress!.modeBadge, '3D · React · 沉浸');
    expect(status.applicationProgress!.modules.single.name, 'engine/track.js');
    expect(status.applicationProgress!.modules.single.completed, isTrue);
    expect(status.applicationProgress!.isWritingSource, isTrue);

    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: SizedBox(
          width: 320,
          child: UnifiedTurnStatusBar(status: status),
        ),
      ),
    ));

    expect(tester.takeException(), isNull);
    expect(find.byType(ArtifactAuthoringLoading), findsOneWidget);
    expect(find.text('正在构建 · 霓虹赛车'), findsOneWidget);
    expect(find.text('3D · React · 沉浸'), findsOneWidget);
    expect(find.text('engine/track.js'), findsOneWidget);
    expect(find.textContaining('入口代码'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.binding.transientCallbackCount, 0);
  });
}
