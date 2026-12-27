import 'dart:convert';

import 'package:ai_chat/services/artifact/artifact_theme_token_mapper.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/widgets/chat_blocks/artifact_preview_surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

import '../../helpers/fake_webview_platform.dart';

void main() {
  late FakeWebViewPlatform platform;

  setUp(() {
    platform = FakeWebViewPlatform();
    WebViewPlatform.instance = platform;
  });

  tearDown(() {
    artifactControllerReadyTimeout = const Duration(seconds: 8);
    artifactTakeoverFallbackDelay = const Duration(seconds: 10);
  });

  group('shouldSurfaceArtifactWebResourceError', () {
    test('surfaces main-frame errors', () {
      expect(
        shouldSurfaceArtifactWebResourceError(isForMainFrame: true),
        isTrue,
      );
    });

    test('treats unknown frame as main-frame', () {
      expect(
        shouldSurfaceArtifactWebResourceError(isForMainFrame: null),
        isTrue,
      );
    });

    test('ignores sub-resource errors', () {
      expect(
        shouldSurfaceArtifactWebResourceError(isForMainFrame: false),
        isFalse,
      );
    });
  });

  group('isArtifactApplyResultSuccess', () {
    test('accepts raw and JSON-quoted success', () {
      expect(isArtifactApplyResultSuccess('success'), isTrue);
      expect(isArtifactApplyResultSuccess('"success"'), isTrue);
    });

    test('rejects failure markers and null', () {
      expect(isArtifactApplyResultSuccess('no-root'), isFalse);
      expect(isArtifactApplyResultSuccess('"no-apply-function"'), isFalse);
      expect(isArtifactApplyResultSuccess('error: boom'), isFalse);
      expect(isArtifactApplyResultSuccess(null), isFalse);
    });
  });

  Widget buildSurface({
    required String? source,
    bool isRuntimePreview = false,
    ThemeData? theme,
  }) {
    return MaterialApp(
      theme: theme,
      themeAnimationDuration: Duration.zero,
      home: Scaffold(
        body: ArtifactPreviewSurface(
          artifactId: 'artifact-1',
          source: source,
          sourcePath: 'inline://artifact-1',
          isRuntimePreview: isRuntimePreview,
          turnId: 'turn-1',
          providerCallId: 'call-1',
        ),
      ),
    );
  }

  testWidgets('theme changes isolate unfinished runtime document callbacks',
      (tester) async {
    platform.autoCompletePageLoads = false;
    Widget page(ThemeData theme) => buildSurface(
          source: '<p>pending</p>',
          isRuntimePreview: true,
          theme: theme,
        );
    await tester.pumpWidget(page(AppTheme.light()));
    final first = platform.controllers.single;
    await tester.pumpWidget(page(AppTheme.dark()));
    await tester.pump();
    expect(platform.controllers, hasLength(2));
    final second = platform.controllers.last;
    String background(AppThemeSpec spec) {
      const key = '--app-artifact-page-bg';
      return '$key: ${ArtifactThemeTokenMapper.fromSpec(spec)[key]};';
    }

    final light = background(AppThemeSpec.light());
    final dark = background(AppThemeSpec.dark());
    expect(light, isNot(dark));
    expect(first.loadedHtmlStrings.single, contains(light));
    expect(second.loadedHtmlStrings.single, contains(dark));
    expect(second.loadedHtmlStrings.single, isNot(contains(light)));
    first.firePageFinished();
    first.fireWebResourceError(const WebResourceError(
      errorCode: -2,
      description: 'retired document',
      isForMainFrame: true,
    ));
    await tester.pump();
    expect(first.runJavaScriptReturningResultCalls, isEmpty);
    expect(second.runJavaScriptReturningResultCalls, isEmpty);
    expect(find.textContaining('Preview unavailable'), findsNothing);
    second.firePageFinished();
    second.firePageFinished();
    await tester.pump();
    expect(second.runJavaScriptReturningResultCalls, hasLength(1));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a permanently broken runtime host rebuilds once then stops',
      (tester) async {
    platform.javaScriptResultHandler = (_) => 'no-apply-function';
    Widget page(String value) =>
        buildSurface(source: '<p>$value</p>', isRuntimePreview: true);
    await tester.pumpWidget(page('broken'));
    for (var tick = 0; tick < 12; tick++) {
      await tester.pump(const Duration(seconds: 1));
    }
    // Each controller gets its initial attempt and three retries.
    expect(platform.controllers, hasLength(2));
    for (final controller in platform.controllers) {
      expect(controller.runJavaScriptReturningResultCalls, hasLength(4));
    }
    platform.javaScriptResultHandler = (_) => 'success';
    await tester.pumpWidget(page('fresh'));
    await tester.pump(const Duration(seconds: 1));
    expect(platform.controllers.last.runJavaScriptReturningResultCalls,
        hasLength(5));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a burst of runtime edits applies only the newest markup',
      (tester) async {
    Widget page(String value) =>
        buildSurface(source: value, isRuntimePreview: true);
    await tester.pumpWidget(page('<p>first</p>'));
    await tester.pump();
    final calls = platform.controllers.single.runJavaScriptReturningResultCalls;
    expect(calls, hasLength(1));
    await tester.pumpWidget(page('<p>skipped</p>'));
    await tester.pump(const Duration(milliseconds: 20));
    const latest = '<p>已更新</p>';
    await tester.pumpWidget(page(latest));
    expect(calls, hasLength(1));
    await tester.pump(const Duration(seconds: 1));
    expect(calls, hasLength(2));
    expect(calls.last, contains(base64Encode(utf8.encode(latest))));
    await tester.pumpWidget(page(latest));
    await tester.pump(const Duration(seconds: 1));
    expect(calls, hasLength(2));
    expect(platform.controllers, hasLength(1));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('document replacement cancels the previous delayed height',
      (tester) async {
    await tester.pumpWidget(buildSurface(source: '<div>first</div>'));
    await tester.pumpAndSettle();
    final channel =
        platform.controllers.single.javaScriptChannels['ArtifactHeight']!;
    void report(int height) =>
        channel.onMessageReceived(JavaScriptMessage(message: '$height'));
    double height() =>
        tester.getSize(find.byType(ArtifactPreviewSurface)).height;

    report(490);
    await tester.pump(const Duration(milliseconds: 110));
    expect(height(), 490);
    report(280);
    await tester.pumpWidget(
      buildSurface(source: '<div>next</div>', isRuntimePreview: true),
    );
    await tester.pump(const Duration(milliseconds: 150));
    expect(height(), 490);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('deferred HTML mounts keep the measured height of their own call',
      (tester) async {
    final bucket = PageStorageBucket();
    Widget page(String call, {bool loading = false}) => MaterialApp(
          home: Scaffold(
            body: PageStorage(
              bucket: bucket,
              child: ArtifactPreviewSurface(
                key: ValueKey(call),
                artifactId: loading ? 'runtime-artifact' : 'saved',
                turnId: 'turn',
                providerCallId: call,
                waitForInteractiveContent: true,
                source: loading ? null : '<div>saved</div>',
                sourcePath: 'inline://page',
                isRuntimePreview: loading,
              ),
            ),
          ),
        );
    double height() =>
        tester.getSize(find.byType(ArtifactPreviewSurface)).height;
    await tester.pumpWidget(page('a'));
    await tester.pump();
    final initial = height();
    platform.controllers.single.javaScriptChannels['ArtifactHeight']!
        .onMessageReceived(const JavaScriptMessage(message: '520'));
    await tester.pump(const Duration(milliseconds: 120));
    expect(height(), 520);

    await tester.pumpWidget(page('b', loading: true));
    expect(height(), initial);
    await tester.pumpWidget(page('a', loading: true));
    expect(height(), 520);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'a final resize can shrink, grow, or return to the current '
      'height before the debounce expires', (tester) async {
    await tester.pumpWidget(buildSurface(source: '<div>doc</div>'));
    await tester.pumpAndSettle();
    final channel =
        platform.controllers.single.javaScriptChannels['ArtifactHeight']!;
    void report(int height) =>
        channel.onMessageReceived(JavaScriptMessage(message: '$height'));
    double height() =>
        tester.getSize(find.byType(ArtifactPreviewSurface)).height;
    final initial = height();
    report(480);
    await tester.pump(const Duration(milliseconds: 75));
    expect(height(), initial);
    await tester.pump(const Duration(milliseconds: 35));
    expect(height(), 480);

    report(250);
    await tester.pump(const Duration(milliseconds: 50));
    report(480);
    await tester.pump(const Duration(milliseconds: 110));
    expect(height(), 480);

    report(250);
    await tester.pump(const Duration(milliseconds: 110));
    expect(height(), 250);
  });

  testWidgets('sub-resource error keeps the preview alive',
      (WidgetTester tester) async {
    await tester.pumpWidget(buildSurface(source: '<div>doc</div>'));
    await tester.pump();

    expect(platform.controllers, hasLength(1));
    platform.controllers.first.fireWebResourceError(
      const WebResourceError(
        errorCode: -2,
        description: 'image failed to load',
        isForMainFrame: false,
      ),
    );
    await tester.pump();

    expect(find.textContaining('Preview unavailable'), findsNothing);

    platform.controllers.first.fireWebResourceError(
      const WebResourceError(
        errorCode: -2,
        description: 'document failed to load',
        isForMainFrame: true,
      ),
    );
    await tester.pump();

    expect(find.textContaining('Preview unavailable'), findsOneWidget);
    expect(find.textContaining('document failed to load'), findsOneWidget);
  });

  testWidgets('failed runtime apply is retried instead of book-kept',
      (WidgetTester tester) async {
    var jsCalls = 0;
    platform.javaScriptResultHandler = (_) {
      jsCalls += 1;
      return jsCalls == 1 ? '"no-root"' : '"success"';
    };

    await tester.pumpWidget(
      buildSurface(source: '<div>stream</div>', isRuntimePreview: true),
    );
    await tester.pump();

    expect(
      platform.controllers.first.runJavaScriptReturningResultCalls,
      hasLength(1),
    );

    // The failure schedules a retry through the 1s streaming loop. If the
    // failed apply had been book-kept as rendered, this tick would skip the
    // source as "unchanged" and no second JS call would happen.
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();

    expect(
      platform.controllers.first.runJavaScriptReturningResultCalls,
      hasLength(2),
    );

    // Loop must stop once the retry succeeds (no pending timers at teardown).
    await tester.pump(const Duration(seconds: 2));
    expect(
      platform.controllers.first.runJavaScriptReturningResultCalls,
      hasLength(2),
    );
  });

  testWidgets('controller-ready timeout keeps the streaming pipeline alive',
      (WidgetTester tester) async {
    artifactControllerReadyTimeout = const Duration(milliseconds: 200);
    platform.autoCompletePageLoads = false;

    await tester.pumpWidget(
      buildSurface(source: '<div>first</div>', isRuntimePreview: true),
    );
    await tester.pump();

    // onPageFinished never fires; the apply must unblock via timeout.
    expect(
      platform.controllers.first.runJavaScriptReturningResultCalls,
      isEmpty,
    );
    await tester.pump(const Duration(milliseconds: 250));
    expect(
      platform.controllers.first.runJavaScriptReturningResultCalls,
      hasLength(1),
    );

    // A later streaming update must still flow (in-flight flag not stuck).
    await tester.pumpWidget(
      buildSurface(source: '<div>second</div>', isRuntimePreview: true),
    );
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 250));
    expect(
      platform.controllers.first.runJavaScriptReturningResultCalls,
      hasLength(2),
    );
  });

  testWidgets('stuck final takeover falls back to the active controller',
      (WidgetTester tester) async {
    artifactTakeoverFallbackDelay = const Duration(milliseconds: 250);

    await tester.pumpWidget(
      buildSurface(source: '<div>stream</div>', isRuntimePreview: true),
    );
    await tester.pump();
    final runtimeController = platform.controllers.first;
    expect(runtimeController.loadedHtmlStrings, hasLength(1));

    // The pending final controller loads but never reports onPageFinished,
    // so promotion never happens.
    platform.autoCompletePageLoads = false;
    const finalSource = '<html><body><div>final-doc</div></body></html>';
    await tester.pumpWidget(buildSurface(source: finalSource));
    await tester.pump();

    expect(platform.controllers, hasLength(2));
    expect(runtimeController.loadedHtmlStrings, hasLength(1));

    await tester.pump(const Duration(milliseconds: 300));

    // Fallback reloads the final document on the active runtime controller.
    expect(runtimeController.loadedHtmlStrings, hasLength(2));
    expect(runtimeController.loadedHtmlStrings.last, contains('final-doc'));

    // Completing that load surfaces the content (sweep shell goes away).
    runtimeController.firePageFinished();
    await tester.pump();
    expect(
      find.byKey(const Key('artifact-preview-sweep-shell')),
      findsNothing,
    );
  });

  testWidgets(
      'runtime preview shows a transient resize shield until the grown host height settles',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      buildSurface(source: '<div>stream</div>', isRuntimePreview: true),
    );
    await tester.pump();

    final controller = platform.controllers.first;
    controller.javaScriptChannels['ArtifactRenderState']!.onMessageReceived(
      const JavaScriptMessage(
        message:
            '{"event":"dom_commit","sourceLength":17,"artifactRectHeight":260}',
      ),
    );
    await tester.pump();

    expect(
      find.byKey(const Key('artifact-preview-sweep-shell')),
      findsNothing,
    );

    controller.javaScriptChannels['ArtifactHeight']!.onMessageReceived(
      const JavaScriptMessage(
        message:
            '{"event":"height_measure","height":440,"heightBasis":"artifactRect","artifactRectHeight":440,"bodyScrollHeight":440,"bodyOffsetHeight":440,"rootScrollHeight":440,"rootOffsetHeight":440}',
      ),
    );
    await tester.pump();

    expect(
      find.byKey(const Key('artifact-preview-resize-shield')),
      findsOneWidget,
    );

    await tester.pump();

    expect(
      find.byKey(const Key('artifact-preview-resize-shield')),
      findsNothing,
    );
  });
}
