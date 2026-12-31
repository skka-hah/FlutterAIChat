import 'package:ai_chat/models/chat/runtime_streaming_preview_state.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/services/artifact/artifact_file_storage_service.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';

import 'streaming_timeline_fixture.dart';

/// Pinned version shared with `scripts/perf_scenarios.json`.
const String perfBenchmarkFixtureVersion = 'perf-fixture-v1';

/// Deterministic long Markdown answer matching the mobile streaming fixture
/// shape: 56 sections with headings, bold emphasis, bullet lists, 12 tables,
/// and 14 fenced code blocks.
String perfLongStreamingMarkdown() {
  final buffer = StringBuffer();
  for (var i = 1; i <= 56; i++) {
    buffer.writeln('## Section $i: Runtime Observation');
    buffer.writeln(
      'This **section $i** tracks deterministic rendering load across '
      'incremental streaming updates without network variance.',
    );
    buffer.writeln('- Checkpoint $i.1: projection reuse remains constant');
    buffer.writeln('- Checkpoint $i.2: **bold** inline layout stays stable');
    if (i <= 12) {
      buffer.writeln();
      buffer.writeln('| Metric | Baseline | Candidate |');
      buffer.writeln('| --- | ---: | ---: |');
      buffer.writeln('| Stage $i | ${10 + i} | ${8 + i} |');
      buffer.writeln('| Frames $i | ${100 + i} | ${100 + i} |');
    }
    if (i <= 14) {
      buffer.writeln();
      buffer.writeln('```dart');
      buffer.writeln('int computeStage$i(int input) => input * $i + 1;');
      buffer.writeln('```');
    }
    buffer.writeln();
  }
  return buffer.toString().trimRight();
}

/// 120 cumulative snapshots of [perfLongStreamingMarkdown].
List<RuntimeStreamingPreviewState> perfLongStreamingUpdates({
  int steps = 120,
}) {
  final fullText = perfLongStreamingMarkdown();
  return [
    for (var i = 1; i <= steps; i++)
      streamingTimelinePreview(
        fullText.substring(0, (fullText.length * i) ~/ steps),
      ),
  ];
}

/// 120 completed turns (270 messages) with 30 HTML artifacts (every 4th turn).
List<ChatMessage> perfLongHistoryMessages({int turns = 120}) {
  final base = DateTime.utc(2026, 1, 1);
  final messages = <ChatMessage>[];
  var nextId = 1;
  for (var turn = 1; turn <= turns; turn++) {
    final t0 = base.add(Duration(minutes: turn));
    messages.add(
      ChatMessage(
        id: nextId++,
        role: MessageRole.user,
        text: 'History benchmark question $turn',
        timestamp: t0,
        status: MessageStatus.completed,
      ),
    );
    if (turn % 4 == 0) {
      final artifactIndex = turn ~/ 4;
      messages.add(
        ChatMessage(
          id: nextId++,
          role: MessageRole.assistant,
          text: 'Generated visualization $artifactIndex',
          timestamp: t0.add(const Duration(seconds: 10)),
          status: MessageStatus.completed,
          contentType: MessageContentType.toolResult,
          payloadJson: {
            'toolName': 'create_visualization',
            'providerCallId': 'perf-call-$artifactIndex',
            'status': 'success',
            'data': {
              'artifactId': 'perf-art-$artifactIndex',
              'title': 'Perf Chart $artifactIndex',
              'type': 'html',
              'sourcePath':
                  '/workspaces/.default/artifacts/perf-$artifactIndex.html',
            },
          },
        ),
      );
    }
    messages.add(
      ChatMessage(
        id: nextId++,
        role: MessageRole.assistant,
        text: 'History benchmark answer $turn with concise explanation.',
        timestamp: t0.add(const Duration(seconds: 20)),
        status: MessageStatus.completed,
        payloadJson: {'isFinalAnswer': true, 'agentTurnId': turn},
      ),
    );
  }
  return messages;
}

/// Deterministic offline HTML document for WebView and history benchmarks.
String perfSampleArtifactHtml(String label) => '''
<!DOCTYPE html>
<html>
<body style="margin:0;padding:12px;font-family:sans-serif;">
  <section id="card" style="height:260px;">
    <h3>Benchmark Artifact $label</h3>
    <p>Deterministic offline visualization payload.</p>
  </section>
</body>
</html>
''';

/// In-memory artifact storage fake that counts reads without host disk I/O.
class PerfOfflineArtifactStorage extends Fake
    implements ArtifactFileStorageService {
  int readCount = 0;

  @override
  ArtifactSourceVersion? sourceVersionSync(String relativePath) => null;

  @override
  String readArtifactSourceSync(String relativePath) {
    readCount += 1;
    return perfSampleArtifactHtml(relativePath);
  }
}

/// Nearest-rank percentile for a non-empty sorted ascending list.
double perfNearestRank(List<double> sorted, int percentile) {
  assert(sorted.isNotEmpty);
  final index = (percentile * sorted.length + 99) ~/ 100 - 1;
  return sorted[index.clamp(0, sorted.length - 1)];
}

/// Collects Flutter [FrameTiming] samples for one isolated benchmark run.
class PerfFrameCollector {
  PerfFrameCollector({required this.refreshRateHz});

  final double refreshRateHz;
  final List<double> _buildMs = <double>[];
  final List<double> _rasterMs = <double>[];
  bool _attached = false;

  void start() {
    if (_attached) return;
    _buildMs.clear();
    _rasterMs.clear();
    SchedulerBinding.instance.addTimingsCallback(_onTimings);
    _attached = true;
  }

  void stop() {
    if (!_attached) return;
    SchedulerBinding.instance.removeTimingsCallback(_onTimings);
    _attached = false;
  }

  void _onTimings(List<FrameTiming> timings) {
    for (final timing in timings) {
      _buildMs.add(timing.buildDuration.inMicroseconds / 1000.0);
      _rasterMs.add(timing.rasterDuration.inMicroseconds / 1000.0);
    }
  }

  /// Summarizes collected frame timings for one single run without pooling
  /// across independent runs.
  Map<String, Object> buildSummary() {
    final budgetMs = 1000.0 / refreshRateHz;
    final builds = List<double>.of(_buildMs)..sort();
    final rasters = List<double>.of(_rasterMs)..sort();
    final overBudgetBuild = builds.where((ms) => ms > budgetMs).length;
    return <String, Object>{
      'budgetMs': double.parse(budgetMs.toStringAsFixed(2)),
      'totalFrames': builds.length,
      'overBudgetBuildFrames': overBudgetBuild,
      if (builds.isNotEmpty) 'buildMedianMs': perfNearestRank(builds, 50),
      if (builds.length >= 20) 'buildP95Ms': perfNearestRank(builds, 95),
      if (rasters.isNotEmpty) 'rasterMedianMs': perfNearestRank(rasters, 50),
      if (rasters.length >= 20) 'rasterP95Ms': perfNearestRank(rasters, 95),
    };
  }
}
