import 'dart:async';
import 'dart:io';

import 'package:ai_chat/pages/webview_debug_page.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
      'read failure hides private details and retry refreshes empty files',
      (tester) async {
    final temp = Directory.systemTemp.createTempSync('webview_debug_retry');
    addTearDown(() => temp.deleteSync(recursive: true));
    final read = Completer<Directory>();
    var attempts = 0;
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.dark(),
      home: WebviewDebugPage(
        appSupportDirectoryProvider: () =>
            ++attempts == 1 ? read.future : Future.value(temp),
        enableLiveClock: false,
      ),
    ));
    expect(find.byType(ActionMark), findsOneWidget);
    read.completeError(StateError(temp.path));
    await tester.pumpAndSettle();
    expect(find.byType(ActionMark), findsNothing);
    expect(find.text('读取文件失败'), findsOneWidget);
    expect(find.textContaining(temp.path), findsNothing);
    await tester.tap(find.text('重试'));
    await tester.pump();
    for (var i = 0; i < 100 && find.text('刷新').evaluate().isEmpty; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump();
    }
    expect(attempts, 2);
    expect(find.text('暂无可回放的文件'), findsOneWidget);
    expect(find.text('刷新'), findsOneWidget);
    expect(find.byType(ActionMark), findsNothing);
  });

  testWidgets('diagnostic timer updates only the clock and sleeps when covered',
      (tester) async {
    final read = Completer<Directory>();
    var calls = 0;
    final page = WebviewDebugPage(
      appSupportDirectoryProvider: () => read.future,
      nowProvider: () => DateTime(2026, 1, 1, 12, 13, 14, ++calls),
    );
    Future<void> show({required bool visible}) async {
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.light(),
        home: TickerMode(enabled: visible, child: page),
      ));
    }

    await show(visible: true);
    final mark = tester.widget<ActionMark>(find.byType(ActionMark));
    final initialTime =
        tester.widget<Text>(find.textContaining('12:13:14')).data;
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text(initialTime!), findsNothing);
    expect(tester.widget<ActionMark>(find.byType(ActionMark)), same(mark));
    await show(visible: false);
    final stoppedAt = calls;
    await tester.pump(const Duration(seconds: 1));
    expect(calls, stoppedAt);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test(
    'discoverWebviewDebugArtifactFiles finds workspace-based agent artifacts',
    () async {
      final tempRoot = await Directory.systemTemp.createTemp(
        'webview_debug_page_test',
      );
      addTearDown(() async {
        if (await tempRoot.exists()) {
          await tempRoot.delete(recursive: true);
        }
      });

      final artifactRoot = Directory(
        '${tempRoot.path}/agent/workspaces/.default/artifacts',
      );
      await artifactRoot.create(recursive: true);
      final artifactFile = File('${artifactRoot.path}/sample-artifact.html');
      await artifactFile.writeAsString('<div>Sample artifact</div>');

      final files = await discoverWebviewDebugArtifactFiles(
        Directory('${tempRoot.path}/agent'),
      );

      expect(files.map((file) => file.name), contains('sample-artifact.html'));
    },
  );

  test('artifact replay truncates raw selected html by target length', () {
    const artifactContent = '<html><body>artifact</body></html>';

    final selected = resolveWebviewDebugReplaySource(
      artifactContent: artifactContent,
      targetLength: 12,
    );

    expect(selected, artifactContent.substring(0, 12));
  });

  test('artifact replay returns full html when target length exceeds content',
      () {
    const artifactContent = '<html><body>artifact</body></html>';

    final selected = resolveWebviewDebugReplaySource(
      artifactContent: artifactContent,
      targetLength: 9999,
    );

    expect(selected, artifactContent);
  });

  test('resolveWebviewDebugReplayTargetLength clamps into supported range', () {
    expect(resolveWebviewDebugReplayTargetLength(-50, 1200), 0);
    expect(resolveWebviewDebugReplayTargetLength(1200, 1200), 1200);
    expect(resolveWebviewDebugReplayTargetLength(50000, 1200), 1200);
  });

  test(
      'resolveStreamingInterval divides total playback duration by chunk count',
      () {
    expect(
      resolveWebviewDebugStreamingInterval(
        totalPlaybackDuration: const Duration(seconds: 24),
        chunkCount: 8,
      ),
      const Duration(seconds: 3),
    );
    expect(
      resolveWebviewDebugStreamingInterval(
        totalPlaybackDuration: const Duration(seconds: 5),
        chunkCount: 8,
      ),
      const Duration(milliseconds: 625),
    );
  });

  testWidgets('fixed clock banner stays visible while the page scrolls',
      (tester) async {
    // Widget tests use a fake clock. Prepare real files before pumping frames.
    final tempRoot = Directory.systemTemp.createTempSync(
      'webview_debug_page_clock_test',
    );
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
      if (tempRoot.existsSync()) {
        tempRoot.deleteSync(recursive: true);
      }
    });

    final artifactRoot = Directory(
      '${tempRoot.path}/agent/workspaces/.default/artifacts',
    );
    artifactRoot.createSync(recursive: true);
    File('${artifactRoot.path}/sample-artifact.html').writeAsStringSync(
      '<div>${List.filled(400, 'artifact body').join(' ')}</div>',
    );

    await tester.binding.setSurfaceSize(const Size(390, 500));

    final fixedTime = DateTime(2026, 6, 16, 16, 13, 24, 421);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: WebviewDebugPage(
          appSupportDirectoryProvider: () async => tempRoot,
          nowProvider: () => fixedTime,
          enableLiveClock: false,
        ),
      ),
    );

    // Directory enumeration and file reads need real event-loop turns.
    for (var i = 0; i < 100 && find.byType(ListView).evaluate().isEmpty; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump();
    }
    expect(find.byType(ListView), findsOneWidget);
    expect(find.textContaining('sample-artifact.html'), findsOneWidget);
    expect(find.textContaining(tempRoot.path), findsNothing);

    final clockBanner = find.byKey(const Key('webview-debug-clock-banner'));
    expect(clockBanner, findsOneWidget);
    expect(find.text('16:13:24.421'), findsOneWidget);

    final initialTop = tester.getTopLeft(clockBanner).dy;

    await tester.drag(find.byType(ListView), const Offset(0, -280));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 200));

    expect(clockBanner, findsOneWidget);
    expect(tester.getTopLeft(clockBanner).dy, initialTop);
  });
}
