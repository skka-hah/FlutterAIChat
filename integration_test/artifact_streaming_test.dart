import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ai_chat/models/chat/active_turn_status_presentation.dart';
import 'package:ai_chat/models/chat/assistant_turn_block.dart';
import 'package:ai_chat/services/chat_block_builder.dart';
import 'package:ai_chat/widgets/chat_timeline/chat_timeline_item.dart';
import 'package:ai_chat/widgets/chat_timeline/chat_timeline_row.dart';

import 'package:ai_chat/models/artifact/artifact_turn_projection.dart';
import 'package:ai_chat/models/artifact/artifact_type.dart';
import 'package:ai_chat/services/web_search_images.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/chat_blocks/artifact_block.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';
import 'package:ai_chat/widgets/chat_blocks/artifact_preview_surface.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

// The initial curve can paint as soon as it is complete.
const _curve = '''
<section class="viz">
  <svg width="300" height="120" viewBox="0 0 300 120">
    <path id="curve" d="M24 45 Q150 15 276 45" stroke="currentColor" fill="none"/>''';

// Stop inside the next shape. The preceding group can already be painted.
const _firstLayer = '''$_curve
    <g id="track">
      <rect x="24" y="48" width="252" height="8" rx="4" fill="#66918d"/>
      <text x="24" y="92" fill="currentColor">起点</text>
    </g>
    <g id="satellite"><circle cx="2" cy="20" r="12"/></g>
    <g><circle id="marker" cx="36" cy="52" r="''';

// This prefix ends at a valid JS statement, so accidental execution is visible.
const _partialScript = '''${_firstLayer}12" fill="#194b83"/></g>
  </svg>
  <button id="advance">向前移动</button>
</section>
<script>
  window.starts = (window.starts || 0) + 1;
''';

const _complete = '''$_partialScript
  document.getElementById('satellite').setAttribute('transform', 'translate(200 80)');
  document.getElementById('advance').addEventListener('click', () => {
    const marker = document.getElementById('marker');
    marker.setAttribute('cx', Number(marker.getAttribute('cx')) + 24);
  });
</script>''';

void main() {
  // Device recordings must render scheduled animation frames between pumps.
  // The default test policy otherwise freezes the UI during long waits.
  IntegrationTestWidgetsFlutterBinding.ensureInitialized().framePolicy =
      LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets(
      'generation feedback stays visible through stall and final WebView',
      (tester) async {
    final started = DateTime.now();
    Future<void> show(String phase, int count, DateTime progress,
        {bool complete = false}) async {
      await tester.pumpWidget(ProviderScope(
          child: MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          appBar: AppBar(title: const Text('轨道演示')),
          body: Padding(
            padding: const EdgeInsets.all(20),
            child: ListView(children: [
              const Align(
                  alignment: Alignment.centerRight,
                  child: Text('做一个可以移动小球的轨道演示')),
              const SizedBox(height: 24),
              const Text('我来制作一个交互图解。'),
              const SizedBox(height: 12),
              ChatTimelineRow(
                currentGroupId: 1,
                blockBuilder: ChatBlockBuilder(),
                onLongPressMessage: (_, __) {},
                item: ChatTimelineItem(
                  stableKey: 'progress-probe',
                  type: ChatTimelineItemType.assistantBlock,
                  activeStatus: complete
                      ? null
                      : ActiveTurnStatusPresentation(
                          phase: ActiveTurnStatusPhase.streamingResponse,
                          text: '正在创建图解',
                          turnId: 'progress-probe',
                          toolName: 'create_visualization',
                          sourceKind: ActiveTurnStatusSourceKind.runtimePreview,
                          allowFloating: true,
                          lastProgressAt: progress,
                          startedAt: started,
                          receivedCharacters: count,
                        ),
                  block: AssistantTurnBlock(
                    id: 'progress-probe',
                    turnId: 'progress-probe',
                    type: AssistantTurnBlockType.artifact,
                    sequence: 1,
                    createdAt: started,
                    updatedAt: progress,
                    artifactProjection: ArtifactTurnProjection(
                      artifactId: 'progress-probe',
                      turnId: 'progress-probe',
                      title: '轨道演示',
                      type: ArtifactType.html,
                      isRuntimePreview: !complete,
                      sourcePath: 'runtime://progress-probe',
                      source: complete ? _complete : '<script>unfinished',
                      createdAt: started,
                      updatedAt: progress,
                    ),
                  ),
                ),
              ),
            ]),
          ),
        ),
      )));
      await tester.pump(const Duration(seconds: 1));
      // Host capture uses these markers to screenshot the actual native view.
      debugPrint('GENERATION_SCREEN:$phase');
      await tester.pump(const Duration(seconds: 4));
    }

    final firstProgress = DateTime.now();
    await show('growing', 1600, firstProgress);
    expect(find.text('正在编写图解'), findsOneWidget);
    await tester.pump(const Duration(seconds: 21));
    expect(find.textContaining('暂未收到新内容'), findsOneWidget);
    await show('stalled', 1600, firstProgress);
    expect(find.textContaining('暂未收到新内容'), findsOneWidget);
    await show('resumed', 3200, DateTime.now());
    expect(find.text('正在编写图解'), findsOneWidget);
    expect(find.textContaining('暂未收到新内容'), findsNothing);
    await show('complete', 3200, DateTime.now(), complete: true);
    expect(find.text('正在编写图解'), findsNothing);
    final view = find.byType(WebViewWidget);
    expect(view, findsOneWidget);
    final controller =
        tester.widget<WebViewWidget>(view).platform.params.controller;
    expect(await controller.runJavaScriptReturningResult('window.starts === 1'),
        true);
    await controller
        .runJavaScript("document.getElementById('advance').click()");
    expect(
        await controller.runJavaScriptReturningResult(
            "document.getElementById('marker').getAttribute('cx') === '60'"),
        true);
    debugPrint('GENERATION_SCREEN:interactive');
    await tester.pump(const Duration(seconds: 4));
  }, skip: !Platform.isAndroid);

  testWidgets('HTML draws complete SVG layers before the script can run',
      (tester) async {
    final created = DateTime.now();
    ArtifactTurnProjection snapshot(String source, {bool runtime = true}) =>
        ArtifactTurnProjection(
          artifactId: 'track',
          turnId: '1_1',
          providerCallId: 'call_track',
          title: '沿轨道移动',
          type: ArtifactType.html,
          isRuntimePreview: runtime,
          sourcePath: runtime
              ? 'runtime://create_visualization/call_track'
              : '/workspaces/.default/artifacts/track.html',
          source: source,
          createdAt: created,
          updatedAt: DateTime.now(),
        );

    final projection = ValueNotifier(snapshot(''));
    final scroll = ScrollController();
    addTearDown(projection.dispose);
    addTearDown(scroll.dispose);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: ListView(controller: scroll, children: [
          Center(
            child: SizedBox(
              width: 300,
              child: ValueListenableBuilder<ArtifactTurnProjection>(
                valueListenable: projection,
                builder: (_, value, __) => ArtifactBlock(projection: value),
              ),
            ),
          ),
          const SizedBox(height: 900),
        ]),
      ),
    ));
    // A directly launched debug test can run before Android sends the
    // first nonzero window metrics. The lazy list has no rows until then.
    for (var i = 0;
        i < 60 && find.byType(ArtifactBlock).evaluate().isEmpty;
        i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
    expect(find.text('生成中'), findsOneWidget);
    final views = find.byType(WebViewWidget);
    Future<PlatformWebViewController> waitFor(
      String condition,
      String phase,
    ) async {
      for (var i = 0; i < 100; i++) {
        await tester.pump(const Duration(milliseconds: 80));
        if (views.evaluate().length != 1 ||
            find
                .byKey(const Key('artifact-interactive-placeholder'))
                .evaluate()
                .isNotEmpty ||
            find
                .byKey(const Key('artifact-preview-sweep-shell'))
                .evaluate()
                .isNotEmpty) {
          continue;
        }
        final controller =
            tester.widget<WebViewWidget>(views).platform.params.controller;
        if (await controller.runJavaScriptReturningResult(condition) == true) {
          return controller;
        }
      }
      fail(
          'Timed out waiting for $phase. Mounted WebViews: ${views.evaluate().length}');
    }

    projection.value = snapshot(_firstLayer.split('<text').first);
    final first = await waitFor('''
      (() => {
        const curve = document.getElementById('curve');
        if (!curve || curve.getBoundingClientRect().width < 200 ||
            document.getElementById('track')) return false;
        window.firstCurve = curve;
        return true;
      })()
    ''', 'a standalone path before the first group closes');

    projection.value = snapshot(_firstLayer);
    final preview = await waitFor('''
      (() => {
        const track = document.querySelector('svg > g#track');
        const bar = track?.querySelector('rect');
        const satellite = document.getElementById('satellite');
        if (!bar || document.getElementById('marker') ||
            !satellite || getComputedStyle(satellite).visibility !== 'visible' ||
            window.firstCurve !== document.getElementById('curve')) return false;
        const bounds = bar.getBoundingClientRect();
        if (bounds.width < 100 || bounds.height < 2 ||
            bounds.top < 0 || bounds.bottom > innerHeight ||
            getComputedStyle(bar).visibility !== 'visible') return false;
        window.firstLayer = track;
        return true;
      })()
    ''', 'a visible track before </svg>');
    expect(preview, same(first));
    expect(find.text('生成中'), findsOneWidget);
    await tester.dragFrom(
        tester.getTopLeft(views) + const Offset(100, 80), const Offset(0, -60));
    await tester.pump();
    expect(scroll.offset, greaterThan(0));
    scroll.jumpTo(0);

    projection.value = snapshot(_partialScript);
    final second = await waitFor(
      "!!document.querySelector('#marker') && !!document.querySelector('#advance')",
      'the second layer and button',
    );
    expect(second, same(preview));
    const inert = '''
      window.firstLayer === document.getElementById('track') &&
      window.starts === undefined &&
      !document.querySelector('#artifact-root script')
    ''';
    expect(await preview.runJavaScriptReturningResult(inert), true);

    projection.value = snapshot(_complete);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(tester.widget<WebViewWidget>(views).platform.params.controller,
        same(preview));
    expect(await preview.runJavaScriptReturningResult(inert), true);
    expect(find.byTooltip('展开可视化'), findsNothing);

    projection.value = snapshot(_complete, runtime: false);
    final active = await waitFor('window.starts === 1', 'script activation');
    expect(active, same(preview));
    expect(find.byTooltip('展开可视化'), findsOneWidget);
    await active.runJavaScript("document.getElementById('advance').click()");
    projection.value = snapshot(_complete, runtime: false);
    await tester.pump();
    expect(tester.widget<WebViewWidget>(views).platform.params.controller,
        same(active));
    expect(await active.runJavaScriptReturningResult('''
      window.starts === 1 && document.getElementById('marker').getAttribute('cx') === '60' &&
        getComputedStyle(document.getElementById('satellite')).visibility === 'visible'
    '''), true);
    expect(views, findsOneWidget);
  }, skip: !Platform.isAndroid);

  testWidgets('inert preview resumes between scripts and keeps complete layers',
      (tester) async {
    final controller = WebViewController();
    await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
    await tester.pumpWidget(MaterialApp(
      home: Center(
        child: SizedBox(
          width: 320,
          child: WebViewWidget(controller: controller),
        ),
      ),
    ));
    // Keep the test offline even when the fake reference resolves to an img.
    const photo = 'https://cdn.example.com/example.jpg';
    final id = webSearchPhotoId(photo);
    final host = buildArtifactPreviewDocument(photoUrls: {id: photo});
    await controller.loadHtmlString(host.replaceFirst(
      '<head>',
      '''<head><meta http-equiv="Content-Security-Policy" content="img-src 'none'">''',
    ));
    for (var i = 0; i < 100; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      if (await controller.runJavaScriptReturningResult(
              "document.readyState === 'complete' && !!window.__applyArtifactSource__") ==
          true) {
        break;
      }
    }
    // Exercise the bridge directly as well as the Dart prefix filter. This
    // path is also used by SVG streams, which do not pass through that filter.
    expect(await controller.runJavaScriptReturningResult(r'''
      (() => {
        let commits = 0;
        window.__artifactDomCommit__ = () => ++commits;
        const apply = html => window.__applyArtifactSource__(html) === 'success';
        const root = document.getElementById('artifact-root');
        const blank = '<p hidden>Hidden</p><canvas>Fallback</canvas>' +
          '<svg viewBox="0 0 320 100"><defs><rect width="100" height="80"/></defs>';
        if (!apply(blank + '</svg>') || commits) return false;
        const first = blank + '<g id="edge"><rect x="-130" width="270" height="80"/></g>';
        if (!apply(first + '<g><text x="4" y="22">') || commits !== 1) return false;
        const edge = document.getElementById('edge');
        if (!edge || getComputedStyle(edge).visibility !== 'visible' ||
            root.querySelector('text')) return false;
        const scene = first + '</svg>';
        const chunk = scene + '<!-- <script> -->' +
          '<script type="application/json">{"markup":"<p>Data</p>"}</script>' +
          '<script>window.previewRan = true;';
        if (!apply(scene) || !apply(chunk) || commits !== 2) return false;
        const after = chunk + '</script><p id="after" onclick="window.previewRan = true" ' +
          'title="x > y and <script>">Ready</p>';
        if (!apply(after + '<img alt="incomplete > </p>') || commits !== 3) return false;
        const paragraph = document.getElementById('after');
        if (!paragraph || paragraph.title !== 'x > y and <script>' ||
            root.querySelector('script,img,[onclick]')) return false;
        paragraph.click();
        return !window.previewRan && edge === document.getElementById('edge') &&
          apply(after + '<script>const value = "</p>"') && commits === 3 &&
          paragraph === document.getElementById('after');
      })()
    '''), true);

    expect(await controller.runJavaScriptReturningResult('''
      (() => {
        const apply = window.__applyArtifactSource__;
        const root = document.getElementById('artifact-root');
        const start = '<article><p>Intro</p><picture><source srcset="/other 1x">';
        const photo = '<img data-photo-id="$id" srcset="/other 2x" alt="Detail">';
        apply(start + photo.slice(0, -1));
        if (root.querySelector('img')) return false;
        const complete = start + photo + '</picture><img data-photo-id="unknown">';
        apply(complete);
        const first = root.querySelector('img');
        if (root.querySelectorAll('img').length !== 1 ||
            root.querySelector('source,[srcset]') || first.src !== '$photo' ||
            first.referrerPolicy !== 'no-referrer') return false;
        apply(complete + '<p>More</p>');
        if (root.querySelector('img') !== first) return false;
        first.dispatchEvent(new Event('error'));
        apply(complete + '<p>More</p></article>');
        return first.hidden && root.querySelector('img') === first;
      })()
    '''), true);
  });

  for (final streaming in [true, false]) {
    final phase = streaming ? 'streaming' : 'saved';
    testWidgets('$phase HTML reports changes and explicit measurements only',
        (tester) async {
      final controller = WebViewController();
      await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
      final heights = <num>[];
      await controller.addJavaScriptChannel(
        'ArtifactHeight',
        onMessageReceived: (event) =>
            heights.add(jsonDecode(event.message)['height'] as num),
      );
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: WebViewWidget(controller: controller)),
      ));
      const content = '<div id="content" style="height:300px">sample</div>';
      await controller.loadHtmlString(streaming
          ? buildArtifactPreviewDocument(initialMarkup: content)
          : buildFinalArtifactPreviewDocument(content));
      for (var i = 0; i < 100 && heights.isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(heights, [300]);
      // ResizeObserver, platform resize and delayed load probes can all
      // sample the same layout. A takeover must still be able to query it.
      await controller.runJavaScript('''
        (() => {
          const content = document.getElementById('content');
          for (const height of [300, 300, 540, 540, 300, 300]) {
            content.style.height = height + 'px';
            window.dispatchEvent(new Event('resize'));
          }
          window.__artifactHeight__();
        })();
      ''');
      await tester.pump(const Duration(milliseconds: 600));
      expect(heights, [300, 540, 300, 300]);
    });
  }

  testWidgets('inline Android view follows the row across multiple screens',
      (tester) async {
    // Keep the witness circle stationary so a device recording can also
    // detect compositor distortion between DOM measurements.
    const source = '''
<section id="scene" style="height:440px;padding:40px;background:#d8efe8;border-bottom:6px solid #25786c">
  <div id="witness" style="width:64px;height:64px;border-radius:50%;background:#ee00b3"></div>
</section>''';
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: ListView(children: [
          ArtifactBlock(
            projection: ArtifactTurnProjection(
              artifactId: 'resize',
              turnId: '1_2',
              title: '高度变化',
              type: ArtifactType.html,
              isRuntimePreview: false,
              sourcePath: 'test://resize',
              source: source,
              createdAt: DateTime.now(),
              updatedAt: DateTime.now(),
            ),
          ),
        ]),
      ),
    ));
    final view = find.byType(WebViewWidget);
    for (var i = 0; i < 100 && view.evaluate().isEmpty; ++i) {
      await tester.pump(const Duration(milliseconds: 80));
    }
    final params = tester.widget<WebViewWidget>(view).platform.params;
    final surface = find.byType(ArtifactPreviewSurface);
    expect(
      (params as AndroidWebViewWidgetCreationParams)
          .displayWithHybridComposition,
      isTrue,
    );
    final screen = tester.getSize(find.byType(Scaffold)).height.ceil();
    for (final height in [440, screen + 64, screen * 3, 320, 440]) {
      for (var i = 0; i < 100; ++i) {
        await tester.pump(const Duration(milliseconds: 80));
        final ready = await params.controller.runJavaScriptReturningResult('''
          (() => {
            const scene = document.getElementById('scene');
            if (!scene) return false;
            scene.style.height = '${height}px';
            const circle = document.getElementById('witness').getBoundingClientRect();
            return circle.width === 64 && circle.height === 64 &&
              Math.abs(innerHeight - $height) <= 1;
          })()
        ''');
        if (ready == true &&
            (tester.getSize(surface).height - height).abs() <= 1) {
          break;
        }
        if (i == 99) fail('Visible row did not resize to $height');
      }
      expect(tester.widget<WebViewWidget>(view).platform.params.controller,
          same(params.controller));
      expect(tester.getSize(view).height, closeTo(height, 1));
      await tester.pump(const Duration(milliseconds: 420));
    }
  }, skip: !Platform.isAndroid);
}
