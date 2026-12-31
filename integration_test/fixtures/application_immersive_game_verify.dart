import 'dart:convert';
import 'dart:io';

import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/pages/application_page.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/artifact_repository.dart';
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
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webview_flutter/webview_flutter.dart';

Future<void> recordApplicationVerifyLog(String line,
    {bool reset = false}) async {
  // ignore: avoid_print
  print(line);
  try {
    final dir = await getApplicationSupportDirectory();
    await dir.create(recursive: true);
    final file = File(p.join(dir.path, 'application_runtime_verify.log'));
    await file.writeAsString(
      '$line\n',
      mode: reset ? FileMode.write : FileMode.append,
      flush: true,
    );
  } catch (_) {}
}

/// Verifies composable React + Three.js multi-file immersive games, companion
/// module edits, and runtime error self-healing in a real mobile WebView.
Future<void> verifyImmersiveReactThreeGame(WidgetTester tester) async {
  await recordApplicationVerifyLog('START immersive_react_three_game');
  try {
    await _runImmersiveReactThreeGame(tester);
    await recordApplicationVerifyLog('PASS immersive_react_three_game');
  } catch (error, stack) {
    await recordApplicationVerifyLog(
        'FAIL immersive_react_three_game: $error\n$stack');
    rethrow;
  }
}

Future<void> _runImmersiveReactThreeGame(WidgetTester tester) async {
  final temp = await Directory.systemTemp.createTemp('react-three-runtime-');
  addTearDown(() => temp.delete(recursive: true));
  final root =
      FileToolRootService(rootDirectory: Directory('${temp.path}/agent'));
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final storage = WebChatStorage(prefs);
  final group = await storage.insertGroup(ChatGroup(title: '测试 3D 游戏'));
  final publisher = ArtifactSourcePublisher(
    artifactRepository: ArtifactRepository(storage),
    fileStorageService:
        ArtifactFileStorageService(rootDirectory: root.rootDirectory),
  );
  final creator = CreateApplicationToolHandler(
    publisher: publisher,
    availableModules: () async => {'storage', 'haptics'},
  );
  final compileWatch = Stopwatch()..start();
  final result = await creator.execute(ToolExecutionContext(
    groupId: group,
    toolName: creator.definition.name,
    arguments: const {
      'id': 'neon-orbit',
      'title': '星环突围',
      'uses': <String>[],
      'runtime': 'react-three',
      'display': 'immersive',
      'source': _reactThreeEntrySource,
      'files': {
        'engine.js': _reactThreeEngineSource,
        'config.json': '{"speed":1.6,"label":"STAGE 1"}',
      },
    },
    history: const [],
    now: DateTime.now(),
  ));
  await recordApplicationVerifyLog(
      'COMPILE_MS=${compileWatch.elapsedMilliseconds} runtime=${result.data['runtime']} display=${result.data['display']} modules=${(result.data['modulePaths'] as List?)?.length}');
  expect(result.errorMessage, isNull, reason: result.data.toString());
  expect(result.data['runtime'], 'react-18.3.1+three-0.180.0');
  expect(result.data['display'], 'immersive');
  final modulePaths = (result.data['modulePaths'] as List).cast<String>();
  expect(modulePaths, hasLength(2));
  await storage.insertMessage(
      ChatMessage(
        text: '',
        role: MessageRole.assistant,
        status: MessageStatus.completed,
        contentType: MessageContentType.toolResult,
        payloadJson: result.toJson(),
      ),
      group);

  final projection =
      (await loadConversationFiles(storage, group)).single.application!;
  final container = ProviderContainer(overrides: [
    databaseProvider.overrideWithValue(storage),
    fileToolRootServiceProvider.overrideWithValue(root),
    appSettingsRepositoryProvider
        .overrideWithValue(AppSettingsRepository(prefs)),
  ]);
  addTearDown(container.dispose);
  container.read(currentGroupProvider.notifier).state =
      await storage.getGroupById(group);
  final draft = container.read(activeComposerDraftProvider);
  await tester.pumpWidget(UncontrolledProviderScope(
    container: container,
    child: MaterialApp(
      key: const ValueKey('react-three-game-host'),
      theme: AppTheme.light(),
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: TextButton(
              child: const Text('打开 3D 游戏'),
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => ApplicationPage(projection: projection),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  ));

  Future<WebViewController> openGame() async {
    final watch = Stopwatch()..start();
    await tester.tap(find.text('打开 3D 游戏'));
    final exitBtn = find.byTooltip('退出应用');
    for (int n = 0; n < 150; n++) {
      await tester.pump(const Duration(milliseconds: 100));
      if (exitBtn.evaluate().isNotEmpty &&
          find.byType(WebViewWidget).evaluate().isNotEmpty &&
          find.bySemanticsLabel('正在打开应用').evaluate().isEmpty) {
        break;
      }
      if (find.text('重试').evaluate().isNotEmpty) break;
    }
    expect(find.byType(AppBar), findsNothing);
    expect(exitBtn, findsOneWidget);
    expect(find.byTooltip('更多操作'), findsOneWidget);
    await tester.pumpAndSettle();
    await recordApplicationVerifyLog('OPEN_READY_MS=${watch.elapsedMilliseconds}');
    final view = find.byType(WebViewWidget);
    final controller =
        tester.widget<WebViewWidget>(view).platform.params.controller;
    await controller.runJavaScript('''
      window.addEventListener('message', event => {
        if (event.source === document.getElementById('app').contentWindow && event.data.gameReport) {
          window.__gameReport = event.data.gameReport;
        }
      });''');
    return WebViewController.fromPlatform(controller);
  }

  Future<Map<String, dynamic>> queryGame(WebViewController controller,
      [String cmd = 'status']) async {
    await controller.runJavaScript('''
      window.__gameReport = null;
      document.getElementById('app').contentWindow.postMessage({gameCmd: ${jsonEncode(cmd)}}, '*');
    ''');
    for (int retry = 0; retry < 50; retry++) {
      await tester.pump(const Duration(milliseconds: 60));
      final raw = await controller.runJavaScriptReturningResult(
          'JSON.stringify(window.__gameReport ?? null)');
      final decoded = jsonDecode(raw as String);
      final value = decoded is String ? jsonDecode(decoded) : decoded;
      if (value is Map<String, dynamic>) return value;
    }
    throw StateError('Immersive React-Three app did not reply');
  }

  final live = await openGame();
  await tester.pump(const Duration(milliseconds: 300));
  final status = await queryGame(live);
  await recordApplicationVerifyLog('INITIAL_STATUS=${jsonEncode(status)}');
  expect(status['frames'], greaterThanOrEqualTo(2));
  expect(status['iconRendered'], isTrue);
  expect(status['label'], 'STAGE 1');
  expect(status['speed'], closeTo(1.6, 0.01));
  expect(status['savedScore'], 10);

  // Edit companion module engine.js and verify recompile preserves saved data.
  await tester.tap(find.byTooltip('退出应用'));
  await tester.pumpAndSettle();
  final enginePath =
      modulePaths.firstWhere((path) => path.endsWith('/engine.js'));
  final engineFile = root.resolveFile(enginePath.substring(1));
  final guard = FileToolSessionGuard()
    ..markRead(
      filePath: enginePath,
      version: FileToolSessionGuard().snapshotForStat(await engineFile.stat()),
    );
  final writer = FileToolWriteService(rootService: root, sessionGuard: guard);
  await writer.editFile(
    relativePath: enginePath,
    oldString: 'const BONUS = 10;',
    newString: 'const BONUS = 25;',
    replaceAll: false,
    validate: (path, previous, source) =>
        publisher.prepareApplicationWrite(group, path, previous, source),
  );

  final revised = await openGame();
  await tester.pump(const Duration(milliseconds: 300));
  final revisedStatus = await queryGame(revised);
  await recordApplicationVerifyLog('REVISED_STATUS=${jsonEncode(revisedStatus)}');
  expect(revisedStatus['bonus'], 25);
  expect(revisedStatus['savedScore'], 10);

  // Trigger a live runtime error and verify one-tap "让助手修复" fills draft.
  await revised.runJavaScript(
      "document.getElementById('app').contentWindow.postMessage({gameCmd:'boom'}, '*');");
  for (int n = 0; n < 50 && find.text('让助手修复').evaluate().isEmpty; n++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(find.text('让助手修复'), findsOneWidget);
  expect(find.textContaining('physics overflow'), findsOneWidget);
  await tester.tap(find.text('让助手修复'));
  await tester.pumpAndSettle();
  expect(find.text('打开 3D 游戏'), findsOneWidget);
  expect(draft.text.text, contains('星环突围'));
  expect(draft.text.text, contains('physics overflow'));
  await recordApplicationVerifyLog('FIX_DRAFT_VERIFIED=true');
}

const _reactThreeEngineSource = r'''
import * as THREE from 'three';
import { mountLoop } from 'artifact/3d';
import cfg from './config.json';

export const BONUS = 10;
export const CONFIG = cfg;

export function startScene(canvas, onTick, shouldBoom) {
  const scene = new THREE.Scene();
  scene.background = new THREE.Color(0x0b1020);
  scene.fog = new THREE.Fog(0x0b1020, 4, 16);
  const camera = new THREE.PerspectiveCamera(50, 1, 0.1, 40);
  camera.position.set(0, 1.5, 4.5);
  const light = new THREE.DirectionalLight(0xffffff, 1.4);
  light.position.set(3, 5, 4);
  scene.add(light, new THREE.AmbientLight(0x4060a0, 0.8));
  const mesh = new THREE.InstancedMesh(
    new THREE.BoxGeometry(0.6, 0.6, 0.6),
    new THREE.MeshStandardMaterial({ color: 0x38bdf8, roughness: 0.3 }),
    2,
  );
  const dummy = new THREE.Object3D();
  for (let i = 0; i < 2; i++) {
    dummy.position.set((i - 0.5) * 1.4, 0, 0);
    dummy.updateMatrix();
    mesh.setMatrixAt(i, dummy.matrix);
  }
  scene.add(mesh);
  return mountLoop({
    canvas,
    scene,
    camera,
    toneMapping: true,
    onFrame(dt) {
      if (shouldBoom()) {
        throw new Error('physics overflow');
      }
      mesh.rotation.y += dt * cfg.speed;
      onTick(dt);
    },
  });
}
''';

const _reactThreeEntrySource = r'''
import React, { useEffect, useRef, useState } from 'react';
import { createRoot } from 'react-dom/client';
import { Play } from 'lucide-react';
import { BONUS, CONFIG, startScene } from './engine.js';

function Game() {
  const canvasRef = useRef(null);
  const framesRef = useRef(0);
  const boomRef = useRef(false);
  const [savedScore, setSavedScore] = useState(0);

  useEffect(() => {
    let active = true;
    (async () => {
      let score = await artifact.storage.get('score');
      if (score == null) {
        score = BONUS;
        await artifact.storage.set('score', score);
      }
      if (active) setSavedScore(score);
    })();
    const loop = startScene(
      canvasRef.current,
      () => {
        framesRef.current += 1;
      },
      () => boomRef.current,
    );
    const onMsg = (event) => {
      if (event.source !== parent || !event.data?.gameCmd) return;
      if (event.data.gameCmd === 'boom') {
        boomRef.current = true;
        return;
      }
      const svg = document.querySelector('#hud svg');
      parent.postMessage({
        gameReport: {
          frames: framesRef.current,
          iconRendered: Boolean(svg && svg.childElementCount > 0),
          label: CONFIG.label,
          speed: CONFIG.speed,
          bonus: BONUS,
          savedScore: Number(document.getElementById('score').textContent),
        },
      }, '*');
    };
    window.addEventListener('message', onMsg);
    return () => {
      active = false;
      window.removeEventListener('message', onMsg);
      loop.dispose();
    };
  }, []);

  return (
    <div className="relative w-full h-full">
      <canvas ref={canvasRef} className="w-full h-full" />
      <div id="hud" className="absolute flex items-center gap-2" style={{ top: 'var(--app-safe-top)', left: '12px', color: '#fff' }}>
        <Play size={16} />
        <span id="score">{savedScore}</span>
      </div>
    </div>
  );
}

createRoot(document.getElementById('artifact-root')).render(<Game />);
''';
