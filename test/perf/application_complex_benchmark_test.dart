@Tags(['perf'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/models/artifact/application_authoring_progress.dart';
import 'package:ai_chat/models/artifact/application_display.dart';
import 'package:ai_chat/models/artifact/application_runtime.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/repositories/artifact_repository.dart';
import 'package:ai_chat/services/application/application_authoring_progress_parser.dart';
import 'package:ai_chat/services/application/application_react_compiler.dart';
import 'package:ai_chat/services/application/application_source_path.dart';
import 'package:ai_chat/services/application/application_store.dart';
import 'package:ai_chat/services/artifact/artifact_file_storage_service.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/handlers/artifact_source_publisher.dart';
import 'package:ai_chat/tools/handlers/create_application_tool_handler.dart';
import 'package:ai_chat/widgets/chat_blocks/artifact_authoring_loading.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../integration_test/fixtures/complex_applications/complex_application_fixture.dart';
import '../../integration_test/fixtures/complex_applications/neon_orbit_3d_game.dart';

bool _hasNode() {
  try {
    return Process.runSync('node', const ['--version']).exitCode == 0;
  } on ProcessException {
    return false;
  }
}

Future<Map<String, dynamic>> _runNodeJsonWithStdin(
  String script,
  Map<String, dynamic> input,
) async {
  final process = await Process.start('node', ['-e', script]);
  process.stdin.write(jsonEncode(input));
  await process.stdin.close();
  final stdoutFuture = process.stdout.transform(utf8.decoder).join();
  final stderrFuture = process.stderr.transform(utf8.decoder).join();
  final exitCode = await process.exitCode;
  final stdoutText = await stdoutFuture;
  final stderrText = await stderrFuture;
  if (exitCode != 0) {
    fail('Node script failed (exit $exitCode):\n'
        'STDOUT:\n$stdoutText\nSTDERR:\n$stderrText');
  }
  return jsonDecode(stdoutText.trim()) as Map<String, dynamic>;
}

const _nodeCompileScript = r'''
const fs = require('fs');
const vm = require('vm');
const input = JSON.parse(fs.readFileSync(0, 'utf8'));
const ctx = { globalThis: null, self: null, window: null, TextEncoder, console };
ctx.globalThis = ctx.self = ctx.window = ctx;
vm.createContext(ctx);
vm.runInContext(fs.readFileSync('assets/application/react/babel.min.js', 'utf8'), ctx);
vm.runInContext(fs.readFileSync('assets/application/react/compiler.js', 'utf8'), ctx);
const started = performance.now();
const raw = ctx.compileApplicationReact(input.source, {
  allowThree: input.allowThree === true,
  files: input.files || {},
});
const elapsedMs = Math.round(performance.now() - started);
const parsed = JSON.parse(raw);
console.log(JSON.stringify({ ...parsed, elapsedMs }));
''';

const _nodeExecuteBundleScript = r'''
const fs = require('fs');
const vm = require('vm');
const input = JSON.parse(fs.readFileSync(0, 'utf8'));

let artifact3d = undefined;
const posted = [];
if (input.allowThree) {
  const threeBundle = fs.readFileSync('assets/application/three/three.production.min.js', 'utf8');
  const threeCtx = {
    window: null, self: null, globalThis: null,
    parent: { postMessage(msg) { posted.push(msg); } },
    document: { visibilityState: 'visible', addEventListener() {}, removeEventListener() {} },
    navigator: { userAgent: '' },
    addEventListener() {}, removeEventListener() {},
    ResizeObserver: class { observe() {} disconnect() {} },
    AbortController, console, performance,
  };
  threeCtx.window = threeCtx.self = threeCtx.globalThis = threeCtx;
  vm.createContext(threeCtx);
  vm.runInContext(threeBundle, threeCtx);
  artifact3d = threeCtx.window.artifact3d;
}

const effects = [];
const cleanups = [];
const iconsUsed = [];
let renderedTree = null;

function createCanvasStub() {
  return {
    style: { visibility: '' }, hidden: false, clientWidth: 390, clientHeight: 844,
    getContext() { return null; }, addEventListener() {}, removeEventListener() {},
  };
}

function flattenText(node, out) {
  if (node == null || typeof node === 'boolean') return;
  if (typeof node === 'string' || typeof node === 'number') { out.push(String(node)); return; }
  if (Array.isArray(node)) { for (const item of node) flattenText(item, out); return; }
  if (typeof node === 'object') {
    if (node.props && node.props['aria-label']) out.push(String(node.props['aria-label']));
    if (Array.isArray(node.children)) flattenText(node.children, out);
  }
}

function countType(node, targetType) {
  if (!node || typeof node !== 'object') return 0;
  if (Array.isArray(node)) return node.reduce((n, item) => n + countType(item, targetType), 0);
  return (node.type === targetType ? 1 : 0) + countType(node.children, targetType);
}

const mockReact = {
  Fragment: Symbol.for('react.fragment'),
  createElement(type, props, ...children) {
    const safeProps = props || {};
    if (type === 'canvas' && safeProps.ref && typeof safeProps.ref === 'object') {
      safeProps.ref.current = createCanvasStub();
    }
    if (type === 'div' && safeProps.ref && typeof safeProps.ref === 'object' && safeProps.hidden) {
      safeProps.ref.current = { hidden: true, style: {} };
    }
    if (typeof type === 'function') return type({ ...safeProps, children });
    return { type, props: safeProps, children };
  },
  useState(initial) { return [typeof initial === 'function' ? initial() : initial, () => {}]; },
  useMemo(factory) { return factory(); },
  useCallback(fn) { return fn; },
  useRef(initial) { return { current: initial }; },
  useEffect(fn) { effects.push(fn); },
};

const storageMap = new Map();
const mockArtifact = {
  has: () => true,
  storage: {
    get: async (k) => (storageMap.has(k) ? storageMap.get(k) : null),
    set: async (k, v) => { storageMap.set(k, v); },
    remove: async (k) => { storageMap.delete(k); },
  },
  haptics: { tap: async () => {}, impact: async () => {}, selection: async () => {}, notification: async () => {} },
  chat: { attach: async () => undefined },
};

const ctx = {
  globalThis: null, self: null, window: null,
  React: mockReact,
  ReactDOM: { createRoot(container) { return { render(element) { renderedTree = { container, element }; } }; } },
  __artifactLucideReact: {
    get(name) {
      return (props) => { iconsUsed.push(name); return { type: 'lucide-icon', props: { name, ...(props || {}) }, children: [] }; };
    },
  },
  artifact: mockArtifact, artifact3d,
  document: { getElementById(id) { return { id }; } },
  setTimeout, clearTimeout, console, performance,
};
ctx.globalThis = ctx.self = ctx.window = ctx;
vm.createContext(ctx);
vm.runInContext(input.script, ctx);
for (const effect of effects) {
  const cleanup = effect();
  if (typeof cleanup === 'function') cleanups.push(cleanup);
}
for (const cleanup of cleanups) cleanup();

const textTokens = [];
flattenText(renderedTree?.element, textTokens);
console.log(JSON.stringify({
  rendered: renderedTree !== null,
  buttonCount: countType(renderedTree?.element, 'button'),
  svgCount: countType(renderedTree?.element, 'svg'),
  canvasCount: countType(renderedTree?.element, 'canvas'),
  iconsUsed: Array.from(new Set(iconsUsed)).sort(),
  textSample: textTokens.join(' '),
  postedEvents: posted,
}));
''';

const _nodeOthelloProbeScript = r'''
const fs = require('fs');
const vm = require('vm');
const input = JSON.parse(fs.readFileSync(0, 'utf8'));
const ctx = { globalThis: null, self: null, window: null, TextEncoder, console };
ctx.globalThis = ctx.self = ctx.window = ctx;
vm.createContext(ctx);
vm.runInContext(fs.readFileSync('assets/application/react/babel.min.js', 'utf8'), ctx);
vm.runInContext(fs.readFileSync('assets/application/react/compiler.js', 'utf8'), ctx);

const probeEntry = `
  import { createInitialBoard, getLegalMoves } from './game/rules';
  import { buildOthelloWorkerScript, chooseMoveSync } from './ai/worker_source';
  const board = createInitialBoard();
  const legal = getLegalMoves(board, 1);
  const workerScript = buildOthelloWorkerScript();
  const move = chooseMoveSync(board, 1, 2);
  globalThis.__probeResult = { legal, workerScript, move };
`;
const compiled = JSON.parse(ctx.compileApplicationReact(probeEntry, { files: input.files }));
if (!compiled.script) throw new Error('Othello probe compile failed: ' + JSON.stringify(compiled));

const runCtx = {
  globalThis: null, self: null, window: null,
  React: {}, ReactDOM: { createRoot() { return { render() {} }; } },
  console,
};
runCtx.globalThis = runCtx.self = runCtx.window = runCtx;
vm.createContext(runCtx);
vm.runInContext(compiled.script, runCtx);

const { legal, workerScript, move } = runCtx.__probeResult;
// Validate offline Blob Worker script parses and executes a search turn cleanly.
let workerReply = null;
const workerCtx = {
  self: null,
  postMessage(msg) { workerReply = msg; },
};
workerCtx.self = workerCtx;
vm.createContext(workerCtx);
new vm.Script(workerScript).runInContext(workerCtx);
const initial = new Array(64).fill(0);
initial[27] = 2; initial[28] = 1; initial[35] = 1; initial[36] = 2;
workerCtx.self.onmessage({ data: { id: 7, board: initial, player: 1, depth: 3 } });

console.log(JSON.stringify({ legal, syncMove: move, workerReply }));
''';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  final hasNode = _hasNode();

  group(
    'Complex application fixtures compile, budget, execution & safe edit benchmark',
    () {
      late Directory tempRoot;
      late DatabaseHelper storage;
      late int groupId;
      late ArtifactSourcePublisher publisher;
      late CreateApplicationToolHandler handler;
      final compileMetrics = <String, ({int compileMs, int compiledBytes})>{};

      setUp(() async {
        compileMetrics.clear();
        tempRoot = await Directory.systemTemp.createTemp('complex-app-bench-');
        storage = DatabaseHelper(databaseName: '${tempRoot.path}/chat.db');
        final db = await storage.database;
        addTearDown(() async {
          await db.close();
          if (tempRoot.existsSync()) {
            await tempRoot.delete(recursive: true);
          }
        });
        groupId = await storage.insertGroup(ChatGroup(title: 'Complex Apps'));

        publisher = ArtifactSourcePublisher(
          artifactRepository: ArtifactRepository(storage),
          fileStorageService: ArtifactFileStorageService(
            rootDirectory: Directory('${tempRoot.path}/agent'),
            workspaceIdResolver: (_) async => null,
          ),
          compileReact: (
            source, {
            bool allowThree = false,
            Map<String, String> files = const {},
          }) async {
            final res = await _runNodeJsonWithStdin(_nodeCompileScript, {
              'source': source,
              'allowThree': allowThree,
              'files': files,
            });
            final script = res['script'];
            if (script is! String) {
              throw ApplicationReactCompileException(
                (res['code'] as String?) ?? 'react_compile_error',
                (res['message'] as String?) ?? 'Compilation failed',
                line: res['line'] as int?,
                column: res['column'] as int?,
              );
            }
            compileMetrics['last'] = (
              compileMs: (res['elapsedMs'] as num).toInt(),
              compiledBytes: utf8.encode(script).length,
            );
            return script;
          },
        );
        handler = CreateApplicationToolHandler(
          publisher: publisher,
          availableModules: () async => {'storage', 'haptics', 'chat'},
        );
      });

      for (final fixture in allComplexApplicationFixtures) {
        test(
          'compiles, executes, meets budgets, and safely edits ${fixture.id}',
          () async {
            // 1. Static source & file-count budget checks.
            expect(fixture.files.length, lessThanOrEqualTo(16));
            final entryBytes = utf8.encode(fixture.entrySource).length;
            final companionBytes = fixture.files.values
                .fold<int>(0, (sum, src) => sum + utf8.encode(src).length);
            expect(entryBytes, lessThanOrEqualTo(128 * 1024));
            expect(companionBytes, lessThanOrEqualTo(384 * 1024));
            expect(entryBytes + companionBytes, greaterThan(8 * 1024));

            // 2. Normalize & publish via real CreateApplicationToolHandler.
            final resolution = await handler.normalizeArguments(
              rawArguments: fixture.toCreateArguments(),
              userMessage: 'create ${fixture.title}',
              history: const [],
              now: DateTime(2026, 12, 31),
            );
            expect(resolution.isValid, isTrue,
                reason: resolution.errorContextText);

            final result = await handler.execute(
              ToolExecutionContext(
                groupId: groupId,
                toolName: 'create_application',
                arguments: resolution.normalizedArguments,
                history: const [],
                now: DateTime(2026, 12, 31),
              ),
            );
            expect(result.status, ToolExecutionStatus.success,
                reason: result.data.toString());

            final metrics = compileMetrics['last']!;
            debugPrint(
              '[perf:complex-app] ${fixture.id}: '
              'files=${fixture.files.length} '
              'srcBytes=${entryBytes + companionBytes} '
              'compiledBytes=${metrics.compiledBytes} '
              'compileMs=${metrics.compileMs}',
            );
            expect(metrics.compiledBytes,
                lessThanOrEqualTo(fixture.maxCompiledBytes));
            expect(metrics.compiledBytes, lessThanOrEqualTo(400 * 1024));
            expect(metrics.compileMs, lessThanOrEqualTo(fixture.maxCompileMs));

            // 3. Read persisted build from ApplicationStore and run in Node VM.
            final entryPath = result.data['sourcePath'] as String;
            final instanceId = result.data['instanceId'] as String;
            final wireRuntime = result.data['runtime'] as String;
            final store = ApplicationStore.forSandbox(
              publisher.fileStorageService.rootDirectory,
            );
            final initialKey =
                applicationBuildSourceKey(fixture.entrySource, fixture.files);
            final compiledScript = await store.readBuild(
              groupId,
              instanceId,
              wireRuntime,
              initialKey,
            );
            expect(compiledScript, isNotNull);

            final execResult = await _runNodeJsonWithStdin(
              _nodeExecuteBundleScript,
              {
                'fixtureId': fixture.id,
                'allowThree': fixture.runtime == 'react-three',
                'script': compiledScript,
              },
            );
            expect(execResult['rendered'], isTrue);
            final textSample = (execResult['textSample'] as String)
                .replaceAll(RegExp(r'\s+'), ' ');
            final iconsUsed = (execResult['iconsUsed'] as List).cast<String>();

            if (fixture.id == 'neon-orbit-3d') {
              expect(execResult['canvasCount'], 1);
              expect(textSample, contains('霓虹星轨'));
              expect(textSample, contains('星云前哨'));
              expect(iconsUsed, containsAll(['Play', 'Shield', 'Trophy', 'Zap']));
              expect(execResult['postedEvents'], [
                {'event': 'threeFallback'},
              ]);
            } else if (fixture.id == 'othello-worker-game') {
              expect(execResult['buttonCount'], greaterThanOrEqualTo(64));
              expect(textSample, contains('星弈黑白棋'));
              expect(iconsUsed, containsAll(['Cpu', 'RotateCcw', 'Undo2']));
              final probe = await _runNodeJsonWithStdin(
                _nodeOthelloProbeScript,
                {'files': fixture.files},
              );
              expect(probe['legal'], [19, 26, 37, 44]);
              final reply = probe['workerReply'] as Map<String, dynamic>;
              expect(reply['id'], 7);
              expect([19, 26, 37, 44], contains(reply['move']));
              expect((reply['nodes'] as num).toInt(), greaterThan(4));
            } else if (fixture.id == 'expense-workbench') {
              expect(textSample, contains('240 笔'));
              expect(textSample, contains('月度支出柱状趋势图'));
              expect(textSample, contains('分类占比环形图'));
              expect(execResult['svgCount'], greaterThanOrEqualTo(2));
              expect(iconsUsed, containsAll(['Plus', 'Send', 'TrendingUp']));
            }

            // 4. Register creation message so lifecycle recognizes active app.
            await storage.insertMessage(
              ChatMessage(
                text: '',
                role: MessageRole.assistant,
                status: MessageStatus.completed,
                timestamp: DateTime(2026, 12, 31),
                contentType: MessageContentType.toolResult,
                payloadJson: result.toJson(),
              ),
              groupId,
            );

            // 5. Companion module valid Edit recompiles; broken Edit preserves cache.
            final modulesDir = applicationModulesDirPath(entryPath)!;
            final targetPath = '$modulesDir/${fixture.editTargetModule}';
            final originalModule =
                await publisher.fileStorageService.readArtifactSource(targetPath);
            expect(originalModule, contains(fixture.editOldString));

            await expectLater(
              publisher.prepareApplicationWrite(
                groupId,
                targetPath,
                originalModule,
                'export const broken = <div;',
              ),
              throwsA(isA<ApplicationReactCompileException>()),
            );
            expect(
              await publisher.fileStorageService.readArtifactSource(targetPath),
              originalModule,
            );
            expect(
              await store.readBuild(groupId, instanceId, wireRuntime, initialKey),
              isNotNull,
            );

            final editedModule = originalModule.replaceFirst(
              fixture.editOldString,
              fixture.editNewString,
            );
            final commitGuard = await publisher.prepareApplicationWrite(
              groupId,
              targetPath,
              originalModule,
              editedModule,
            );
            expect(commitGuard, isNotNull);
            final nextKey = applicationBuildSourceKey(
              fixture.entrySource,
              {...fixture.files, fixture.editTargetModule: editedModule},
            );
            expect(
              await store.readBuild(groupId, instanceId, wireRuntime, nextKey),
              isNotNull,
            );
          },
        );
      }
    },
    skip: hasNode ? null : 'Node.js is not available in PATH',
  );

  group('Streaming 60 KiB multi-file authoring performance benchmark', () {
    setUp(ArtifactAuthoringLoading.debugResetSpriteCache);
    tearDown(ArtifactAuthoringLoading.debugResetSpriteCache);

    String buildStreamedPayload() {
      final paddedArgs = neonOrbit3dGameFixture.toCreateArguments();
      final files = Map<String, String>.from(
        paddedArgs['files'] as Map<String, String>,
      );
      const padLine =
          '// telemetry-frame-sample: orbit_vector=(0.42, -0.18, 0.89), shield=3\n';
      final extraComment = padLine * 400;
      paddedArgs['files'] = files;
      paddedArgs['source'] = '${paddedArgs['source']}\n$extraComment';
      return jsonEncode(paddedArgs);
    }

    List<String> splitCumulativeChunks(String payload, int chunkCount) {
      final chunks = <String>[];
      for (var i = 1; i <= chunkCount; i++) {
        final end = (payload.length * i) ~/ chunkCount;
        chunks.add(payload.substring(0, end));
      }
      return chunks;
    }

    test(
      'ApplicationAuthoringProgressParser scans 150 chunks (~55 KiB) monotonically in linear O(delta) time',
      () {
        final payload = buildStreamedPayload();
        expect(payload.length, greaterThan(50 * 1024));
        final chunks = splitCumulativeChunks(payload, 150);

        // Warm up JIT once before measuring.
        final warmup = ApplicationAuthoringProgressParser();
        warmup.advance(chunks.first);

        final parser = ApplicationAuthoringProgressParser();
        final snapshots = <ApplicationAuthoringProgress>[];
        final sw = Stopwatch()..start();
        for (final chunk in chunks) {
          snapshots.add(parser.advance(chunk));
        }
        sw.stop();

        debugPrint(
          '[perf:authoring-parser] payloadBytes=${utf8.encode(payload).length} '
          'chunks=${chunks.length} totalMs=${sw.elapsedMilliseconds}',
        );
        expect(sw.elapsedMilliseconds, lessThan(80));

        // Monotonic progress invariants across all 150 chunks.
        var prevTotal = 0;
        var prevSource = 0;
        var prevModuleCount = 0;
        for (final snap in snapshots) {
          expect(snap.totalCharacters, greaterThanOrEqualTo(prevTotal));
          expect(snap.sourceCharacters, greaterThanOrEqualTo(prevSource));
          expect(snap.modules.length, greaterThanOrEqualTo(prevModuleCount));
          prevTotal = snap.totalCharacters;
          prevSource = snap.sourceCharacters;
          prevModuleCount = snap.modules.length;
        }

        final last = snapshots.last;
        expect(last.title, neonOrbit3dGameFixture.title);
        expect(last.runtime, ApplicationRuntime.reactThree180);
        expect(last.displayMode, ApplicationDisplayMode.immersive);
        expect(last.orientation, ApplicationOrientation.portrait);
        expect(
          last.modules.map((m) => m.name).toList(),
          neonOrbit3dGameFixture.files.keys.toList(),
        );
        expect(last.modules.every((m) => m.completed), isTrue);
        expect(last.isWritingSource, isTrue);
        expect(last.sourceCompleted, isTrue);
        expect(last.sourceCharacters, greaterThan(25 * 1024));
      },
    );

    testWidgets(
      'ArtifactAuthoringLoading streams 60 frames with single sprite bake and zero layout exceptions',
      (tester) async {
        final payload = buildStreamedPayload();
        final chunks = splitCumulativeChunks(payload, 60);
        final parser = ApplicationAuthoringProgressParser();
        final progressNotifier = ValueNotifier(parser.advance(chunks.first));
        addTearDown(progressNotifier.dispose);
        final startedAt = DateTime(2026, 12, 31, 12, 0, 0);

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(
              body: SizedBox(
                width: 360,
                child: ValueListenableBuilder(
                  valueListenable: progressNotifier,
                  builder: (context, progress, _) => ArtifactAuthoringLoading(
                    application: true,
                    startedAt: startedAt,
                    lastProgressAt: DateTime.now(),
                    applicationProgress: progress,
                  ),
                ),
              ),
            ),
          ),
        );

        for (var frame = 0; frame < 60; frame++) {
          progressNotifier.value = parser.advance(chunks[frame]);
          await tester.pump(const Duration(milliseconds: 16));
        }

        expect(ArtifactAuthoringLoading.debugSpriteBakeCount, 1);
        expect(find.textContaining(neonOrbit3dGameFixture.title), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
