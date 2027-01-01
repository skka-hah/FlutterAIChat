import 'package:html/parser.dart' as html;
import 'package:ai_chat/services/web_search_images.dart';
import 'package:ai_chat/widgets/chat_blocks/artifact_preview_surface.dart';
import 'package:ai_chat/widgets/tool_renderers/tool_running_effects.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('streaming and saved hosts allow only known photo paths', () {
    const url = 'https://cdn.example.com/pic.jpg?width=720&height=480';
    final id = webSearchPhotoId(url);
    final preview = buildArtifactPreviewDocument(photoUrls: {
      id: url,
      'forged': 'https://wrong.example.com/other.png',
    });
    final saved = buildFinalArtifactPreviewDocument(
        '<img data-photo-id="$id" src="https://cdn.example.com/pic.jpg?width=720&amp;height=480">'
        '<img data-photo-id="fake" src="https://wrong.example.com/other.png">');
    for (final document in [preview, saved]) {
      final csp = html
          .parse(document)
          .querySelector('meta[http-equiv="Content-Security-Policy"]')!
          .attributes['content']!;
      expect(csp,
          contains('img-src data: blob: https://cdn.example.com/pic.jpg;'));
      expect(csp, isNot(contains('wrong.example.com')));
      expect(csp, isNot(contains('width=720')));
      expect(document, contains('no-referrer'));
    }
    expect(preview, isNot(contains('wrong.example.com')));
    expect(preview, contains(url));
    expect(buildArtifactPreviewDocument(), contains('img-src data: blob:;'));
  });

  testWidgets(
      'mounts artifact preview without inherited widget initState error',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: ArtifactPreviewSurface(
            artifactId: 'artifact-1',
            source: '<div>Hello</div>',
            sourcePath: 'test://artifact',
          ),
        ),
      ),
    );

    await tester.pump();

    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'does not expose raw source text before preview controller is ready',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: ArtifactPreviewSurface(
            artifactId: 'artifact-1',
            source: '<div>Hello artifact</div>',
            sourcePath: 'test://artifact',
          ),
        ),
      ),
    );

    await tester.pump();

    expect(find.textContaining('Hello artifact'), findsNothing);
  });

  testWidgets(
      'waiting runtime preview uses sweep shell instead of legacy text label',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: ArtifactPreviewSurface(
            artifactId: 'artifact-1',
            source: null,
            sourcePath: 'runtime://artifact',
            isRuntimePreview: true,
          ),
        ),
      ),
    );

    await tester.pump();

    expect(
        find.byKey(const Key('artifact-preview-sweep-shell')), findsOneWidget);
    expect(find.textContaining('正在准备预览'), findsNothing);
  });

  testWidgets('reduced motion replaces the preview sweep with readable status',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: true),
          child: Scaffold(
            body: ArtifactPreviewSurface(
              artifactId: 'artifact-1',
              source: null,
              sourcePath: 'runtime://artifact',
              isRuntimePreview: true,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(RunningSweepSurface), findsNothing);
    expect(find.text('正在生成内容'), findsOneWidget);
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('waiting runtime preview uses the configured shimmer sweep',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: ArtifactPreviewSurface(
            artifactId: 'artifact-1',
            source: null,
            sourcePath: 'runtime://artifact',
            isRuntimePreview: true,
          ),
        ),
      ),
    );

    await tester.pump();

    final sweep = tester.widget<RunningSweepSurface>(
      find.byType(RunningSweepSurface).first,
    );

    expect(sweep.sweepColor, isNull);
    expect(sweep.duration, const Duration(milliseconds: 2600));
    expect(sweep.sweepAngle, closeTo(-0.24, 0.0001));
    expect(sweep.travelDirection, AxisDirection.right);
    expect(sweep.activeSweepFraction, 1.0);
    expect(sweep.showBorder, isFalse);
    expect(sweep.usePreciseChildExtent, isTrue);
    expect(sweep.widthFactor, 0.56);
    expect(sweep.sweepOpacity, 1.08);
  });

  testWidgets(
      'waiting runtime preview shell uses a solid neutral surface instead of a diagonal gradient',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: ArtifactPreviewSurface(
            artifactId: 'artifact-1',
            source: null,
            sourcePath: 'runtime://artifact',
            isRuntimePreview: true,
          ),
        ),
      ),
    );

    await tester.pump();

    final previewShell = tester.widget<Container>(
      find.byKey(const Key('artifact-preview-sweep-shell')),
    );
    final decoration = previewShell.decoration as BoxDecoration;

    expect(decoration.gradient, isNull);
    expect(decoration.color, isNotNull);
    expect(decoration.color, isNot(const Color(0xFFFFFFFF)));
  });

  test('wraps fragment source into constrained host document', () {
    final document = buildArtifactPreviewDocument(
      hostCssVariables: const <String, String>{
        '--app-artifact-page-bg': '#faf9f5',
        '--app-artifact-text-primary': '#1f1f1e',
      },
    );

    expect(document, contains('<!DOCTYPE html>'));
    expect(document, contains('Content-Security-Policy'));
    expect(document, contains("connect-src 'none'"));
    expect(document, contains(':root'));
    expect(document, contains('--app-artifact-page-bg: #faf9f5;'));
    expect(document, contains('#artifact-root'));
    expect(document, contains('window.__applyArtifactSource__'));
    expect(document, contains('window.__applyArtifactPayload__'));
    expect(document, contains('<div id="artifact-root"></div>'));
    expect(document, isNot(contains('<div>Hello</div>')));
  });

  test('keeps host shell even when source is a full html document', () {
    const source = '<html><head><title>A</title></head><body>Hi</body></html>';

    final document = buildArtifactPreviewDocument(
      hostCssVariables: const <String, String>{
        '--app-artifact-page-bg': '#faf9f5',
      },
    );

    expect(document, contains('Content-Security-Policy'));
    expect(document, contains('<base target="_self">'));
    expect(document, contains('--app-artifact-page-bg: #faf9f5;'));
    expect(document, contains('window.__applyArtifactSource__'));
    expect(document, contains('DOMParser'));
    expect(document, contains('applyManagedHead'));
    expect(document, contains('<div id="artifact-root"></div>'));
    expect(document, isNot(contains(source)));
  });

  test('preserves author scripts and native Canvas behavior', () {
    const source = '''<canvas id="cv"></canvas><script>
      const color = getComputedStyle(document.documentElement)
        .getPropertyValue('--app-artifact-accent').trim();
      cv.getContext('2d').fillStyle = color;
      const example = '<html><head><title>Example</title></head></html>';
    </script>''';
    final page = buildFinalArtifactPreviewDocument(
      source,
      hostCssVariables: const {'--app-artifact-accent': '#7c3145'},
    );
    expect(page, contains(source));
    expect(page, contains('<div id="artifact-root">'));
    expect(page, isNot(contains('window.CanvasRenderingContext2D')));
    expect(page.indexOf('__artifactScriptIssue__'),
        inInclusiveRange(0, page.indexOf(source)));
  });

  test('injects only after a real opening tag and preserves line endings', () {
    const preamble =
        '<!-- <head> -->\r\n<!DOCTYPE HTML>\r\n<html>\r\n<head title="a > b">';
    const body = '<title>A</title></head><body>Hi</body></html>';
    final page = buildFinalArtifactPreviewDocument(preamble + body);
    expect(page, startsWith(preamble));
    expect(page, endsWith(body));
    expect(page, contains('Content-Security-Policy'));
  });

  test('both hosts skip the zero-width Android layout and remeasure on resize',
      () {
    for (final html in [
      buildArtifactPreviewDocument(),
      buildFinalArtifactPreviewDocument('<p>说明</p>'),
    ]) {
      final reporter = html.substring(html.indexOf('const postHeight ='));
      final guard = reporter.indexOf('if (!root || !root.clientWidth) return;');
      expect(guard, isNonNegative);
      expect(guard, lessThan(reporter.indexOf('const artifactRectHeight')));
      expect(reporter, contains('observer.observe(document.documentElement)'));
    }
  });

  test('injects height reporter script into preview document', () {
    final document = buildArtifactPreviewDocument();

    expect(document, contains('__artifactHeight__'));
    expect(document, contains('__artifactLockScroll__'));
    expect(document, contains('__applyArtifactPayload__'));
    expect(document, contains("overflow = 'hidden'"));
    expect(document, contains('ResizeObserver'));
    expect(document, contains('scrollHeight'));
    expect(document, contains('artifactRectHeight'));
    expect(document, contains('JSON.stringify'));
  });

  test('only final pages schedule delayed height probes', () {
    final preview = buildArtifactPreviewDocument();
    final apply = preview.substring(
      preview.indexOf('window.__applyArtifactSource__ ='),
      preview.indexOf('const decodeArtifactPayload'),
    );
    expect('requestAnimationFrame(postHeight)'.allMatches(apply), hasLength(1));
    expect(apply, isNot(contains('__artifactHeight__')));
    expect(preview, isNot(contains('setTimeout(postHeight')));
    final saved = buildFinalArtifactPreviewDocument('<p>Content</p>');
    expect(saved, contains('setTimeout(postHeight, 120)'));
    expect(saved, contains('setTimeout(postHeight, 360)'));
  });

  test('does not inline artifact source into the host document script context',
      () {
    const source =
        '<div>before</div><script>console.log("x")</script><div>after</div>';

    final document = buildArtifactPreviewDocument();

    expect(document, isNot(contains(source)));
    expect(document, isNot(contains('console.log("x")')));
  });

  test('runtime preview host does not emulate artifact script execution', () {
    final document = buildArtifactPreviewDocument();

    expect(document, isNot(contains('executeArtifactScripts')));
    expect(document, isNot(contains("document.createElement('script')")));
    expect(document, isNot(contains('original.replaceWith')));
  });

  test('header in a fragment keeps the same root as the streaming preview', () {
    const source = '<header>Result</header><section class="viz">42</section>';
    final document = buildFinalArtifactPreviewDocument(source);

    expect(document, contains('<div id="artifact-root">'));
    expect(document, contains(source));
    expect(document.indexOf('Content-Security-Policy'),
        lessThan(document.indexOf('<header>')));
  });

  test('final preview document loads the complete source with host injection',
      () {
    const source = '''
<!DOCTYPE html>
<html>
  <head><title>A</title></head>
  <body><button>Toggle</button><script>window.ready = true;</script></body>
</html>
''';

    final document = buildFinalArtifactPreviewDocument(
      source,
      hostCssVariables: const <String, String>{
        '--app-artifact-page-bg': '#faf9f5',
      },
    );

    expect(document, contains('<title>A</title>'));
    expect(document, contains('<button>Toggle</button>'));
    expect(document, contains('<script>window.ready = true;</script>'));
    expect(document, contains('Content-Security-Policy'));
    expect(document, contains('__artifactHeight__'));
    expect(document, contains('--app-artifact-page-bg: #faf9f5;'));
  });

  test('detail preview document can keep internal scrolling enabled', () {
    final document = buildArtifactPreviewDocument(
      lockScroll: false,
      hostCssVariables: const <String, String>{
        '--app-artifact-page-bg': '#faf9f5',
      },
    );

    expect(document, contains("overflow = 'auto'"));
    expect(document, contains("touchAction = 'auto'"));
    expect(document, isNot(contains("overflow = 'hidden'")));
  });

  test(
      'final takeover is still required when runtime preview already rendered identical source',
      () {
    expect(
      shouldPrepareFinalArtifactTakeover(
        source: '<div>same</div>',
        lastRenderedSource: '<div>same</div>',
        pendingFinalSource: null,
        hasPendingFinalController: false,
        isRuntimePreview: false,
        previousWasRuntimePreview: true,
      ),
      isTrue,
    );
  });

  test('final takeover is skipped when final source is already active', () {
    expect(
      shouldPrepareFinalArtifactTakeover(
        source: '<div>same</div>',
        lastRenderedSource: '<div>same</div>',
        pendingFinalSource: null,
        hasPendingFinalController: false,
        isRuntimePreview: false,
        previousWasRuntimePreview: false,
      ),
      isFalse,
    );
  });

  test('theme change with populated source forces host document reload', () {
    expect(
      shouldReloadArtifactHostDocumentForThemeChange(
        source: '<div>same</div>',
      ),
      isTrue,
    );
  });

  test('theme change skips host document reload when source is empty', () {
    expect(
      shouldReloadArtifactHostDocumentForThemeChange(source: null),
      isFalse,
    );
    expect(
      shouldReloadArtifactHostDocumentForThemeChange(source: '   '),
      isFalse,
    );
  });

  test('normalizes reported preview height with finite upper bound', () {
    expect(clampArtifactPreviewHeight(80, viewportHeight: 800), 180);
    expect(clampArtifactPreviewHeight(320, viewportHeight: 800), 320);
    expect(clampArtifactPreviewHeight(2000, viewportHeight: 800), 2000);
    expect(clampArtifactPreviewHeight(5000, viewportHeight: 800), 5000);
    expect(clampArtifactPreviewHeight(100000, viewportHeight: 800), 12000);
    expect(
      clampArtifactPreviewHeight(double.infinity, viewportHeight: 800),
      260,
    );
  });

  test('runtime preview height stays monotonic when a smaller sample arrives',
      () {
    expect(
      resolveNextArtifactPreviewHeight(
        currentAppliedHeight: 440,
        sampledHeight: 201,
        isRuntimePreview: true,
      ),
      440,
    );
    expect(
      resolveNextArtifactPreviewHeight(
        currentAppliedHeight: 440,
        sampledHeight: 672,
        isRuntimePreview: true,
      ),
      672,
    );
    expect(
      resolveNextArtifactPreviewHeight(
        currentAppliedHeight: 440,
        sampledHeight: 201,
        isRuntimePreview: false,
      ),
      201,
    );
  });

  test(
      'runtime preview applies growth immediately but not shrink or final updates',
      () {
    expect(
      shouldApplyArtifactHeightImmediately(
        currentAppliedHeight: 260,
        nextResolvedHeight: 440,
        isRuntimePreview: true,
      ),
      isTrue,
    );
    expect(
      shouldApplyArtifactHeightImmediately(
        currentAppliedHeight: 440,
        nextResolvedHeight: 440,
        isRuntimePreview: true,
      ),
      isFalse,
    );
    expect(
      shouldApplyArtifactHeightImmediately(
        currentAppliedHeight: 440,
        nextResolvedHeight: 260,
        isRuntimePreview: true,
      ),
      isFalse,
    );
    expect(
      shouldApplyArtifactHeightImmediately(
        currentAppliedHeight: 260,
        nextResolvedHeight: 440,
        isRuntimePreview: false,
      ),
      isFalse,
    );
  });

  test('runtime preview starts a resize shield only for external-height growth',
      () {
    expect(
      shouldStartArtifactHeightRenderShield(
        currentAppliedHeight: 260,
        nextResolvedHeight: 440,
        isRuntimePreview: true,
        enableInternalScroll: false,
      ),
      isTrue,
    );
    expect(
      shouldStartArtifactHeightRenderShield(
        currentAppliedHeight: 440,
        nextResolvedHeight: 440,
        isRuntimePreview: true,
        enableInternalScroll: false,
      ),
      isFalse,
    );
    expect(
      shouldStartArtifactHeightRenderShield(
        currentAppliedHeight: 260,
        nextResolvedHeight: 440,
        isRuntimePreview: false,
        enableInternalScroll: false,
      ),
      isFalse,
    );
    expect(
      shouldStartArtifactHeightRenderShield(
        currentAppliedHeight: 260,
        nextResolvedHeight: 440,
        isRuntimePreview: true,
        enableInternalScroll: true,
      ),
      isFalse,
    );
  });

  test('continues height render probing only while render height still lags',
      () {
    expect(
      shouldContinueArtifactHeightRenderProbe(
        configuredHeight: 440,
        renderHeight: 260,
        remainingFrames: 2,
      ),
      isTrue,
    );
    expect(
      shouldContinueArtifactHeightRenderProbe(
        configuredHeight: 440,
        renderHeight: 440,
        remainingFrames: 2,
      ),
      isFalse,
    );
    expect(
      shouldContinueArtifactHeightRenderProbe(
        configuredHeight: 440,
        renderHeight: null,
        remainingFrames: 2,
      ),
      isTrue,
    );
    expect(
      shouldContinueArtifactHeightRenderProbe(
        configuredHeight: 440,
        renderHeight: 260,
        remainingFrames: 0,
      ),
      isFalse,
    );
  });

  test(
      'prefers artifact rect height when root scroll height is transiently stretched',
      () {
    final resolved = resolveArtifactMeasuredHeight(
      reportedHeight: 1338,
      artifactRectHeight: 667.1049,
      bodyScrollHeight: 667,
      bodyOffsetHeight: 667,
      rootScrollHeight: 1338,
      rootOffsetHeight: 667,
    );

    expect(resolved, isNotNull);
    expect(resolved!.height, 668);
    expect(resolved.basis, ArtifactMeasuredHeightBasis.artifactRect);
  });

  test('falls back to body height when artifact rect height is missing', () {
    final resolved = resolveArtifactMeasuredHeight(
      reportedHeight: null,
      artifactRectHeight: 0,
      bodyScrollHeight: 637,
      bodyOffsetHeight: 637,
      rootScrollHeight: 903,
      rootOffsetHeight: 637,
    );

    expect(resolved, isNotNull);
    expect(resolved!.height, 637);
    expect(resolved.basis, ArtifactMeasuredHeightBasis.body);
  });

  test('derives host viewport metrics from measured and clamped heights', () {
    final metrics = resolveArtifactHostViewportMetrics(
      configuredPreviewHeight: 263,
      hostRenderHeight: 320,
      measuredHeight: 114,
      clampedHeight: 180,
    );

    expect(metrics, isNotNull);
    expect(metrics!.renderHeight, 320);
    expect(metrics.configuredPreviewHeight, 263);
    expect(metrics.overshootPx, 57);
    expect(metrics.gapFromMeasuredHeightPx, 206);
    expect(metrics.gapFromClampedHeightPx, 140);
  });

  test('classifies host viewport probe status from render availability', () {
    expect(
      resolveArtifactHostViewportProbeStatus(
        hasContext: false,
        hasRenderObject: false,
        isRenderBox: false,
        hasSize: false,
        renderHeight: null,
      ),
      ArtifactHostViewportProbeStatus.noContext,
    );
    expect(
      resolveArtifactHostViewportProbeStatus(
        hasContext: true,
        hasRenderObject: true,
        isRenderBox: true,
        hasSize: false,
        renderHeight: null,
      ),
      ArtifactHostViewportProbeStatus.noSize,
    );
    expect(
      resolveArtifactHostViewportProbeStatus(
        hasContext: true,
        hasRenderObject: true,
        isRenderBox: true,
        hasSize: true,
        renderHeight: 320,
      ),
      ArtifactHostViewportProbeStatus.ok,
    );
  });

  test('builds host preview styles with root variables and native wrapper', () {
    final styles = buildArtifactPreviewHostStyles(const <String, String>{
      '--app-artifact-page-bg': '#faf9f5',
      '--app-artifact-chart-1': '#c96442',
    });

    expect(styles, contains(':root'));
    expect(styles, contains('--app-artifact-page-bg: #faf9f5;'));
    expect(styles, contains('--app-artifact-chart-1: #c96442;'));
    // Controls can be transparent, but both page surfaces must paint paper.
    for (final selector in ['html, body', '#artifact-root']) {
      final declarations = styles.split('$selector {')[1].split('}').first;
      expect(declarations, contains('background: var(--app-artifact-page-bg'));
      expect(declarations, isNot(contains('background: transparent')));
    }
  });

  test('paints and tracks native ranges without requiring a layout class', () {
    final preview = buildArtifactPreviewDocument();
    final finalPage = buildFinalArtifactPreviewDocument(
      '<article><label>Time<input type="range"></label></article>',
    );
    const slider = ':where(#artifact-root, .viz) :where(input[type=range])';
    for (final document in [preview, finalPage]) {
      expect(document, contains('$slider::-webkit-slider-thumb'));
      expect(document, contains('$slider::-webkit-slider-runnable-track'));
      expect(document, contains('touch-action: pan-y'));
      expect(document, contains('prefers-reduced-motion: no-preference'));
      expect(document, contains('min-height: 44px'));
    }
    expect(preview, isNot(contains("addEventListener('pointerdown'")));
    expect(finalPage, contains("addEventListener('pointerdown'"));
    expect(finalPage, contains("input.matches('$slider:enabled')"));
    expect(finalPage, contains("'pointercancel', 'lostpointercapture'"));
  });

  test('rebuilds runtime host when preview restarts after final takeover', () {
    expect(
      shouldRebuildArtifactHostForRuntimeRestart(
        isRuntimePreview: true,
        previousWasRuntimePreview: false,
      ),
      isTrue,
    );
    expect(
      shouldRebuildArtifactHostForRuntimeRestart(
        isRuntimePreview: true,
        previousWasRuntimePreview: true,
      ),
      isFalse,
    );
    expect(
      shouldRebuildArtifactHostForRuntimeRestart(
        isRuntimePreview: false,
        previousWasRuntimePreview: true,
      ),
      isFalse,
    );
  });
}
