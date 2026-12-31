import 'dart:async';
import 'dart:convert';
import 'dart:io' show File, FileMode, ProcessInfo;

import 'package:ai_chat/bootstrap/app_bootstrap_scope.dart';
import 'package:ai_chat/bootstrap/bootstrap_startup_probe.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/services/agent_run_manager.dart';
import 'package:ai_chat/services/artifact/artifact_turn_resolver.dart';
import 'package:ai_chat/services/artifact/artifact_webview_lease_coordinator.dart';
import 'package:ai_chat/services/chat_block_builder.dart';
import 'package:ai_chat/services/chat_timeline_order_anchor_store.dart';
import 'package:ai_chat/services/chat_timeline_projection_service.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/chat_blocks/artifact_preview_surface.dart';
import 'package:ai_chat/widgets/chat_blocks/final_response_block.dart';
import 'package:ai_chat/widgets/chat_message_list.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import '../test/support/perf_benchmark_fixture.dart';
import '../test/support/streaming_timeline_fixture.dart';

const String _selectedScenario =
    String.fromEnvironment('PERF_SCENARIO', defaultValue: 'all');
const String _buildRevision = String.fromEnvironment('APP_BUILD_REVISION');
const String _buildSource =
    String.fromEnvironment('APP_BUILD_SOURCE', defaultValue: 'unknown');

bool _shouldRun(String scenario) =>
    _selectedScenario == 'all' || _selectedScenario == scenario;

String _buildMode() =>
    kReleaseMode ? 'release' : (kProfileMode ? 'profile' : 'debug');

File? _reportLogFile;

Future<void> _initReportLogFile() async {
  if (_reportLogFile != null) return;
  try {
    final dir = await getApplicationSupportDirectory();
    final file = File(path.join(dir.path, 'perf_benchmark.log'));
    await file.writeAsString('', flush: true);
    _reportLogFile = file;
  } catch (_) {
    // Console output remains available if platform path_provider is unavailable.
  }
}

void _writeReportLine(String line) {
  // ignore: avoid_print
  print(line);
  final file = _reportLogFile;
  if (file != null) {
    try {
      file.writeAsStringSync('$line\n', mode: FileMode.append, flush: true);
    } catch (_) {}
  }
}

void _emitScenarioReport({
  required String scenario,
  required List<Map<String, Object?>> runs,
  double? refreshRateHz,
}) {
  final payload = <String, Object?>{
    'schemaVersion': 1,
    'scenario': scenario,
    'fixtureVersion': perfBenchmarkFixtureVersion,
    'buildRevision': _buildRevision,
    'buildSource': _buildSource,
    'buildMode': _buildMode(),
    'platform': defaultTargetPlatform.name,
    if (refreshRateHz != null && refreshRateHz > 0)
      'refreshRateHz': refreshRateHz,
    'warmupRuns': 1,
    'collectedAtUtc': DateTime.now().toUtc().toIso8601String(),
    'runs': runs,
  };
  final encoded = jsonEncode(payload);
  // Keep every logcat/os_log line well under Android's ~1 KiB truncation limit.
  const chunkSize = 480;
  final totalChunks = (encoded.length + chunkSize - 1) ~/ chunkSize;
  for (var i = 0; i < totalChunks; i++) {
    final start = i * chunkSize;
    final end =
        start + chunkSize > encoded.length ? encoded.length : start + chunkSize;
    _writeReportLine(
      'PERF_REPORT_CHUNK:$scenario:${i + 1}/$totalChunks:${encoded.substring(start, end)}',
    );
  }
}

double _resolveRefreshRateHz(WidgetTester tester) {
  final rate = tester.view.display.refreshRate;
  return (rate.isFinite && rate > 0) ? rate : 60.0;
}

Future<void> _pumpBounded(
  WidgetTester tester, {
  int frames = 6,
  Duration step = const Duration(milliseconds: 50),
}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(step);
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await _initReportLogFile();
    _writeReportLine('PERF_SUITE_START');
  });

  testWidgets('P1 benchmark: cold_start', (tester) async {
    if (!_shouldRun('cold_start')) return;
    final runs = <Map<String, Object?>>[];
    for (var attempt = 0; attempt < 4; attempt++) {
      final emitted = <String, int>{};
      final probe = BootstrapStartupProbe(
        emit: ({required name, required elapsedMsSinceStart, Object? error}) {
          emitted[name] = elapsedMsSinceStart;
        },
      )..mark('bootstrap.start');

      final completer = Completer<Object>();
      await tester.pumpWidget(
        AppBootstrapScope<Object>(
          initializeRuntime: (_) => completer.future,
          startupProbe: probe,
          child: const MaterialApp(
            home: Scaffold(body: Center(child: Text('cold-start'))),
          ),
        ),
      );
      await tester.pump();
      probe.mark('bootstrap.composer_editable');
      completer.complete(const Object());
      await tester.pump();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();

      if (attempt > 0) {
        runs.add({
          'runIndex': attempt,
          'status': 'passed',
          'traceFile': 'cold_start_run$attempt.timeline.json',
          'metrics': {
            'bootstrapFirstFrameMs': emitted['bootstrap.first_frame'] ?? 0,
            'bootstrapComposerEditableMs':
                emitted['bootstrap.composer_editable'] ?? 0,
            'bootstrapReadyMs': emitted['bootstrap.ready'] ?? 0,
          },
        });
      }
    }
    _emitScenarioReport(scenario: 'cold_start', runs: runs);
    expect(runs, hasLength(3));
  });

  testWidgets('P1 benchmark: long_streaming', (tester) async {
    if (!_shouldRun('long_streaming')) return;
    final updates = perfLongStreamingUpdates();
    final expectedFinal = perfLongStreamingMarkdown();
    final runs = <Map<String, Object?>>[];

    for (var attempt = 0; attempt < 4; attempt++) {
      final storage = PerfOfflineArtifactStorage();
      final container = ProviderContainer(
        overrides: [
          chatTimelineProjectionServiceProvider.overrideWithValue(
            ChatTimelineProjectionService(
              blockBuilder: ChatBlockBuilder(),
              orderAnchorStore: ChatTimelineOrderAnchorStore(),
              artifactTurnResolver:
                  ArtifactTurnResolver(fileStorageService: storage),
            ),
          ),
        ],
      );
      container.read(currentGroupProvider.notifier).state =
          ChatGroup(id: 100 + attempt, title: 'Streaming $attempt');
      container
          .read(selectedMessagesNotifierProvider)
          .setMessages(streamingTimelineHistory());

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(
              body: Consumer(
                builder: (context, ref, _) {
                  final projection = ref.watch(chatTimelineProjectionProvider);
                  final text = projection.assistantBlocks.isEmpty
                      ? ''
                      : (projection.assistantBlocks.last.text ?? '');
                  return SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    child: FinalResponseBlock(
                      title: 'Assistant',
                      text: text,
                      markdownCacheKey: 'perf-stream-$attempt',
                      isStreaming: true,
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      );

      final refreshRateHz = _resolveRefreshRateHz(tester);
      final frames = PerfFrameCollector(refreshRateHz: refreshRateHz)..start();
      final projectionSamples = <double>[];
      final stream =
          container.read(selectedRuntimeStreamingPreviewNotifierProvider);
      for (final snapshot in updates) {
        final watch = Stopwatch()..start();
        stream.replaceSnapshot(snapshot);
        container.read(chatTimelineProjectionProvider);
        watch.stop();
        projectionSamples.add(watch.elapsedMicroseconds / 1000.0);
        await tester.pump(const Duration(milliseconds: 16));
      }
      await _pumpBounded(tester,
          frames: 3, step: const Duration(milliseconds: 30));
      frames.stop();
      final finalText = container
          .read(chatTimelineProjectionProvider)
          .assistantBlocks
          .last
          .text;
      expect(finalText, expectedFinal);

      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();

      if (attempt > 0) {
        projectionSamples.sort();
        final frameSummary = frames.buildSummary();
        runs.add({
          'runIndex': attempt,
          'status': 'passed',
          'traceFile': 'long_streaming_run$attempt.timeline.json',
          'metrics': {
            'projectionP95Ms': perfNearestRank(projectionSamples, 95),
            'projectionMaxMs': projectionSamples.last,
            'totalFrames': frameSummary['totalFrames']!,
            'overBudgetBuildFrames': frameSummary['overBudgetBuildFrames']!,
          },
          'frameSummary': frameSummary,
        });
      }
    }
    _emitScenarioReport(
      scenario: 'long_streaming',
      runs: runs,
      refreshRateHz: _resolveRefreshRateHz(tester),
    );
    expect(runs, hasLength(3));
  });

  testWidgets('P1 benchmark: long_history_scroll', (tester) async {
    if (!_shouldRun('long_history_scroll')) return;
    final history = perfLongHistoryMessages();
    final runs = <Map<String, Object?>>[];

    for (var attempt = 0; attempt < 4; attempt++) {
      final storage = PerfOfflineArtifactStorage();
      final container = ProviderContainer(
        overrides: [
          artifactFileStorageServiceProvider.overrideWithValue(storage),
        ],
      );
      container.read(currentGroupProvider.notifier).state =
          ChatGroup(id: 200 + attempt, title: 'History $attempt');
      container.read(hasMoreMessagesProvider.notifier).state = false;
      container.read(chatBottomOverlayHeightProvider.notifier).state = 92;

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: const Scaffold(body: ChatMessageList()),
          ),
        ),
      );
      container.read(selectedMessagesNotifierProvider).setMessages(history);
      container.read(isInitializingProvider.notifier).state = false;
      await _pumpBounded(tester,
          frames: 8, step: const Duration(milliseconds: 50));

      final refreshRateHz = _resolveRefreshRateHz(tester);
      final frames = PerfFrameCollector(refreshRateHz: refreshRateHz)..start();
      final watch = Stopwatch()..start();
      for (var i = 0; i < 6; i++) {
        await tester.drag(find.byType(ChatMessageList), const Offset(0, 420));
        await tester.pump(const Duration(milliseconds: 50));
      }
      for (var i = 0; i < 6; i++) {
        await tester.drag(find.byType(ChatMessageList), const Offset(0, -420));
        await tester.pump(const Duration(milliseconds: 50));
      }
      await _pumpBounded(tester,
          frames: 6, step: const Duration(milliseconds: 50));
      watch.stop();
      frames.stop();

      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();

      if (attempt > 0) {
        final frameSummary = frames.buildSummary();
        runs.add({
          'runIndex': attempt,
          'status': 'passed',
          'traceFile': 'long_history_scroll_run$attempt.timeline.json',
          'metrics': {
            'scrollDurationMs': watch.elapsedMilliseconds,
            'totalFrames': frameSummary['totalFrames']!,
            'overBudgetBuildFrames': frameSummary['overBudgetBuildFrames']!,
          },
          'frameSummary': frameSummary,
        });
      }
    }
    _emitScenarioReport(
      scenario: 'long_history_scroll',
      runs: runs,
      refreshRateHz: _resolveRefreshRateHz(tester),
    );
    expect(runs, hasLength(3));
  });

  testWidgets('P1 benchmark: webview_toggle', (tester) async {
    if (!_shouldRun('webview_toggle')) return;
    final runs = <Map<String, Object?>>[];
    for (var attempt = 0; attempt < 4; attempt++) {
      final leases = ArtifactWebViewLeaseCoordinator(maxMounted: 2);
      final rssBefore = ProcessInfo.currentRss;
      final cycleSamples = <double>[];
      var cancelled = 0;
      for (var i = 0; i < 4; i++) {
        final watch = Stopwatch()..start();
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ArtifactPreviewSurface(
                key: ValueKey('bench-$attempt-$i'),
                artifactId: 'bench-$attempt-$i',
                sourcePath: 'inline://bench-$attempt-$i',
                source: perfSampleArtifactHtml('bench-$attempt-$i'),
                leaseCoordinator: leases,
              ),
            ),
          ),
        );
        if (i.isOdd) {
          cancelled += 1;
          await tester.pump(const Duration(milliseconds: 16));
        } else {
          await _pumpBounded(tester,
              frames: 8, step: const Duration(milliseconds: 50));
        }
        await tester.pumpWidget(const MaterialApp(home: Scaffold()));
        await _pumpBounded(tester,
            frames: 4, step: const Duration(milliseconds: 40));
        watch.stop();
        cycleSamples.add(watch.elapsedMicroseconds / 1000.0);
      }
      final lingering = leases.debugDescribeEntries().length;
      expect(lingering, 0);
      final rssDeltaBytes = ProcessInfo.currentRss - rssBefore;
      if (attempt > 0) {
        cycleSamples.sort();
        runs.add({
          'runIndex': attempt,
          'status': 'passed',
          'traceFile': 'webview_toggle_run$attempt.timeline.json',
          'metrics': {
            'toggleCycles': 4,
            'cycleMedianMs': perfNearestRank(cycleSamples, 50),
            'lingeringMountsAfterClose': lingering,
            'cancelledCycles': cancelled,
            'rssDeltaKiB': rssDeltaBytes > 0 ? rssDeltaBytes ~/ 1024 : 0,
          },
        });
      }
    }
    _emitScenarioReport(scenario: 'webview_toggle', runs: runs);
    expect(runs, hasLength(3));
  });

  testWidgets('P1 benchmark: concurrent_switch', (tester) async {
    if (!_shouldRun('concurrent_switch')) return;
    final runs = <Map<String, Object?>>[];
    for (var attempt = 0; attempt < 4; attempt++) {
      final manager = AgentRunManager(maxConcurrentRuns: 2);
      final container = ProviderContainer();
      final groupA = ChatGroup(id: 301, title: 'Switch A');
      final groupB = ChatGroup(id: 302, title: 'Switch B');
      final releaseA = Completer<AgentRunOutcome>();
      final runA = manager.start(
        groupId: groupA.id!,
        execute: (run) => releaseA.future,
      )!;
      final runB = manager.start(
        groupId: groupB.id!,
        execute: (run) async {
          await run.cancellationRequested;
          return AgentRunOutcome.cancelled;
        },
      )!;
      final switchTimes = <double>[];
      var leaks = 0;
      for (var i = 0; i < 6; i++) {
        final watch = Stopwatch()..start();
        final target = i.isEven ? groupA : groupB;
        container.read(currentGroupProvider.notifier).state = target;
        final expected = i.isEven ? 'Draft A' : 'Draft B';
        container
            .read(selectedRuntimeStreamingPreviewNotifierProvider)
            .replaceSnapshot(streamingTimelinePreview(expected));
        final observed = container
            .read(selectedRuntimeStreamingPreviewNotifierProvider)
            .state
            .messages
            .single
            .blocks
            .single
            .text;
        if (observed != expected) leaks += 1;
        watch.stop();
        switchTimes.add(watch.elapsedMicroseconds / 1000.0);
      }
      manager.cancel(runB.runId);
      await runB.done;
      releaseA.complete(AgentRunOutcome.completed);
      await runA.done;
      container.dispose();
      expect(leaks, 0);

      if (attempt > 0) {
        switchTimes.sort();
        runs.add({
          'runIndex': attempt,
          'status': 'passed',
          'traceFile': 'concurrent_switch_run$attempt.timeline.json',
          'metrics': {
            'switchMedianMs': perfNearestRank(switchTimes, 50),
            'crossConversationLeaks': leaks,
            'cancelledRuns': 1,
          },
        });
      }
    }
    _emitScenarioReport(scenario: 'concurrent_switch', runs: runs);
    expect(runs, hasLength(3));
    _writeReportLine('PERF_SUITE_DONE');
  });
}
