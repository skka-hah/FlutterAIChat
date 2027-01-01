import 'dart:convert';
import 'dart:io';

import 'package:ai_chat/models/artifact/application_display.dart';
import 'package:ai_chat/models/artifact/application_runtime.dart';
import 'package:ai_chat/models/artifact/artifact_turn_projection.dart';
import 'package:ai_chat/models/artifact/artifact_type.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/pages/application_page.dart';
import 'package:ai_chat/providers/chat_collection_providers.dart';
import 'package:ai_chat/providers/chat_dependency_providers.dart';
import 'package:ai_chat/providers/composer_draft_providers.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/application/application_snapshot_service.dart';
import 'package:ai_chat/services/attachments/chat_attachment_storage_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_root_service.dart';
import 'package:ai_chat/storage/web_chat_storage.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../helpers/fake_webview_platform.dart';

void main() {
  const instanceId = '0123456789abcdef0123456789abcdef';
  const sourcePath = '/workspaces/.default/artifacts/demo.html';

  Future<
      ({
        ProviderContainer container,
        FakeWebViewPlatform platform,
        ArtifactTurnProjection projection,
      })> pumpLiveApplication(
    WidgetTester tester, {
    ApplicationDisplayMode displayMode = ApplicationDisplayMode.utility,
    ApplicationOrientation orientation = ApplicationOrientation.auto,
    ApplicationRuntime runtime = ApplicationRuntime.html,
    String title = '离线小游戏',
    String htmlSource = '<div>Hello App</div>',
    double textScale = 1,
    ApplicationSnapshotService? snapshotService,
  }) async {
    final platform = FakeWebViewPlatform();
    WebViewPlatform.instance = platform;

    final tempDir = (await tester
        .runAsync(() => Directory.systemTemp.createTemp('app-page-test-')))!;
    addTearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });
    final rootDir = Directory(p.join(tempDir.path, 'agent'));
    final file = File(p.join(rootDir.path, sourcePath.substring(1)));
    await tester.runAsync(() async {
      await file.parent.create(recursive: true);
      await file.writeAsString(htmlSource);
    });
    final stat = (await tester.runAsync(() => file.stat()))!;
    final bytes = utf8.encode(htmlSource);

    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final settings = AppSettingsRepository(
      prefs,
      localDefaultsLoader: () async => null,
    );
    final history = WebChatStorage.inMemory();
    final group = ChatGroup(title: '应用测试会话');
    final groupId = group.id = await history.insertGroup(group);
    final messageId = await history.insertMessage(
      ChatMessage(
        role: MessageRole.assistant,
        text: 'Saved',
        timestamp: DateTime(2026, 5, 1),
        contentType: MessageContentType.toolResult,
        status: MessageStatus.completed,
        payloadJson: ToolResult(
          toolName: 'create_application',
          status: ToolExecutionStatus.success,
          data: {
            'artifactId': 'demo-app',
            'title': title,
            'type': 'html',
            'instanceId': instanceId,
            'runtime': runtime.wireValue,
            'display': displayMode.wireValue,
            'orientation': orientation.wireValue,
            'sourcePath': sourcePath,
            'uses': const ['chat'],
            'fileVersion': {
              'sizeBytes': bytes.length,
              'modifiedAtMillis': stat.modified.millisecondsSinceEpoch,
            },
          },
        ).toJson(),
      ),
      groupId,
    );

    final projection = ArtifactTurnProjection(
      artifactId: 'demo-app',
      turnId: '${groupId}_$messageId',
      groupId: groupId,
      instanceId: instanceId,
      applicationRuntime: runtime,
      applicationDisplayMode: displayMode,
      applicationOrientation: orientation,
      title: title,
      type: ArtifactType.html,
      sourcePath: sourcePath,
      source: null,
      sourceMessageId: messageId,
      createdAt: DateTime(2026, 5, 1),
      updatedAt: DateTime(2026, 5, 1),
    );

    final attachmentStorage = ChatAttachmentStorageService(
      resolveRootDirectory: () async => rootDir,
    );
    final container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(history),
      sharedPreferencesProvider.overrideWithValue(prefs),
      appSettingsRepositoryProvider.overrideWithValue(settings),
      chatAttachmentStorageServiceProvider.overrideWithValue(attachmentStorage),
      fileToolRootServiceProvider
          .overrideWithValue(FileToolRootService(rootDirectory: rootDir)),
    ]);
    addTearDown(container.dispose);
    container.read(currentGroupProvider.notifier).state = group;

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              disableAnimations: true,
              textScaler: TextScaler.linear(textScale),
            ),
            child: child!,
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => ApplicationPage(
                      projection: projection,
                      snapshotService: snapshotService,
                    ),
                  ),
                ),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    for (var i = 0; i < 200 && platform.controllers.isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      await tester.runAsync(() => pumpEventQueue());
    }
    await tester.pump();
    expect(platform.controllers, hasLength(1));
    return (
      container: container,
      platform: platform,
      projection: projection,
    );
  }

  String sessionTokenFrom(FakePlatformWebViewController controller) {
    final html = controller.loadedHtmlStrings.last;
    final match = RegExp(r'const session = "([^"]+)"').firstMatch(html);
    expect(match, isNotNull);
    return match!.group(1)!;
  }

  void sendBridgeEvent(
    FakePlatformWebViewController controller,
    Map<String, Object?> request,
  ) {
    final token = sessionTokenFrom(controller);
    controller.javaScriptChannels['ApplicationBridge']!.onMessageReceived(
      JavaScriptMessage(
        message: jsonEncode({'session': token, 'request': request}),
      ),
    );
  }

  testWidgets(
      'unavailable application offers retry and back in a short viewport',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 208);
    addTearDown(tester.view.reset);
    final projection = ArtifactTurnProjection(
      artifactId: 'artifact-1',
      turnId: 'turn-1',
      instanceId: 'offline-example',
      title: '本月销售趋势与产品增长率分析',
      type: ArtifactType.html,
      sourcePath: '/workspaces/auto/applications/sales.html',
      source: null,
      createdAt: DateTime(2026, 4),
      updatedAt: DateTime(2026, 4),
    );
    await tester.pumpWidget(ProviderScope(
      overrides: [
        databaseProvider.overrideWith((ref) => throw StateError('unavailable')),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            disableAnimations: true,
            textScaler: const TextScaler.linear(2),
          ),
          child: child!,
        ),
        home: Scaffold(
            body: Builder(
                builder: (context) => TextButton(
                      onPressed: () =>
                          Navigator.of(context).push(MaterialPageRoute<void>(
                        builder: (_) => ApplicationPage(projection: projection),
                      )),
                      child: const Text('打开'),
                    ))),
      ),
    ));
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('查看源码'), findsNothing);
    expect(find.textContaining('暂时无法打开'), findsOneWidget);
    final retry = find.text('重试');
    await tester.ensureVisible(retry);
    await tester.pumpAndSettle();
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(find.textContaining('暂时无法打开'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('打开'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'immersive application renders floating capsule without AppBar and exits cleanly',
      (tester) async {
    final orientationCalls = <List<String>>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemChrome.setPreferredOrientations') {
        orientationCalls.add((call.arguments as List).cast<String>());
      }
      return null;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });

    final env = await pumpLiveApplication(
      tester,
      displayMode: ApplicationDisplayMode.immersive,
      orientation: ApplicationOrientation.landscape,
    );
    final controller = env.platform.controllers.single;
    sendBridgeEvent(controller, {'event': 'ready'});
    await tester.pumpAndSettle();

    expect(find.byType(AppBar), findsNothing);
    expect(
      find.byKey(const Key('application-immersive-capsule')),
      findsOneWidget,
    );
    expect(
      tester.getSize(find.byTooltip('更多操作')).shortestSide,
      greaterThanOrEqualTo(44),
    );
    expect(
      tester.getSize(find.byTooltip('退出应用')).shortestSide,
      greaterThanOrEqualTo(44),
    );
    expect(
      orientationCalls.last,
      containsAll([
        'DeviceOrientation.landscapeLeft',
        'DeviceOrientation.landscapeRight',
      ]),
    );

    final webViewElement = tester.element(find.byType(WebViewWidget));

    // Toggle source view from immersive menu -> AppBar appears with copy button.
    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('查看源码'));
    await tester.pumpAndSettle();
    expect(find.byType(AppBar), findsOneWidget);
    expect(find.byTooltip('复制源码'), findsOneWidget);
    expect(orientationCalls.last, isEmpty);

    // Return to immersive view without remounting the live WebView.
    await tester.tap(find.byTooltip('返回应用'));
    await tester.pumpAndSettle();
    expect(find.byType(AppBar), findsNothing);
    expect(tester.element(find.byType(WebViewWidget)), same(webViewElement));

    // Exit cleanly via capsule close button and restore orientations.
    await tester.tap(find.byTooltip('退出应用'));
    await tester.pumpAndSettle();
    expect(find.text('打开'), findsOneWidget);
    expect(orientationCalls.last, isEmpty);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets(
      'runtime error shows sanitized detail and fix action appends draft without sending',
      (tester) async {
    final env = await pumpLiveApplication(tester);
    final controller = env.platform.controllers.single;
    final draft = env.container.read(activeComposerDraftProvider);
    draft.text.text = '已有问题';
    draft.document.setPlainText('已有问题');

    sendBridgeEvent(controller, {'event': 'ready'});
    await tester.pumpAndSettle();

    sendBridgeEvent(controller, {
      'event': 'error',
      'kind': 'error',
      'message':
          'TypeError: Cannot read properties of undefined at /data/private/secret.js',
      'line': 42,
      'column': 7,
    });
    await tester.pumpAndSettle();

    expect(
      find.byKey(const Key('application-runtime-error-banner')),
      findsOneWidget,
    );
    expect(find.text('运行遇到错误'), findsOneWidget);
    expect(find.textContaining('TypeError: Cannot read properties'),
        findsOneWidget);
    expect(find.textContaining('/data/private'), findsNothing);
    expect(find.byType(WebViewWidget), findsOneWidget);

    await tester.tap(find.text('让助手修复'));
    await tester.pumpAndSettle();

    expect(find.text('打开'), findsOneWidget);
    expect(draft.text.text, startsWith('已有问题\n'));
    expect(draft.text.text, contains('离线小游戏'));
    expect(draft.text.text, contains(sourcePath));
    expect(draft.text.text, contains('第 42 行第 7 列'));
    expect(draft.text.text, contains('TypeError: Cannot read properties'));
    expect(draft.text.text, isNot(contains('/data/private')));
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets(
      'more menu edit with assistant appends prompt without overwriting existing draft',
      (tester) async {
    final env = await pumpLiveApplication(tester);
    final controller = env.platform.controllers.single;
    final draft = env.container.read(activeComposerDraftProvider);
    draft.text.text = '保留这段草稿';
    draft.document.setPlainText('保留这段草稿');

    sendBridgeEvent(controller, {'event': 'ready'});
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('让助手修改'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();

    expect(find.text('打开'), findsOneWidget);
    expect(
      draft.text.text,
      '保留这段草稿\n请帮我优化应用「离线小游戏」（$sourcePath）：',
    );
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets(
      'startup runtime error shows sanitized detail card with fix and retry',
      (tester) async {
    final env = await pumpLiveApplication(tester);
    final controller = env.platform.controllers.single;
    final draft = env.container.read(activeComposerDraftProvider);

    sendBridgeEvent(controller, {
      'event': 'error',
      'kind': 'unhandledrejection',
      'message': 'ReferenceError: foo is not defined',
      'line': 9,
      'column': 3,
    });
    await tester.pumpAndSettle();

    expect(find.textContaining('应用脚本运行出错'), findsOneWidget);
    expect(
      find.text('ReferenceError: foo is not defined (L9:3)'),
      findsOneWidget,
    );
    expect(find.text('重试'), findsOneWidget);
    expect(find.text('让助手修复'), findsOneWidget);

    await tester.tap(find.text('让助手修复'));
    await tester.pumpAndSettle();

    expect(find.text('打开'), findsOneWidget);
    expect(draft.text.text, contains('ReferenceError: foo is not defined'));
    expect(draft.text.text, contains('第 9 行第 3 列'));
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets(
      'dragging capsule clears top-right inset and edit attaches persisted snapshot',
      (tester) async {
    final fakeJpeg = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10]);
    final env = await pumpLiveApplication(
      tester,
      displayMode: ApplicationDisplayMode.immersive,
      snapshotService: ApplicationSnapshotService(
        captureBytes: ({int? webViewIdentifier}) async => fakeJpeg,
      ),
    );
    final controller = env.platform.controllers.single;
    final draft = env.container.read(activeComposerDraftProvider);

    sendBridgeEvent(controller, {'event': 'ready'});
    await tester.pumpAndSettle();

    final capsule = find.byKey(const Key('application-immersive-capsule'));
    expect(capsule, findsOneWidget);
    await tester.drag(capsule, const Offset(-520, 80));
    await tester.pumpAndSettle();
    expect(
      controller.runJavaScriptCalls.any(
        (s) =>
            s.contains('__setArtifactSafeArea') &&
            s.contains('"capsuleWidth":0.0') &&
            s.contains('"capsuleHeight":0.0'),
      ),
      isTrue,
    );

    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('让助手修改'));
    await tester.pump();

    final inspectCall = controller.runJavaScriptCalls.lastWhere(
      (s) => s.contains('__inspectArtifact'),
    );
    final match = RegExp(r'__inspectArtifact\?\.\("[^"]+","([^"]+)",')
        .firstMatch(inspectCall);
    expect(match, isNotNull);
    sendBridgeEvent(controller, {
      'event': 'inspectResult',
      'requestId': match!.group(1),
      'report': {
        'viewportWidth': 390,
        'viewportHeight': 844,
        'isBlank': false,
        'canvasCount': 1,
        'webglActive': true,
        'interactiveCount': 2,
        'issues': [
          {
            'kind': 'capsule_overlap',
            'label': '音量',
            'tag': 'button',
            'rect': {'x': 290, 'y': 50, 'w': 44, 'h': 44},
            'detail': 'Overlaps host floating capsule',
          },
        ],
        'controls': [],
        'consoleErrors': [],
        'textExcerpt': 'Neon Orbit',
      },
    });
    for (var i = 0; i < 200 && draft.text.text.isEmpty; i++) {
      await tester.runAsync(() => pumpEventQueue());
      await tester.pump(const Duration(milliseconds: 20));
    }
    await tester.pumpAndSettle();

    final attachments = env.container.read(composerAttachmentsProvider);
    expect(attachments, hasLength(1));
    expect(
      attachments.single.localPath,
      matches(r'^/workspaces/\.default/attachments/persisted/[^/]+\.jpg$'),
    );
    expect(draft.text.text, contains('screenshot'));
    expect(draft.text.text, contains('音量'));
    expect(draft.text.text, contains(sourcePath));
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets(
      'edit and fix refuse to mutate composer when current conversation changed',
      (tester) async {
    final env = await pumpLiveApplication(tester);
    final controller = env.platform.controllers.single;
    sendBridgeEvent(controller, {'event': 'ready'});
    await tester.pumpAndSettle();

    // Switch active conversation away from the application's owning group.
    final unrelated = ChatGroup(id: 999, title: '无关会话');
    env.container.read(currentGroupProvider.notifier).state = unrelated;
    final unrelatedDraft = env.container.read(activeComposerDraftProvider);
    expect(unrelatedDraft.text.text, isEmpty);

    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('让助手修改'));
    await tester.pumpAndSettle();

    expect(unrelatedDraft.text.text, isEmpty);
    expect(find.text('原对话已切换，请返回该应用所属对话后重试'), findsOneWidget);

    sendBridgeEvent(controller, {
      'event': 'error',
      'kind': 'error',
      'message': 'Boom',
      'line': 1,
      'column': 1,
    });
    await tester.pumpAndSettle();
    await tester.tap(find.text('让助手修复'));
    await tester.pumpAndSettle();

    expect(unrelatedDraft.text.text, isEmpty);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}
