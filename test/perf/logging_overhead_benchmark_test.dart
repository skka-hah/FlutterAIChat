import 'dart:io';

import 'package:ai_chat/utils/diagnostics/diagnostic_event.dart';
import 'package:ai_chat/utils/log_file_sink_native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

void main() {
  group('P3-A logging and diagnostic overhead measurements', () {
    test(
        'measures enqueue vs async drain cost for 500 rapid streaming log lines',
        () async {
      final tempDir = await Directory.systemTemp.createTemp('perf_log_sink_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final logFile = File(path.join(tempDir.path, 'app.log'));
      final sink = NativeLogFileSink(file: logFile);

      const lineCount = 500;
      final sampleLines = List<String>.generate(
        lineCount,
        (i) =>
            '2026-12-31T22:50:00.${(i % 1000).toString().padLeft(3, '0')}+08:00 '
            'DEBUG [trace] [StreamingTraceRecorder] streaming.trace.stage '
            'traceId=turn_90_stream turnId=90 stage=uiUpdated seq=$i '
            'elapsedMsFromStart=${i * 16} previewText=streaming_chunk_$i',
      );

      final enqueueWatch = Stopwatch()..start();
      final futures = <Future<void>>[];
      for (final line in sampleLines) {
        futures.add(sink.writeLine(line));
      }
      enqueueWatch.stop();

      final drainWatch = Stopwatch()..start();
      await Future.wait(futures);
      drainWatch.stop();

      final writtenLines = await logFile.readAsLines();
      expect(writtenLines, hasLength(lineCount));
      expect(writtenLines.first, sampleLines.first);
      expect(writtenLines.last, sampleLines.last);
      // Coalescing queued writes must avoid 500 separate append+flush syscalls.
      expect(sink.debugWriteCallCount, lessThanOrEqualTo(5));

      // Measure DiagnosticEvent.capture projection overhead for 500 streaming events.
      final projectWatch = Stopwatch()..start();
      var capturedFields = 0;
      for (var i = 0; i < lineCount; i++) {
        final event = DiagnosticEvent.capture(
          timestamp: DateTime.utc(2026, 12, 31, 14, 50, 0, i % 1000),
          startup: 1,
          sequence: i + 1,
          labs: false,
          kind: 'trace',
          level: 'info',
          tag: 'StreamingTraceRecorder',
          message: 'streaming.trace.stage',
          data: {
            'stage': 'uiFirstVisible',
            'elapsedMsFromStart': i * 16,
            'turnId': 90,
          },
        );
        capturedFields += event.fields.length;
      }
      projectWatch.stop();
      expect(capturedFields, greaterThan(0));

      debugPrint(
        'P3-A_LOG_BENCHMARK lines=$lineCount '
        'enqueueMs=${(enqueueWatch.elapsedMicroseconds / 1000.0).toStringAsFixed(2)} '
        'drainMs=${(drainWatch.elapsedMicroseconds / 1000.0).toStringAsFixed(2)} '
        'diagnosticProjectMs=${(projectWatch.elapsedMicroseconds / 1000.0).toStringAsFixed(2)}',
      );
    });

    test('preserves line order and single rotation boundary under rapid bursts',
        () async {
      final tempDir = await Directory.systemTemp.createTemp('perf_log_rot_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final logFile = File(path.join(tempDir.path, 'app.log'));
      // Small rotation limit to exercise rotation under queued rapid writes.
      final sink = NativeLogFileSink(file: logFile, maxBytes: 1024);

      final futures = <Future<void>>[
        for (var i = 0; i < 60; i++)
          sink.writeLine('seq=${i.toString().padLeft(3, '0')} ${'x' * 40}'),
      ];
      await Future.wait(futures);

      final backupFile = File('${logFile.path}.1');
      expect(await logFile.exists(), isTrue);
      expect(await backupFile.exists(), isTrue);
      expect(await logFile.length(), lessThanOrEqualTo(1024));
      final currentLines = await logFile.readAsLines();
      expect(currentLines.last, startsWith('seq=059 '));
    });
  });
}
