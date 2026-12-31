import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';
import 'package:ai_chat/widgets/chat_blocks/artifact_preview_surface.dart';
import '../../helpers/fake_webview_platform.dart';

void main() {
  testWidgets('hung JavaScript apply recovers and ignores its late result',
      (tester) async {
    final platform = FakeWebViewPlatform();
    final blocked = Completer<Object>();
    var calls = 0;
    platform.javaScriptResultHandler = (script) {
      if (script.contains('__applyArtifactPayload__')) {
        calls++;
        if (calls == 2) return blocked.future;
      }
      return '"success"';
    };
    WebViewPlatform.instance = platform;
    Future<void> show(String text) async {
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(
              body: ArtifactPreviewSurface(
        artifactId: 'probe',
        source: '<div>$text</div>',
        sourcePath: 'runtime://probe',
        isRuntimePreview: true,
      ))));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
    }

    await show('one');
    expect(calls, 1);
    await show('two');
    expect(calls, 2);
    await show('three');
    await tester.pump(const Duration(seconds: 9));
    await tester.pump();
    expect(platform.controllers, hasLength(2),
        reason: 'A stalled content process is replaced once.');
    expect(calls, greaterThanOrEqualTo(3));
    final beforeLate = calls;
    blocked.complete('"success"');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(calls, beforeLate,
        reason: 'The old completion must not replay or replace the new page.');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
  testWidgets(
      'repeated bridge stalls stop rebuilding while generation continues',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final platform = FakeWebViewPlatform();
    final blocked = Completer<Object>();
    platform.javaScriptResultHandler = (_) => blocked.future;
    WebViewPlatform.instance = platform;
    Future<void> show(String source, {bool runtime = true}) =>
        tester.pumpWidget(MaterialApp(
            home: Scaffold(
                body: ArtifactPreviewSurface(
          artifactId: 'probe',
          source: source,
          sourcePath: 'runtime://probe',
          waitForInteractiveContent: true,
          isRuntimePreview: runtime,
        ))));
    await show('<p>one</p>');
    await tester.pump();
    await show('<p>two</p>');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(seconds: 9));
    await tester.pump();
    await show('<p>three</p>');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(seconds: 9));
    await tester.pump();
    expect(platform.controllers, hasLength(2));
    expect(find.textContaining('预览暂时无法响应'), findsOneWidget);
    await show('<p>newer source</p>');
    await tester.pump(const Duration(seconds: 20));
    expect(platform.controllers, hasLength(2));
    blocked.complete('"success"');
    await tester.pump();
    expect(find.textContaining('预览暂时无法响应'), findsOneWidget);
    await show('<p>final content</p>', runtime: false);
    await tester.pump();
    expect(find.textContaining('预览暂时无法响应'), findsNothing);
    expect(platform.controllers.last.loadedHtmlStrings.last,
        contains('final content'));
    await tester.pumpWidget(const SizedBox.shrink());
    debugDefaultTargetPlatformOverride = null;
  });
}
