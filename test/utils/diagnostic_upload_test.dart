import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ai_chat/services/agent_run_manager.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/utils/diagnostics/axiom_ingest.dart';
import 'package:ai_chat/utils/diagnostics/diagnostic_event.dart';
import 'package:ai_chat/utils/diagnostics/diagnostic_upload.dart';
import 'package:ai_chat/utils/log_file_sink_native.dart';
import 'package:ai_chat/widgets/settings/diagnostic_settings_row.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

DiagnosticEvent event(int sequence,
        {String message = 'tool.done', String level = 'info'}) =>
    DiagnosticEvent.capture(
        timestamp: DateTime.utc(2026, 12, 29),
        startup: 5,
        sequence: sequence,
        labs: false,
        kind: 'trace',
        level: level,
        tag: 'DecisionToolCallExecutor',
        message: message,
        data: {
          'groupId': 100,
          'turnId': '51',
          'stepId': 9,
          'toolName': 'Read',
          'totalMs': 21,
          'inputTokens': 13,
          'outputTokens': '123',
          'requestId': 'private',
          'responsePreview': 'private',
          'apiKey': 'private',
          'model': 'private',
          'stage': 'private',
          'url': 'https://example.invalid/private',
          'rawUsage': {'private': 1},
          'error': TimeoutException('private'),
        });

void main() {
  sqfliteFfiInit();

  test('build dimensions come from the host, never arbitrary log data', () {
    final fields = DiagnosticEvent.capture(
      timestamp: DateTime.utc(2026),
      startup: 1,
      sequence: 1,
      labs: false,
      kind: 'runtime',
      level: 'info',
      tag: 'AppRun',
      message: 'app_run.start',
      data: {
        'buildMode': 'release',
        'buildRevision': 'private',
        'buildSource': 'clean'
      },
    ).fields;
    expect(fields['buildMode'], 'debug');
    expect(fields['buildSource'], 'unknown');
    expect(fields.containsKey('buildRevision'), isFalse);
    expect(jsonEncode(fields), isNot(contains('private')));
  });

  test('build revision and source accept only bounded build metadata', () {
    Map<String, Object> capture(String revision, String source) =>
        DiagnosticEvent.capture(
          timestamp: DateTime.utc(2026),
          startup: 1,
          sequence: 1,
          labs: false,
          kind: 'runtime',
          level: 'info',
          tag: 'AppRun',
          message: 'app_run.start',
          buildRevision: revision,
          buildSource: source,
        ).fields;
    final revision = 'a' * 40;
    for (final source in ['clean', 'dirty']) {
      final fields = capture(revision, source);
      expect(fields['buildRevision'], revision);
      expect(fields['buildSource'], source);
    }
    for (final invalid in ['', 'private', 'a' * 41, '$revision\n']) {
      final fields = capture(invalid, 'clean');
      expect(fields.containsKey('buildRevision'), isFalse);
      expect(fields['buildSource'], 'unknown');
    }
    expect(capture(revision, 'private')['buildSource'], 'unknown');
  });

  test('attachment cleanup reports counts and duration without file details',
      () {
    final fields = DiagnosticEvent.capture(
        timestamp: DateTime.utc(2026, 12, 29),
        startup: 1,
        sequence: 1,
        labs: false,
        kind: 'runtime',
        level: 'info',
        tag: 'ManagedAttachmentCopies',
        message: 'attachments.cleanup',
        data: {
          'attachmentCount': 7,
          'deletedCount': 3,
          'elapsedMs': 19,
          'path': 'private',
          'digest': 'private',
        }).fields;
    expect(fields['module'], 'ManagedAttachmentCopies');
    expect(fields['event'], 'attachments.cleanup');
    expect(fields['attachmentCount'], 7);
    expect(fields['deletedCount'], 3);
    expect(fields['elapsedMs'], 19);
    expect(jsonEncode(fields), isNot(contains('private')));
  });

  test('only fixed values and numeric measurements can leave the app', () {
    final fields = event(1, message: 'tool.done private').fields;
    expect(fields, {
      '_time': '2026-12-29T00:00:00.000Z',
      'sessionId': 'run_5',
      'eventId': '5-1',
      'platform': isA<String>(),
      'buildMode': 'debug',
      'buildSource': 'unknown',
      'product': 'standard',
      'kind': 'trace',
      'level': 'info',
      'module': 'DecisionToolCallExecutor',
      'event': 'unstructured',
      'conversationId': 100,
      'turnId': 51,
      'stepId': 9,
      'toolName': 'Read',
      'totalMs': 21,
      'inputTokens': 13,
      'errorType': 'timeout',
    });
    expect(jsonEncode(fields), isNot(contains('private')));
    for (final level in ['debug', 'info', 'warning', 'error']) {
      for (final kind in ['trace', 'runtime', 'temp']) {
        final row = DiagnosticEvent.capture(
            timestamp: DateTime.now(),
            startup: 1,
            sequence: 1,
            labs: true,
            level: level,
            kind: kind,
            tag: 'private',
            message: 'private',
            data: {'toolName': 'private', 'apiStyle': 'private', 'tokens': 5});
        expect(row.fields['level'], level);
        expect(row.fields['kind'], kind);
        expect(jsonEncode(row.fields), isNot(contains('private')));
      }
    }
  });

  test('agent failure and retry telemetry keeps only safe diagnostics', () {
    Map<String, Object> capture(String message, Map<String, dynamic> data) =>
        DiagnosticEvent.capture(
          timestamp: DateTime.utc(2026, 12, 29),
          startup: 1,
          sequence: 1,
          labs: false,
          kind: 'trace',
          level: 'info',
          tag: 'ToolFailureGuard',
          message: message,
          data: data,
          synthetic: true,
        ).fields;

    final paused = capture('tool.paused', {
      'toolName': 'create_skill',
      'reason': 'tool_failure_limit_reached',
      'rawArguments': {'secret': 'private'},
    });
    expect(paused['failureReason'], 'tool_failure_limit_reached');
    expect(paused['toolName'], 'create_skill');
    expect(jsonEncode(paused), isNot(contains('private')));

    final failed = capture('tool.failed', {'error': 'private failure text'});
    expect(failed.containsKey('failureReason'), isFalse);
    expect(jsonEncode(failed), isNot(contains('private')));

    final retry = capture('planner.retry_scheduled', {
      'attempt': 2,
      'retryDelayMs': 800,
    });
    expect(retry['event'], 'planner.retry_scheduled');
    expect(retry['attempt'], 2);
    expect(retry['retryDelayMs'], 800);
  });

  test(
      'concurrent asynchronous planner events retain their owning run and request',
      () async {
    final manager = AgentRunManager();
    final barrier = Completer<void>();
    final events = <DiagnosticEvent>[];
    final jobs = [
      for (final group in [3, 7])
        manager.start(
            groupId: group,
            execute: (run) async {
              run.bindTurn(group * 2);
              await DiagnosticScope.request('planner_${group * 2}_1_123',
                  () async {
                if (group == 3) await barrier.future;
                events.add(event(group));
                if (group == 7) barrier.complete();
              });
              return AgentRunOutcome.completed;
            })!
    ];
    await Future.wait(jobs.map((run) => run.done));
    expect(events.map((e) => e.fields['conversationId']), [7, 3]);
    expect(events.map((e) => e.fields['turnId']), [14, 6]);
    expect(events.map((e) => e.fields['runId']), [2, 1]);
    expect(events.map((e) => e.fields['requestId']),
        ['planner_14_1_123', 'planner_6_1_123']);
    expect(event(4).fields.containsKey('runId'), isFalse);
  });

  test('child diagnostics keep the parent conversation and a distinct run',
      () async {
    final manager = AgentRunManager(maxConcurrentRuns: 1);
    final records = <DiagnosticEvent>[];
    final main = manager.start(
        groupId: 6,
        execute: (parent) async {
          parent.bindTurn(31);
          await manager
              .runChildren(parent: parent, maxConcurrentChildren: 1, children: [
            (child) async {
              records.add(event(1));
              return AgentRunOutcome.completed;
            },
          ]);
          records.add(event(2));
          return AgentRunOutcome.completed;
        })!;
    await main.done;
    expect(records.map((row) => row.fields['conversationId']), [6, 6]);
    expect(records.map((row) => row.fields['turnId']), [31, 31]);
    expect(records.map((row) => row.fields['runId']), [2, 1]);
  });

  test('rotation recovers after a failed append and retains one previous file',
      () async {
    final root = await Directory.systemTemp.createTemp();
    addTearDown(() => root.delete(recursive: true));
    final file = File('${root.path}/logs/app.log');
    final sink = NativeLogFileSink(file: file, maxBytes: 8);
    await sink.writeLine('lost');
    await file.parent.create();
    for (final line in ['old1', 'old2', 'last']) {
      await sink.writeLine(line);
    }
    expect(await file.readAsString(), 'last\n');
    expect(await File('${file.path}.1').readAsString(), 'old2\n');
  });

  group('outbox', () {
    late Directory dir;
    late DiagnosticUpload upload;
    late Future<http.Response> Function(List<dynamic>) reply;
    final attempts = <List<dynamic>>[];

    Future<DiagnosticUpload> open() => DiagnosticUpload.open(
        '${dir.path}/diagnostics.db',
        AxiomIngest('test',
            createClient: () => MockClient((request) async {
                  expect(request.followRedirects, isFalse);
                  expect(request.url.scheme, 'https');
                  expect(request.url.host, 'us-east-1.aws.edge.axiom.co');
                  expect(request.url.path, '/v1/ingest/flutter-ai-chat');
                  expect(request.headers['Authorization'], 'Bearer test');
                  final rows = jsonDecode(request.body) as List<dynamic>;
                  attempts.add(rows);
                  return reply(rows);
                })),
        factory: databaseFactoryFfi,
        capacity: 3);
    Future<http.Response> ok(List<dynamic> rows) async =>
        http.Response(jsonEncode({'ingested': rows.length, 'failed': 0}), 200);

    setUp(() async {
      attempts.clear();
      reply = ok;
      dir = await Directory.systemTemp.createTemp();
      upload = await open();
    });
    tearDown(() async {
      await upload.close();
      await dir.delete(recursive: true);
    });

    test('consent, offline restart, capacity, redaction and acknowledgement',
        () async {
      upload.record(event(0));
      await upload.flush();
      expect(attempts, isEmpty);
      await upload.setEnabled(true);
      reply = (_) => throw const SocketException('offline');
      for (int i = 1; i <= 4; i++) {
        upload.record(event(i));
      }
      await upload.flush();
      expect(upload.pending, 3);
      expect(upload.discarded, 1);
      expect(upload.issue, UploadIssue.temporarilyUnavailable);
      expect(jsonEncode(attempts), isNot(contains('private')));
      await upload.close();
      upload = await open();
      expect(upload.enabled, isTrue);
      expect(upload.pending, 3);
      reply = ok;
      await upload.flush();
      expect(attempts.length, 2);
      expect(attempts.first, attempts.last);
      expect(attempts.last.map((e) => e['eventId']), ['5-2', '5-3', '5-4']);
      expect(upload.pending, 0);
      expect(upload.lastSuccess, isNotNull);
    });

    test(
        'isolates a rejected row despite HTTP 200 and still sends later events',
        () async {
      await upload.setEnabled(true);
      reply = (rows) async => rows.any((r) => r['eventId'] == '5-2')
          ? http.Response(
              jsonEncode({'ingested': rows.length - 1, 'failed': 1}), 200)
          : await ok(rows);
      for (int i = 1; i <= 3; i++) {
        upload.record(event(i));
      }
      await upload.flush();
      expect(upload.discarded, 1);
      expect(upload.pending, 0);
      expect(attempts.last.single['eventId'], '5-3');
    });

    test(
        'redirects, invalid acknowledgements, rate limits and auth failures retain rows',
        () async {
      await upload.setEnabled(true);
      upload.record(event(1));
      for (final code in [307, 200, 400, 429, 503, 403]) {
        reply = (_) async => http.Response('{}', code);
        await upload.flush();
        expect(upload.pending, 1);
        expect(
            upload.issue,
            code == 403
                ? UploadIssue.credentials
                : UploadIssue.temporarilyUnavailable);
      }
      await upload.setEnabled(false);
      await upload.close();
      upload = await open();
      expect(upload.enabled, isFalse);
      expect(upload.pending, 0);
      await upload.setEnabled(true);
      await upload.flush();
      expect(attempts.length, 6);
    });

    test(
        'a failed cleanup cannot restore consent or later resend discarded rows',
        () async {
      await upload.setEnabled(true);
      reply = (_) async => http.Response('{}', 400);
      upload.record(event(1));
      await upload.flush();
      final db =
          await databaseFactoryFfi.openDatabase('${dir.path}/diagnostics.db');
      await db.execute(
          "CREATE TRIGGER refuse_delete BEFORE DELETE ON events BEGIN SELECT RAISE(ABORT, 'failure'); END");
      await upload.setEnabled(false);
      expect(upload.issue, UploadIssue.cleanupFailed);
      await db.execute('DROP TRIGGER refuse_delete');
      await upload.close();
      upload = await open();
      expect(upload.enabled, isFalse);
      await upload.setEnabled(true);
      await upload.flush();
      expect(upload.pending, 0);
      expect(attempts, hasLength(1));
    });

    test('automatic error flush and late response cannot erase a new opt-in',
        () async {
      final pending = Completer<http.Response>();
      final started = Completer<void>();
      reply = (_) {
        started.complete();
        return pending.future;
      };
      await upload.setEnabled(true);
      upload.record(event(1, level: 'error'));
      await started.future.timeout(const Duration(seconds: 5));
      final flush = upload.flush();
      await upload.setEnabled(false);
      await upload.setEnabled(true);
      upload.record(event(2));
      pending.complete(await ok([1]));
      await flush;
      reply = ok;
      await upload.flush();
      expect(attempts.last.single['eventId'], '5-2');
    });
  });

  testWidgets('diagnostics are opt-in and hide delivery details even on retry',
      (tester) async {
    final upload = _TestConsent();
    await tester.pumpWidget(MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(body: DiagnosticSettingsRow(upload: upload))));
    expect(upload.enabled, isFalse);
    expect(find.textContaining('不含聊天内容'), findsOneWidget);
    await tester.tap(find.text('诊断日志'));
    await tester.pumpAndSettle();
    expect(upload.enabled, isTrue);
    upload.simulate(UploadIssue.temporarilyUnavailable);
    await tester.pumpAndSettle();
    for (final detail in ['Axiom', '美国东部', '待上传', '上传', '立即上传', '重试']) {
      expect(find.textContaining(detail), findsNothing);
    }
    await tester.tap(find.text('诊断日志'));
    await tester.pumpAndSettle();
    expect(upload.enabled, isFalse);
    upload.simulate(UploadIssue.optOutFailed);
    await tester.pumpAndSettle();
    expect(find.textContaining('关闭设置未保存'), findsOneWidget);
    await tester.tap(find.text('重试关闭并清空'));
    await tester.pumpAndSettle();
    expect(upload.enabled, isFalse);
    expect(upload.issue, isNull);
  });
}

class _TestConsent extends ChangeNotifier implements DiagnosticUpload {
  @override
  bool enabled = false;
  @override
  int get pending => 0;
  @override
  int get discarded => 0;
  @override
  UploadIssue? issue;
  void simulate(UploadIssue problem) {
    issue = problem;
    notifyListeners();
  }

  @override
  DateTime? get lastSuccess => null;
  @override
  Future<void> setEnabled(bool value) async {
    enabled = value;
    issue = null;
    notifyListeners();
  }

  @override
  Future<void> close() async => dispose();
  @override
  Future<void> flush() => throw UnimplementedError();
  @override
  void record(DiagnosticEvent event) => throw UnimplementedError();
}
