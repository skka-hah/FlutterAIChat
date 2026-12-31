import 'dart:async';

import 'package:ai_chat/models/artifact/application_display.dart';
import 'package:ai_chat/models/artifact/application_runtime.dart';
import 'package:ai_chat/models/artifact/artifact_turn_projection.dart';
import 'package:ai_chat/models/artifact/artifact_type.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/pages/application_page.dart';
import 'package:ai_chat/pages/artifact_detail_page.dart';
import 'package:ai_chat/providers/conversation_files_provider.dart';
import 'package:ai_chat/services/application/application_lifecycle.dart';
import 'package:ai_chat/services/web_search_images.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:ai_chat/widgets/chat_blocks/artifact_block.dart';
import 'package:ai_chat/widgets/chat_blocks/artifact_preview_surface.dart';
import 'package:ai_chat/widgets/chat_blocks/operation_elapsed.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

import '../../helpers/fake_webview_platform.dart';

void main() {
  setUp(() => WebViewPlatform.instance = FakeWebViewPlatform());

  const title = '从单位圆到正弦曲线，观察角度和高度之间的关系';
  Widget exampleBlock({
    bool streaming = false,
    VoidCallback? onLongPress,
    ArtifactType type = ArtifactType.html,
    String source = '<div>artifact</div>',
    Map<String, String> photoUrls = const {},
  }) {
    return SizedBox(
      width: 300,
      child: ArtifactBlock(
        onLongPressTitle: onLongPress,
        projection: ArtifactTurnProjection(
          artifactId: 'sine',
          turnId: '7_1',
          title: title,
          type: type,
          sourcePath: '/workspaces/.default/artifacts/sine.html',
          source: source,
          photoUrls: photoUrls,
          isRuntimePreview: streaming,
          createdAt: DateTime(2026, 4, 30, 10),
          updatedAt: DateTime.now(),
        ),
      ),
    );
  }

  Widget buildExample({
    bool streaming = false,
    VoidCallback? onLongPress,
    ArtifactType type = ArtifactType.html,
  }) =>
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
            body: exampleBlock(
                streaming: streaming, onLongPress: onLongPress, type: type)),
      );

  testWidgets(
      'a changed photo grant updates an otherwise stable streaming host',
      (tester) async {
    const url = 'https://cdn.example.com/photo.jpg';
    final id = webSearchPhotoId(url);
    final platform = WebViewPlatform.instance as FakeWebViewPlatform;
    Widget scene(Map<String, String> photos) => MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: exampleBlock(
              streaming: true,
              source: '<p>Intro</p><img data-photo-id="$id">',
              photoUrls: photos,
            ),
          ),
        );
    await tester.pumpWidget(scene({id: url}));
    expect(platform.controllers.single.loadedHtmlStrings.single, contains(url));
    await tester.pumpWidget(scene({id: url}));
    expect(platform.controllers, hasLength(1));
    await tester.pumpWidget(scene({}));
    expect(platform.controllers, hasLength(2));
    expect(platform.controllers.last.loadedHtmlStrings.single,
        isNot(contains(url)));
  });

  testWidgets('raw script progress leaves the platform widget cached',
      (tester) async {
    await tester.pumpWidget(buildExample(streaming: true));
    final before = tester
        .widget<ArtifactPreviewSurface>(find.byType(ArtifactPreviewSurface));
    await tester.pumpWidget(buildExample(streaming: true));
    expect(
        tester.widget<ArtifactPreviewSurface>(
            find.byType(ArtifactPreviewSurface)),
        same(before));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'the first paintable HTML mounts immediately and progress '
      'continues until the visual is complete', (tester) async {
    final platform = WebViewPlatform.instance as FakeWebViewPlatform;
    Widget scene(String source, {bool streaming = true}) => MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
              body: exampleBlock(
            streaming: streaming,
            source: source,
          )),
        );
    await tester.pumpWidget(scene('<style>p{margin:0}</style>'));
    expect(platform.controllers, isEmpty);
    expect(find.text('正在生成'), findsOneWidget);
    final timer = tester.element(find.byType(OperationElapsed));

    const first = '<p>First paragraph</p>';
    await tester.pumpWidget(scene(first));
    expect(platform.controllers, hasLength(1));
    expect(find.text('正在生成'), findsOneWidget);
    final controller = platform.controllers.single;
    controller.javaScriptChannels['ArtifactRenderState']!.onMessageReceived(
      const JavaScriptMessage(
          message: '{"event":"dom_commit","sourceLength":22}'),
    );
    await tester.pump();
    expect(find.text('正在生成'), findsNothing);
    expect(tester.element(find.byType(OperationElapsed)), same(timer));
    await tester.pumpWidget(scene('$first<p>More</p>'));
    expect(platform.controllers.single, same(controller));
    await tester.pumpWidget(scene('$first<p>More</p>', streaming: false));
    await tester.pumpAndSettle();
    expect(find.byType(OperationElapsed), findsNothing);
    expect(find.byTooltip('展开可视化'), findsOneWidget);
  });

  testWidgets('a saved application is a single tap target with no inline host',
      (tester) async {
    final platform = WebViewPlatform.instance as FakeWebViewPlatform;
    final projection = ArtifactTurnProjection(
      artifactId: 'notes',
      turnId: '7_1',
      groupId: 7,
      instanceId: '0123456789abcdef0123456789abcdef',
      title: title,
      description: '记录每次观察的角度和相应的高度',
      type: ArtifactType.html,
      sourcePath: '/workspaces/.default/artifacts/notes.html',
      source: null,
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
    );
    var actions = 0;
    for (final theme in [AppTheme.light(), AppTheme.dark()]) {
      await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
          theme: theme,
          home: Scaffold(
            body: MediaQuery(
              data: const MediaQueryData(
                disableAnimations: true,
                textScaler: TextScaler.linear(1.8),
              ),
              child: SizedBox(
                width: 280,
                child: ArtifactBlock(
                  projection: projection,
                  onLongPressTitle: () => actions++,
                ),
              ),
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text(title), findsOneWidget);
      expect(find.text(projection.description!), findsOneWidget);
      expect(find.byTooltip('展开可视化'), findsNothing);
      expect(find.byType(ArtifactPreviewSurface), findsNothing);
      expect(find.byType(ApplicationPage), findsNothing);
      expect(platform.controllers, isEmpty);
    }
    await tester.longPress(find.text(title));
    expect(actions, 1);
    expect(find.byType(ApplicationPage), findsNothing);
    await tester.tap(find.text(projection.description!));
    await tester.pumpAndSettle();
    final page = tester.widget<ApplicationPage>(find.byType(ApplicationPage));
    expect(page.projection, same(projection));
    expect(find.byType(ArtifactDetailPage), findsNothing);
  });

  testWidgets('application history is compact and opens the current target',
      (tester) async {
    final original = ArtifactTurnProjection(
      artifactId: 'notes',
      turnId: '7_1',
      groupId: 7,
      instanceId: '11111111111111111111111111111111',
      title: '笔记',
      type: ArtifactType.html,
      sourcePath: '/workspaces/shared/artifacts/notes.html',
      source: null,
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
    );
    final replacement = ArtifactTurnProjection(
      artifactId: 'notes',
      turnId: '7_3',
      groupId: 7,
      instanceId: '22222222222222222222222222222222',
      title: '新版笔记',
      type: ArtifactType.html,
      sourcePath: '/workspaces/shared/artifacts/new.html',
      source: null,
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
    );
    final old = original.withApplicationEntry(
      turnId: '7_1',
      messageId: 2,
      time: DateTime(2026),
      isUpdate: false,
      state: ApplicationEntryState.replaced,
      replacement: replacement,
    );
    await tester.pumpWidget(ProviderScope(
      child: MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(body: ArtifactBlock(projection: old)),
      ),
    ));
    expect(find.text('已被替代 · 查看新版'), findsOneWidget);
    await tester.tap(find.text('已被替代 · 查看新版'));
    await tester.pumpAndSettle();
    expect(
        tester.widget<ApplicationPage>(find.byType(ApplicationPage)).projection,
        same(replacement));
  });

  testWidgets('checking an application preserves the card and its neighbors',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    const title = '计数器';
    const description = '记录手机上操作次数，关闭应用并重开后继续计数。支持增加、撤销和重置。';
    final saved = ChatMessage(
      id: 2,
      role: MessageRole.assistant,
      text: '',
      timestamp: DateTime(2026),
      contentType: MessageContentType.toolResult,
      payloadJson: const {
        'toolName': 'create_application',
        'status': 'success',
        'data': {
          'artifactId': 'counter',
          'title': title,
          'description': description,
          'type': 'html',
          'instanceId': '11111111111111111111111111111111',
          'sourcePath': '/workspaces/.default/artifacts/counter.html',
        },
      },
    );
    final history = ApplicationLifecycle.resolve([saved], 7);
    final loading = Completer<ApplicationLifecycle>();
    final refresh = Completer<ApplicationLifecycle>();
    var attempts = 0;
    final container = ProviderContainer(overrides: [
      applicationLifecycleProvider(7).overrideWith(
          (_) => ++attempts == 1 ? loading.future : refresh.future),
    ]);
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ArtifactBlock(
                  projection: history.entries[2],
                  verifyApplicationHistory: true),
              const Text('下一行'),
            ],
          ),
        ),
      ),
    ));
    final card = find.byType(ArtifactBlock);
    final material = find.descendant(of: card, matching: find.byType(Material));
    final status = find.semantics.byValue('正在检查应用状态');
    (Rect, Offset, Color?) layout() => (
          tester.getRect(card),
          tester.getTopLeft(find.text('下一行')),
          tester.widget<Material>(material).color,
        );

    final before = layout();
    expect(status, findsOneWidget);
    await tester.tap(find.text(title));
    await tester.pump();
    expect(find.byType(ApplicationPage), findsNothing);

    loading.complete(history);
    await tester.pumpAndSettle();
    final confirmed = layout();
    expect(before, confirmed);
    expect(status, findsNothing);
    expect(find.text(description), findsOneWidget);

    container.invalidate(applicationLifecycleProvider(7));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expect(layout(), confirmed);
    expect(status, findsOneWidget);
    expect(tester.widget<ActionMark>(find.byType(ActionMark)).running, isTrue);
    await tester.tap(find.text(title));
    await tester.pump();
    expect(find.byType(ApplicationPage), findsNothing);

    refresh.complete(history);
    await tester.pumpAndSettle();
    expect(layout(), confirmed);
    expect(status, findsNothing);
    expect(find.byType(ArtifactPreviewSurface), findsNothing);
    await tester.tap(find.text(title));
    await tester.pumpAndSettle();
    expect(find.byType(ApplicationPage), findsOneWidget);
  });

  testWidgets('timeline waits for full application history and retries errors',
      (tester) async {
    ChatMessage create(int id, String name, String instance,
            {String? replaces}) =>
        ChatMessage(
          id: id,
          role: MessageRole.assistant,
          text: '',
          timestamp: DateTime.fromMillisecondsSinceEpoch(id),
          contentType: MessageContentType.toolResult,
          payloadJson: {
            'toolName': 'create_application',
            'status': 'success',
            'data': {
              'artifactId': name,
              'title': name,
              'type': 'html',
              'instanceId': instance,
              'sourcePath': '/workspaces/.default/artifacts/$name.html',
              if (replaces != null) 'replacesInstanceId': replaces,
            },
          },
        );
    const oldId = '11111111111111111111111111111111';
    const newId = '22222222222222222222222222222222';
    final original = create(2, '笔记', oldId);
    final current = create(4, '新版笔记', newId, replaces: oldId);
    final history = ApplicationLifecycle.resolve([original, current], 7);
    final partial = ApplicationLifecycle.resolve([original], 7).entries[2]!;
    expect(partial.applicationState, ApplicationEntryState.current);
    final loading = Completer<ApplicationLifecycle>();
    var attempts = 0;

    await tester.pumpWidget(ProviderScope(
      overrides: [
        applicationLifecycleProvider(7).overrideWith(
            (_) async => ++attempts == 1 ? await loading.future : history),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: ArtifactBlock(
              projection: partial, verifyApplicationHistory: true),
        ),
      ),
    ));
    expect(find.semantics.byValue('正在检查应用状态'), findsOneWidget);
    await tester.tap(find.text('笔记'));
    await tester.pump();
    expect(find.byType(ApplicationPage), findsNothing);
    loading.completeError(StateError('history unavailable'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('无法检查应用状态 · 重试'));
    await tester.pumpAndSettle();
    expect(attempts, 2);
    expect(find.byType(ApplicationPage), findsNothing);
    await tester.tap(find.text('已被替代 · 查看新版'));
    await tester.pumpAndSettle();
    final page = tester.widget<ApplicationPage>(find.byType(ApplicationPage));
    expect(page.projection.instanceId, newId);
  });

  testWidgets('only the final visual can open the detail page', (tester) async {
    await tester.pumpWidget(buildExample(streaming: true));
    expect(find.text('生成中'), findsOneWidget);
    expect(find.byTooltip('展开可视化'), findsNothing);
    final preview = tester.state(find.byType(ArtifactPreviewSurface));

    await tester.pumpWidget(buildExample());
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(tester.state(find.byType(ArtifactPreviewSurface)), same(preview));
    expect(find.text('生成中'), findsNothing);
    expect(find.text(title), findsOneWidget);
    expect(find.byType(Card), findsNothing);
    expect(find.text('展开'), findsNothing);
    expect(tester.getSize(find.byTooltip('展开可视化')).shortestSide,
        greaterThanOrEqualTo(44));
    await tester.tap(find.byTooltip('展开可视化'));
    await tester.pumpAndSettle();
    expect(find.byType(ArtifactDetailPage), findsOneWidget);
    expect(
        tester
            .widget<ArtifactPreviewSurface>(
              find.byType(ArtifactPreviewSurface),
            )
            .enableInternalScroll,
        isTrue);

    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(tester.state(find.byType(ArtifactPreviewSurface)), same(preview));
  });

  testWidgets('message actions stay outside the interactive surface',
      (tester) async {
    var count = 0;
    await tester.pumpWidget(buildExample(onLongPress: () => count++));
    await tester.pumpAndSettle();
    final titleTarget = find
        .ancestor(of: find.text(title), matching: find.byType(GestureDetector))
        .first;
    expect(tester.getSize(titleTarget).height, greaterThanOrEqualTo(44));
    await tester.longPress(find.byType(ArtifactPreviewSurface));
    await tester.pumpAndSettle();
    expect(count, 0);
    expect(find.byType(ArtifactDetailPage), findsNothing);
    await tester.longPress(find.text(title));
    expect(count, 1);
  });

  testWidgets('mounts at phone width and promotes the same preloaded WebView',
      (tester) async {
    final platform = WebViewPlatform.instance as FakeWebViewPlatform;
    platform.autoCompletePageLoads = false;
    Widget scene(bool streaming) => MediaQuery(
          data: const MediaQueryData(
            gestureSettings: DeviceGestureSettings(touchSlop: 8),
          ),
          child: buildExample(streaming: streaming, type: ArtifactType.svg),
        );
    await tester.pumpWidget(scene(true));
    final views = find.byType(WebViewWidget);
    expect(views, findsOneWidget);
    expect(tester.getSize(views).width, 300);
    final view = tester.widget<WebViewWidget>(views);
    final recognizers = view.platform.params.gestureRecognizers
        .map((factory) => factory.constructor())
        .toList();
    expect(
        recognizers.whereType<HorizontalDragGestureRecognizer>(), hasLength(1));
    expect(recognizers.whereType<LongPressGestureRecognizer>(), hasLength(1));
    expect(recognizers.whereType<VerticalDragGestureRecognizer>(), isEmpty);
    for (final recognizer in recognizers) {
      expect(recognizer.gestureSettings?.touchSlop, 8);
      recognizer.dispose();
    }
    platform.controllers.single.firePageFinished();
    await tester.pump();
    await tester.pumpWidget(scene(false));
    expect(views, findsNWidgets(2));
    final preloaded = tester.element(views.last);
    platform.controllers.last.firePageFinished();
    await tester.pump();
    expect(views, findsOneWidget);
    expect(tester.element(views), same(preloaded));
    expect(platform.controllers, hasLength(2));
  });

  testWidgets(
      'Android inline content keeps native composition across growth '
      'and takeover, while the detail view retains its own scrolling',
      (tester) async {
    final platform = WebViewPlatform.instance as FakeWebViewPlatform;
    final view = find.byType(WebViewWidget);
    void expectInline() {
      final params = tester.widget<WebViewWidget>(view).platform.params;
      expect(params, isA<AndroidWebViewWidgetCreationParams>());
      expect(
          (params as AndroidWebViewWidgetCreationParams)
              .displayWithHybridComposition,
          isTrue);
      expect(params.gestureRecognizers.map((factory) => factory.type),
          isNot(contains(VerticalDragGestureRecognizer)));
    }

    Widget scene(bool streaming) => MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: ListView(children: [exampleBlock(streaming: streaming)]),
          ),
        );
    await tester.pumpWidget(scene(true));
    await tester.pump(const Duration(milliseconds: 300));
    expectInline();
    final mounted = tester.element(view);
    final controller = platform.controllers.single;
    for (final height in [520, 1170, 3024]) {
      controller.javaScriptChannels['ArtifactHeight']!.onMessageReceived(
        JavaScriptMessage(message: '$height'),
      );
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pump();
      expect(tester.getSize(view).height, height.toDouble());
      expect(tester.element(view), same(mounted));
      expectInline();
    }
    await tester.pumpWidget(scene(false));
    await tester.pumpAndSettle();
    expect(tester.element(view), same(mounted));
    expectInline();
    await tester.tap(find.byTooltip('展开可视化'));
    await tester.pumpAndSettle();
    final detail = tester.widget<WebViewWidget>(view);
    expect(detail.platform.params,
        isNot(isA<AndroidWebViewWidgetCreationParams>()));
    expect(detail.platform.params.gestureRecognizers, isEmpty);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('empty HTML waits through a drag and mounts the final page once',
      (tester) async {
    final platform = WebViewPlatform.instance as FakeWebViewPlatform;
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    Widget scene(bool streaming) => MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: ListView(
              controller: scroll,
              children: [
                const SizedBox(height: 100),
                exampleBlock(
                  streaming: streaming,
                  source: streaming ? '' : '<div>artifact</div>',
                ),
                const SizedBox(height: 600),
              ],
            ),
          ),
        );
    await tester.pumpWidget(scene(true));
    final placeholder =
        find.byKey(const Key('artifact-interactive-placeholder'));
    final originalHeight = tester.getSize(placeholder).height;
    final drag = await tester.startGesture(tester.getCenter(placeholder));
    await drag.moveBy(const Offset(0, -90));
    await tester.pump();
    await drag.moveBy(const Offset(0, -40));
    await tester.pumpWidget(scene(false));
    expect(scroll.offset, greaterThan(0));
    expect(tester.getSize(placeholder).height, originalHeight);
    expect(platform.controllers, isEmpty);
    await drag.up();
    await tester.pumpAndSettle();
    expect(platform.controllers, hasLength(1));
    expect(find.byType(WebViewWidget), findsOneWidget);
    expect(placeholder, findsNothing);
  });

  testWidgets('large text preserves a readable streaming title and action',
      (tester) async {
    Widget scene(bool streaming) => MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: MediaQuery(
              data: const MediaQueryData(textScaler: TextScaler.linear(2)),
              child: SingleChildScrollView(
                child: SizedBox(
                    width: 264, child: exampleBlock(streaming: streaming)),
              ),
            ),
          ),
        );
    await tester.pumpWidget(scene(true));
    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.text(title)).width, greaterThan(120));
    await tester.pumpWidget(scene(false));
    expect(tester.takeException(), isNull);
    final expand = find.byTooltip('展开可视化');
    expect(tester.getSize(expand).shortestSide, greaterThanOrEqualTo(44));
  });

  testWidgets('HTML keeps the painted preview until a drag ends',
      (tester) async {
    final platform = WebViewPlatform.instance as FakeWebViewPlatform;
    Widget scene(bool streaming) => MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: ListView(children: [
              exampleBlock(streaming: streaming),
              const SizedBox(height: 900),
            ]),
          ),
        );
    await tester.pumpWidget(scene(true));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final preview = platform.controllers.single;
    expect(preview.loadedHtmlStrings.single,
        contains('<script>window.__applyArtifactPayload__("'));
    expect(preview.loadedHtmlStrings.single,
        isNot(contains('<div>artifact</div>')));
    final drag = await tester.startGesture(const Offset(100, 210));
    await drag.moveBy(const Offset(0, -80));
    await tester.pump();
    await tester.pumpWidget(scene(false));
    expect(platform.controllers.single, same(preview));
    await drag.up();
    await tester.pumpAndSettle();
    expect(platform.controllers.single, same(preview));
    expect(preview.loadedHtmlStrings, hasLength(2));
    expect(preview.loadedHtmlStrings.last, contains('<div>artifact</div>'));
    expect(find.byType(WebViewWidget), findsOneWidget);
  });

  testWidgets(
      'application card shows restrained runtime and display badges without overflow',
      (tester) async {
    Widget cardFor({
      required ApplicationRuntime runtime,
      required ApplicationDisplayMode displayMode,
      required ThemeData theme,
    }) =>
        ProviderScope(
          child: MaterialApp(
            theme: theme,
            home: Scaffold(
              body: MediaQuery(
                data: const MediaQueryData(
                  disableAnimations: true,
                  textScaler: TextScaler.linear(2),
                ),
                child: SizedBox(
                  width: 280,
                  child: ArtifactBlock(
                    projection: ArtifactTurnProjection(
                      artifactId: 'game',
                      turnId: '7_1',
                      groupId: 7,
                      instanceId: '0123456789abcdef0123456789abcdef',
                      applicationRuntime: runtime,
                      applicationDisplayMode: displayMode,
                      title: '星际轨道模拟器',
                      description: '拖拽视角观察行星运动',
                      type: ArtifactType.html,
                      sourcePath: '/workspaces/.default/artifacts/game.jsx',
                      source: null,
                      createdAt: DateTime(2026),
                      updatedAt: DateTime(2026),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

    for (final theme in [AppTheme.light(), AppTheme.dark()]) {
      await tester.pumpWidget(cardFor(
        runtime: ApplicationRuntime.reactThree180,
        displayMode: ApplicationDisplayMode.immersive,
        theme: theme,
      ));
      await tester.pumpAndSettle();
      expect(find.byIcon(LucideIcons.box), findsOneWidget);
      expect(find.text('3D'), findsOneWidget);
      expect(find.text('React'), findsOneWidget);
      expect(find.text('沉浸'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }

    await tester.pumpWidget(cardFor(
      runtime: ApplicationRuntime.html,
      displayMode: ApplicationDisplayMode.immersive,
      theme: AppTheme.light(),
    ));
    await tester.pumpAndSettle();
    expect(find.byIcon(LucideIcons.circlePlay), findsOneWidget);
    expect(find.text('沉浸'), findsOneWidget);
    expect(find.text('3D'), findsNothing);
    expect(find.text('React'), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(cardFor(
      runtime: ApplicationRuntime.html,
      displayMode: ApplicationDisplayMode.utility,
      theme: AppTheme.light(),
    ));
    await tester.pumpAndSettle();
    expect(find.byIcon(LucideIcons.layoutGrid), findsOneWidget);
    expect(find.text('3D'), findsNothing);
    expect(find.text('React'), findsNothing);
    expect(find.text('沉浸'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
