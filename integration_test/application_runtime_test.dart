import 'dart:convert';
import 'dart:io';

import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/pages/application_page.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/artifact_repository.dart';
import 'package:ai_chat/services/application/application_react_compiler.dart';
import 'package:ai_chat/services/artifact/artifact_file_storage_service.dart';
import 'package:ai_chat/services/conversation_files.dart';
import 'package:ai_chat/services/file_tools/file_tool_root_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_session_guard.dart';
import 'package:ai_chat/services/file_tools/file_tool_write_service.dart';
import 'package:ai_chat/storage/web_chat_storage.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/handlers/artifact_source_publisher.dart';
import 'package:ai_chat/tools/handlers/create_application_tool_handler.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webview_flutter/webview_flutter.dart';

import 'fixtures/application_immersive_game_verify.dart';

/// Runs in the actual mobile WebView with synthetic conversation and file data.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
      'sandbox, SDK round trip, reopening, cancellation and draft return',
      (tester) async {
    await recordApplicationVerifyLog('START html_application_runtime',
        reset: true);
    try {
    final temp = await Directory.systemTemp.createTemp('application-runtime-');
    addTearDown(() => temp.delete(recursive: true));
    final root =
        FileToolRootService(rootDirectory: Directory('${temp.path}/agent'));
    const path = '/workspaces/shared/artifacts/notes.html';
    final file = root.resolveFile(path.substring(1));
    await file.parent.create(recursive: true);
    await file.writeAsString(r'''
      <button>带回对话</button><script>
      const ready = (async () => {
        if (!artifact.has('chat')) throw Error('missing draft access');
        for (const name of ['share', 'device', 'shell', 'host', 'dsh']) {
          if (artifact.has(name) || artifact[name]) throw Error('unexpected module');
        }
        let blocked = false;
        try { localStorage.setItem('test','forbidden'); } catch (_) { blocked = true; }
        if (!blocked) throw Error('shared origin');
        const count = (await artifact.storage.get('count') || 0) + 1;
        await artifact.storage.set('count',count);
        return '第' + await artifact.storage.get('count') + '次打开';
      })();
      addEventListener('message', async e => {
        if (e.data === 'submit') await artifact.chat.attach({text:await ready});
      });
      </script>
    ''');
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final storage = WebChatStorage(prefs);
    final id = await storage
        .insertGroup(ChatGroup(title: '测试', workspaceId: 'shared'));
    await storage.insertMessage(
        ChatMessage(
          text: '',
          role: MessageRole.assistant,
          status: MessageStatus.completed,
          contentType: MessageContentType.toolResult,
          payloadJson: const {
            'toolName': 'create_application',
            'status': 'success',
            'data': {
              'artifactId': 'notes',
              'type': 'html',
              'title': '笔记',
              'sourcePath': path,
              'instanceId': '0123456789abcdef0123456789abcdef',
              // Unsupported declarations in a saved result grant no host access.
              'uses': ['chat', 'device', 'shell', 'host', 'dsh'],
            },
          },
        ),
        id);
    final projection =
        (await loadConversationFiles(storage, id)).single.application!;
    expect(projection.uses, ['chat']);
    final container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(storage),
      fileToolRootServiceProvider.overrideWithValue(root),
      appSettingsRepositoryProvider
          .overrideWithValue(AppSettingsRepository(prefs)),
    ]);
    addTearDown(container.dispose);
    container.read(currentGroupProvider.notifier).state =
        await storage.getGroupById(id);
    final draft = container.read(activeComposerDraftProvider);
    draft.text.text = '原草稿';
    draft.document.setPlainText(draft.text.text);
    draft.document.insertCommand('/demo');
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
              body: Center(
                  child: Builder(
                      builder: (context) => TextButton(
                          onPressed: () => Navigator.push(
                              context,
                              MaterialPageRoute<void>(
                                  builder: (_) =>
                                      ApplicationPage(projection: projection))),
                          child: const Text('打开应用')))))),
    ));
    await tester.pumpAndSettle();
    Future<void> waitFor(Finder finder) async {
      for (int n = 0; n < 130 && finder.evaluate().isEmpty; n++) {
        await tester.pump(const Duration(milliseconds: 100));
        if (find.text('重试').evaluate().isNotEmpty) break;
      }
      expect(finder, findsOneWidget);
      await tester.pumpAndSettle();
    }

    for (int count = 1; count <= 2; count++) {
      expect(WidgetsBinding.instance.lifecycleState, AppLifecycleState.resumed,
          reason: 'The test requires a foreground, unlocked emulator.');
      await tester.tap(find.text('打开应用'));
      await waitFor(find.byTooltip('查看源码'));
      final view = find.byType(WebViewWidget);
      expect(view, findsOneWidget,
          reason: tester
              .widgetList<Text>(find.byType(Text))
              .map((text) => text.data)
              .join(' '));
      await tester.tap(view, warnIfMissed: false);
      final platform = tester.widget<WebViewWidget>(view).platform;
      await platform.params.controller.runJavaScript(
          "document.querySelector('iframe').contentWindow.postMessage('submit','*');");
      await waitFor(find.text('加入草稿'));
      expect(find.text('第$count次打开'), findsOneWidget);
      expect(draft.text.text, '原草稿');
      await tester.tap(find.text(count == 1 ? '取消' : '加入草稿'));
      await tester.pumpAndSettle();
      if (count == 1) {
        expect(draft.text.text, '原草稿');
        await tester.pageBack();
        await tester.pumpAndSettle();
      }
    }
    expect(find.text('打开应用'), findsOneWidget);
    expect(draft.text.text, '原草稿\n第2次打开');
    expect(draft.document.nodes, isNotEmpty);
    expect((await loadConversationFiles(storage, id)), hasLength(1));
    await recordApplicationVerifyLog('PASS html_application_runtime');

    // Flutter resets lifecycle state between test cases, while the device
    // stays in the foreground. Continue on this same actual app launch.
    final failures = <String>[];
    for (final (name, fn) in [
      ('react_application_runtime', () => _verifyReactApplication(tester)),
      ('three_application_runtime', () => _verifyThreeApplication(tester)),
      (
        'immersive_react_three_game',
        () => verifyImmersiveReactThreeGame(tester)
      ),
    ]) {
      await recordApplicationVerifyLog('START $name');
      try {
        await fn();
        await recordApplicationVerifyLog('PASS $name');
      } catch (error, stack) {
        failures.add('$name: $error');
        await recordApplicationVerifyLog('FAIL $name: $error\n$stack');
      }
    }
    if (failures.isNotEmpty) {
      fail(failures.join('\n'));
    }
    await recordApplicationVerifyLog('ALL_APPLICATION_RUNTIME_PASSED');
    } catch (error, stack) {
      await recordApplicationVerifyLog('FAIL suite: $error\n$stack');
      rethrow;
    }
  });
}

Future<void> _verifyReactApplication(WidgetTester tester) async {
  final temp = await Directory.systemTemp.createTemp('react-runtime-');
  addTearDown(() => temp.delete(recursive: true));
  final root =
      FileToolRootService(rootDirectory: Directory('${temp.path}/agent'));
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final storage = WebChatStorage(prefs);
  final group = await storage.insertGroup(ChatGroup(title: '测试 React'));
  final publisher = ArtifactSourcePublisher(
    artifactRepository: ArtifactRepository(storage),
    fileStorageService:
        ArtifactFileStorageService(rootDirectory: root.rootDirectory),
  );
  final creator = CreateApplicationToolHandler(
    publisher: publisher,
    availableModules: () async => {'chat', 'storage'},
  );
  final compileWatch = Stopwatch()..start();
  final result = await creator.execute(ToolExecutionContext(
    groupId: group,
    toolName: creator.definition.name,
    arguments: const {
      'id': 'react-notes',
      'title': '记录筛选',
      'uses': ['chat'],
      'runtime': 'react',
      'source': _reactSource,
    },
    history: const [],
    now: DateTime.now(),
  ));
  debugPrint(
      'React application compile: ${compileWatch.elapsedMilliseconds} ms');
  expect(result.errorMessage, isNull, reason: result.data.toString());
  await storage.insertMessage(
      ChatMessage(
        text: '',
        role: MessageRole.assistant,
        status: MessageStatus.completed,
        contentType: MessageContentType.toolResult,
        payloadJson: result.toJson(),
      ),
      group);
  final entry = (await loadConversationFiles(storage, group)).single;
  final projection = entry.application!;
  final container = ProviderContainer(overrides: [
    databaseProvider.overrideWithValue(storage),
    fileToolRootServiceProvider.overrideWithValue(root),
    appSettingsRepositoryProvider
        .overrideWithValue(AppSettingsRepository(prefs)),
  ]);
  addTearDown(container.dispose);
  container.read(currentGroupProvider.notifier).state =
      await storage.getGroupById(group);
  await tester.pumpWidget(UncontrolledProviderScope(
    container: container,
    child: MaterialApp(
        key: const ValueKey('react-app-host'),
        theme: AppTheme.light(),
        home: Builder(
          builder: (context) => Scaffold(
              body: Center(
                  child: TextButton(
            child: const Text('打开 React'),
            onPressed: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => ApplicationPage(projection: projection),
                )),
          ))),
        )),
  ));

  Future<void> openAndCheck(String action, String expected) async {
    expect(WidgetsBinding.instance.lifecycleState, AppLifecycleState.resumed);
    final openWatch = Stopwatch()..start();
    await tester.tap(find.text('打开 React'));
    final ready = find.byTooltip('查看源码');
    for (int n = 0; n < 150 && ready.evaluate().isEmpty; n++) {
      await tester.pump(const Duration(milliseconds: 100));
      if (find.text('重试').evaluate().isNotEmpty) break;
    }
    final visibleText = tester
        .widgetList<Text>(find.byType(Text))
        .map((text) => text.data)
        .join(' ');
    expect(ready, findsOneWidget, reason: visibleText);
    final view = find.byType(WebViewWidget);
    expect(view, findsOneWidget, reason: visibleText);
    await tester.pumpAndSettle();
    debugPrint(
        'React application first paint: ${openWatch.elapsedMilliseconds} ms');
    await tester.tap(view, warnIfMissed: false);
    await tester
        .widget<WebViewWidget>(view)
        .platform
        .params
        .controller
        .runJavaScript(
            "document.querySelector('iframe').contentWindow.postMessage('$action','*');");
    for (int n = 0; n < 65 && find.text(expected).evaluate().isEmpty; n++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text(expected), findsOneWidget);
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('打开 React'), findsOneWidget);
  }

  await openAndCheck('add', '记录 2 条，匹配 梨');
  final guard = FileToolSessionGuard();
  final path = entry.agentPath!;
  final file = root.resolveFile(path.substring(1));
  guard.markRead(
      filePath: path, version: guard.snapshotForStat(await file.stat()));
  final writer = FileToolWriteService(rootService: root, sessionGuard: guard);
  Future<void> edit(String replacement) async {
    final editWatch = Stopwatch()..start();
    final outcome = await writer.editFile(
      relativePath: path,
      oldString: "'记录 '",
      newString: replacement,
      replaceAll: false,
      validate: (path, previous, source) =>
          publisher.prepareApplicationWrite(group, path, previous, source),
    );
    await storage.insertMessage(
        ChatMessage(
          text: '',
          role: MessageRole.assistant,
          status: MessageStatus.completed,
          contentType: MessageContentType.toolResult,
          payloadJson: {
            'toolName': 'Edit',
            'status': 'success',
            'data': outcome.toJson()
          },
        ),
        group);
    debugPrint('React application edit: ${editWatch.elapsedMilliseconds} ms');
  }

  await expectLater(
      edit('() => ['), throwsA(isA<ApplicationReactCompileException>()));
  expect(await file.readAsString(), _reactSource);
  await openAndCheck('inspect', '记录 2 条，匹配 梨');
  await edit("'已有 '");
  await openAndCheck('inspect', '已有 2 条，匹配 梨');
  for (final invalid in ["import 'unknown';", "import('react');"]) {
    await expectLater(
        compileApplicationReact(invalid),
        throwsA(
          isA<ApplicationReactCompileException>()
              .having((e) => e.line, 'line', 1),
        ));
  }
  debugPrint('React application runtime passed');
}

Future<void> _verifyThreeApplication(WidgetTester tester) async {
  final temp = await Directory.systemTemp.createTemp('three-runtime-');
  addTearDown(() => temp.delete(recursive: true));
  final root =
      FileToolRootService(rootDirectory: Directory('${temp.path}/agent'));
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final storage = WebChatStorage(prefs);
  final group = await storage.insertGroup(ChatGroup(title: '测试 3D'));
  final creator = CreateApplicationToolHandler(
    publisher: ArtifactSourcePublisher(
        artifactRepository: ArtifactRepository(storage),
        fileStorageService:
            ArtifactFileStorageService(rootDirectory: root.rootDirectory)),
    availableModules: () async => {'storage'},
  );
  for (final (id, title, available) in [
    ('parts', '打开部件', true),
    ('parts-static', '打开静态部件', false),
  ]) {
    final result = await creator.execute(ToolExecutionContext(
      groupId: group,
      toolName: creator.definition.name,
      history: const [],
      now: DateTime.now(),
      arguments: {
        'id': id,
        'title': title,
        'uses': [],
        'runtime': 'three',
        'source': _threeSource.replaceFirst('/* webgl availability */',
            available ? '' : 'canvas.getContext = () => null;'),
      },
    ));
    expect(result.errorMessage, isNull, reason: result.data.toString());
    expect(result.data['runtime'], 'three-0.180.0');
    await storage.insertMessage(
        ChatMessage(
            text: '',
            role: MessageRole.assistant,
            status: MessageStatus.completed,
            contentType: MessageContentType.toolResult,
            payloadJson: result.toJson()),
        group);
  }
  final files = await loadConversationFiles(storage, group);
  final container = ProviderContainer(overrides: [
    databaseProvider.overrideWithValue(storage),
    fileToolRootServiceProvider.overrideWithValue(root),
    appSettingsRepositoryProvider
        .overrideWithValue(AppSettingsRepository(prefs)),
  ]);
  addTearDown(container.dispose);
  container.read(currentGroupProvider.notifier).state =
      await storage.getGroupById(group);
  await tester.pumpWidget(UncontrolledProviderScope(
    container: container,
    child: MaterialApp(
        key: const ValueKey('three-app-host'),
        theme: AppTheme.light(),
        home: Builder(
          builder: (context) => Scaffold(
              body: Column(children: [
            for (final file in files)
              TextButton(
                child: Text(file.application!.title),
                onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) =>
                          ApplicationPage(projection: file.application!),
                    )),
              ),
          ])),
        )),
  ));

  Future<WebViewController> open(String title) async {
    final watch = Stopwatch()..start();
    await tester.tap(find.text(title));
    final ready = find.byTooltip('查看源码');
    for (int n = 0; n < 150 && ready.evaluate().isEmpty; n++) {
      await tester.pump(const Duration(milliseconds: 100));
      if (find.text('重试').evaluate().isNotEmpty) break;
    }
    final view = find.byType(WebViewWidget);
    expect(view, findsOneWidget,
        reason: tester
            .widgetList<Text>(find.byType(Text))
            .map((text) => text.data)
            .join(' '));
    expect(ready, findsOneWidget);
    debugPrint(
        'Three.js $title content ready: ${watch.elapsedMilliseconds} ms');
    await tester.pumpAndSettle();
    final controller =
        tester.widget<WebViewWidget>(view).platform.params.controller;
    await controller.runJavaScript('''
      window.addEventListener('message', event => {
        if (event.source === document.getElementById('app').contentWindow && event.data.threeTestReport) {
          window.__threeTestReport = event.data.threeTestReport;
        }
      });''');
    return WebViewController.fromPlatform(controller);
  }

  Future<Map<String, dynamic>> report(WebViewController controller,
      [String event = 'state']) async {
    await controller.runJavaScript('''
      window.__threeTestReport = null;
      document.getElementById('app').contentWindow.postMessage({threeTest: ${jsonEncode(event)}}, '*');
    ''');
    for (int retry = 0; retry < 50; retry++) {
      await tester.pump(const Duration(milliseconds: 50));
      final raw = await controller.runJavaScriptReturningResult(
          'JSON.stringify(window.__threeTestReport ?? null)');
      final decoded = jsonDecode(raw as String);
      final value = decoded is String ? jsonDecode(decoded) : decoded;
      if (value is Map<String, dynamic>) return value;
    }
    throw StateError('3D application did not report graphics state');
  }

  final live = await open('打开部件');
  final first = await report(live);
  expect(first['fallback'], isFalse);
  expect(first['frames'], greaterThan(0));
  final pixel = (first['pixel'] as List).cast<int>();
  expect(pixel[0], greaterThan(80));
  expect(pixel[0], greaterThan(pixel[2]));
  expect(pixel[3], 255);
  expect((await report(live))['frames'], first['frames']);

  final bounds = tester.getRect(find.byType(WebViewWidget));
  final touch = bounds.topLeft + Offset(bounds.width / 2, bounds.height / 4);
  await tester.dragFrom(touch, const Offset(52, 15));
  final rotated = await report(live);
  expect(rotated['position'], isNot(equals(first['position'])));
  final finger1 = await tester.startGesture(touch - const Offset(35, 0));
  final finger2 = await tester.startGesture(touch + const Offset(35, 0));
  await finger1.moveBy(const Offset(36, 20));
  await finger2.moveBy(const Offset(36, 20));
  await finger2.up();
  await finger1.up();
  final panned = await report(live);
  expect(panned['position'], isNot(equals(rotated['position'])));

  await report(live, 'zoom');
  final zoomed = await report(live);
  expect(zoomed['distance'], isNot(panned['distance']));

  await report(live, 'reset');
  final reset = await report(live);
  expect(reset['distance'], closeTo(first['distance'] as num, 0.001));
  expect(reset['position'], first['position']);
  final visible = find.byTooltip('查看源码');
  await tester.tap(visible);
  await tester.pumpAndSettle();
  final hidden = await report(live, 'invalidate');
  expect(hidden['frames'], reset['frames']);
  await tester.tap(find.byTooltip('返回应用'));
  await tester.pumpAndSettle();

  final lost = await report(live, 'lose');
  expect(lost['lost'], isTrue);
  expect((await report(live))['fallback'], isTrue);
  await tester.pageBack();
  await tester.pumpAndSettle();
  final reopened = await open('打开部件');
  expect((await report(reopened))['fallback'], isFalse);
  await tester.pageBack();
  await tester.pumpAndSettle();
  final fixed = await open('打开静态部件');
  final fallback = await report(fixed);
  expect(fallback['fallback'], isTrue);
  expect(fallback['frames'], 0);
  debugPrint(
      'Three.js application rendered, reset, paused, fell back and reopened');
}

const _threeSource = r'''
<style>
  .part { display:grid; height:52vh; min-height:180px; background:#f6f3eb }
  .part > * { grid-area:1/1; width:100%; height:100%; min-height:0; min-width:0 }
  canvas { display:block; touch-action:none }
</style>
<div class="part">
  <canvas id="part" aria-label="可旋转的端盖和底座"></canvas>
  <p id="fallback">端盖位于底座上方，中心孔与底座轴线重合。</p>
</div>
<button type="button" id="reset">复位视角</button>
<script>
const {THREE, mount} = window.artifact3d;
const canvas = document.getElementById('part');
const fallback = document.getElementById('fallback');
const resetButton = document.getElementById('reset');
/* webgl availability */
const camera = new THREE.PerspectiveCamera(45, 1, 0.1, 100);
camera.position.set(3, 2, 6);
const scene = new THREE.Scene();
scene.background = new THREE.Color(0xf6f3eb);
scene.add(new THREE.Mesh(new THREE.BoxGeometry(1.4, 1.4, 1.4), new THREE.MeshBasicMaterial({color:0xba3820})));
const base = new THREE.Mesh(new THREE.CylinderGeometry(1, 1, 0.28, 24), new THREE.MeshBasicMaterial({color:0x505d64}));
base.position.y = -1;
scene.add(base);
let frames = 0;
let pixel = [];
scene.onAfterRender = () => {
  frames++;
  const gl = canvas.getContext('webgl2');
  const center = new Uint8Array(4);
  gl.readPixels(Math.floor(gl.drawingBufferWidth/2), Math.floor(gl.drawingBufferHeight/2), 1, 1, gl.RGBA, gl.UNSIGNED_BYTE, center);
  pixel = Array.from(center);
};
const viewer = mount({canvas, scene, camera, resetButton, fallback, target:new THREE.Vector3()});
addEventListener('message', event => {
  if (event.source !== parent || !event.data.threeTest) return;
  switch (event.data.threeTest) {
    case 'zoom': canvas.dispatchEvent(new WheelEvent('wheel',{deltaY:-160,cancelable:true})); break;
    case 'reset': resetButton.click(); break;
    case 'invalidate': viewer.invalidate(); break;
    case 'lose': canvas.getContext('webgl2').getExtension('WEBGL_lose_context').loseContext(); break;
  }
  setTimeout(() => parent.postMessage({threeTestReport:{
    fallback: !fallback.hidden, frames, pixel,
    distance: camera.position.length(), position:camera.position.toArray(),
    lost: canvas.getContext('webgl2')?.isContextLost() ?? false,
  }}, '*'), 120);
});
</script>
''';

const _reactSource = r'''
import React, {useState} from 'react';
import {createRoot} from 'react-dom/client';
function Notes({stored}) {
  const [records, setRecords] = useState(stored ?? ['苹果']);
  const [query, setQuery] = useState('梨');
  const matching = records.filter(record => record.includes(query));
  const report = list => artifact.chat.attach({text: '记录 ' + list.length + ' 条，匹配 ' + list.filter(item => item.includes(query)).join('、')});
  async function add() {
    const updated = [...records, query];
    await artifact.storage.set('records', updated);
    setRecords(updated);
    await report(updated);
  }
  return <section>
    <label>筛选字词 <input value={query} onChange={event => setQuery(event.target.value)} /></label>
    <button id="add" type="button" onClick={add}>加入记录</button>
    <ul>{matching.map((item, index) => <li key={index}>{item}</li>)}</ul>
    <button id="inspect" onClick={() => report(records)}>带回结果</button>
  </section>;
}
artifact.storage.get('records').then(stored => {
  createRoot(document.getElementById('artifact-root')).render(<Notes stored={stored} />);
});
addEventListener('message', event => {
  if (event.source === parent && ['add', 'inspect'].includes(event.data)) {
    document.getElementById(event.data).click();
  }
});
''';
