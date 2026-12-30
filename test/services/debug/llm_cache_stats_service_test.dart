import 'dart:io';

import 'package:ai_chat/services/debug/llm_cache_stats_service.dart';
import 'package:flutter_test/flutter_test.dart';

const _earlier =
    '2026-05-26T10:00:00.000+08:00 INFO [trace] [ConfigurableHttpLLM] llm.request.done';
const _later =
    '2026-05-26T10:00:01.000+08:00 INFO [trace] [ConfigurableHttpLLM] llm.request.done';
const _latest =
    '2026-05-26T10:00:02.000+08:00 INFO [trace] [ConfigurableHttpLLM] llm.request.done';

void main() {
  test('reads the configured native trace file', () async {
    final directory = await Directory.systemTemp.createTemp('cache_stats_');
    addTearDown(() => directory.delete(recursive: true));
    final log = File.fromUri(directory.uri.resolve('app.log'));
    await log.writeAsString(
      '$_later apiStyle=responses purpose=planner inputTokens=80 cachedInputTokens=0\n',
    );
    final projection = await LlmCacheStatsService(
      logFilePathProvider: () => log.path,
    ).readRecentStats();

    expect(projection.summary.totalRequests, 1);
    expect(projection.summary.tokenHitRate, 0);
  });

  test('filters planner requests by their logged owner before the sample limit',
      () async {
    final directory = await Directory.systemTemp.createTemp('cache_stats_');
    addTearDown(() => directory.delete(recursive: true));
    final log = File.fromUri(directory.uri.resolve('app.log'));
    await log.writeAsString([
      '$_earlier sessionId=run_5 requestId=planner_42_8_1 groupId=42 runId=3 '
          'turnId=8 label=native_planner purpose=planner inputTokens=100 cachedInputTokens=60',
      '$_later groupId=42 label=native_planner purpose=planner inputTokens=100 cachedInputTokens=0',
      '$_latest groupId=42 purpose=summary inputTokens=100 cachedInputTokens=80',
      '$_latest groupId=19 model=alias groupId=42 purpose=planner inputTokens=100 cachedInputTokens=80',
      '$_latest model=unbound groupId=42 purpose=planner inputTokens=100 cachedInputTokens=80',
    ].join('\n'));
    final projection = await LlmCacheStatsService(
      logFilePathProvider: () => log.path,
    ).readRecentPlannerStatsForGroup(42, sampleSize: 2);

    expect(projection.recentRequests.map((record) => record.groupId), [42, 42]);
    expect(projection.recentRequests.map((record) => record.hitInputTokens),
        [0, 60]);
    expect(projection.summary.totalRequests, 2);
    expect(projection.summary.tokenHitRate, 0.3);
  });

  test(
      'excludes unreported requests from both rates and includes explicit zero',
      () async {
    final projection = await LlmCacheStatsService().readFromLines([
      '$_earlier apiStyle=responses model=example results purpose=planner inputTokens=100 cachedInputTokens=60',
      '$_later apiStyle=chatCompletions purpose=summary inputTokens=50',
      '$_latest apiStyle=responses purpose=planner inputTokens=60 cachedInputTokens=0',
    ]);

    expect(
      projection.recentRequests.map((record) => record.hitInputTokens),
      orderedEquals([0, null, 60]),
    );
    expect(
      projection.recentRequests.map((record) => record.inputTokens),
      orderedEquals([60, 50, 100]),
    );
    expect(projection.recentRequests.last.modelName, 'example results');
    expect(projection.summary.totalRequests, 3);
    expect(projection.summary.requestsWithCacheUsage, 2);
    expect(projection.summary.hitRequests, 1);
    expect(projection.summary.totalInputTokens, 160);
    expect(projection.summary.hitInputTokens, 60);
    expect(projection.summary.requestHitRate, 0.5);
    expect(projection.summary.tokenHitRate, 0.375);
    expect(projection.bucketsByPurpose.first.key, 'planner');
    final summary = projection.bucketsByPurpose.last;
    expect(summary.key, 'summary');
    expect(summary.summary.tokenHitRate, isNull);
    expect(summary.summary.requestHitRate, isNull);
  });

  test('counts Anthropic cached partitions and avoids double counting aliases',
      () async {
    final projection = await LlmCacheStatsService().readFromLines([
      '$_earlier apiStyle=anthropicMessages inputTokens=120 cacheReadInputTokens=90 cacheWriteInputTokens=30',
      '$_later apiStyle=chatCompletions inputTokens=80 cachedInputTokens=20 cacheReadInputTokens=20 cacheMissInputTokens=60',
    ]);

    expect(projection.summary.hitRequests, 2);
    expect(projection.summary.totalInputTokens, 320);
    expect(projection.summary.hitInputTokens, 110);
    expect(projection.recentRequests.last.uncachedInputTokens, 150);
    expect(projection.bucketsByApiStyle.map((bucket) => bucket.key),
        unorderedEquals(['anthropicMessages', 'chatCompletions']));
  });

  test('reads canonical counts and evidence without scanning raw provider data',
      () async {
    final projection = await LlmCacheStatsService().readFromLines([
      '$_earlier apiStyle=anthropicMessages inputTokens=15 cacheReadInputTokens=75 cacheWriteInputTokens=10 '
          'totalInputTokens=100 cacheHitInputTokens=75 cacheUncachedInputTokens=25 outputTokens=12 '
          'requestId=llm_1 turnId=9 prefixChange=appendOnly prefixScope=sameTurn sharedContextItems=4 previousContextItems=4 '
          'usageKeys=[unexpectedText prefixChange=system totalInputTokens=3] '
          'rawUsage={unexpectedText:input prefixChange=tools totalInputTokens=0}',
    ]);

    final record = projection.recentRequests.single;
    expect(record.totalInputTokens, 100);
    expect(record.hitInputTokens, 75);
    expect(record.uncachedInputTokens, 25);
    expect(record.outputTokens, 12);
    expect(record.requestId, 'llm_1');
    expect(record.turnId, 9);
    expect(record.prefixChange, 'appendOnly');
    expect(record.prefixScope, 'sameTurn');
    expect(record.sharedContextItems, 4);
    expect(record.previousContextItems, 4);
  });

  test('can count a reported hit when the input total is unavailable',
      () async {
    final projection = await LlmCacheStatsService().readFromLines([
      '$_earlier apiStyle=responses cachedInputTokens=60',
    ]);

    expect(projection.summary.requestHitRate, 1);
    expect(projection.summary.tokenHitRate, isNull);
  });

  test('ignores invalid lines and keeps only recent matching requests',
      () async {
    final projection = await LlmCacheStatsService().readFromLines(
      [
        'bad line',
        '2026-05-26T10:00:00.000+08:00 INFO [runtime] [ConfigurableHttpLLM] llm.request.done inputTokens=100 cachedInputTokens=10',
        '$_earlier apiStyle=responses inputTokens=50 cachedInputTokens=20',
        '$_later apiStyle=responses inputTokens=60 cachedInputTokens=30',
        '$_later.other inputTokens=10 cachedInputTokens=10',
      ],
      sampleSize: 1,
    );

    expect(projection.summary.totalRequests, 1);
    expect(projection.recentRequests.single.inputTokens, 60);
    expect(projection.recentRequests.single.cachedInputTokens, 30);
  });

  test('returns warning when no cache usage is available', () async {
    final projection = await LlmCacheStatsService().readFromLines([
      '$_later apiStyle=responses estimatedInputTokens=88 totalMs=700 cacheStrategy=observeOnly',
    ]);

    expect(projection.summary.totalRequests, 1);
    expect(projection.summary.requestsWithCacheUsage, 0);
    expect(projection.recentRequests.single.estimatedInputTokens, 88);
    expect(projection.warningMessage, '服务商未返回缓存读取用量。');
  });

  test('returns warning when log file path is unavailable', () async {
    final projection =
        await LlmCacheStatsService(logFilePathProvider: () => null)
            .readRecentStats();

    expect(projection.summary.totalRequests, 0);
    expect(projection.warningMessage, contains('当前平台无本地日志文件'));
  });
}
