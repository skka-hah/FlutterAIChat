import 'dart:io';

import 'package:ai_chat/models/debug/debug_cache_panel_projection.dart';
import 'package:ai_chat/models/debug/llm_cache_request_record.dart';
import 'package:ai_chat/models/debug/llm_cache_stats_bucket.dart';
import 'package:ai_chat/models/debug/llm_cache_stats_summary.dart';
import 'package:ai_chat/utils/logger.dart';
import 'package:flutter/foundation.dart';

typedef LogFilePathProvider = String? Function();

/// Builds cache hit rate statistics by parsing local model request trace logs.
class LlmCacheStatsService {
  LlmCacheStatsService({
    LogFilePathProvider? logFilePathProvider,
  }) : _logFilePathProvider = logFilePathProvider ?? (() => Logger.logFilePath);

  final LogFilePathProvider _logFilePathProvider;

  static final _requestDone = RegExp(
    r'^(\S+) \w+ \[trace\] \[ConfigurableHttpLLM\] llm\.request\.done(?: |$)',
  );
  // The logger writes the owner before model names and other free-form fields.
  static final _ownerField = RegExp(
    r'^(?:sessionId=\S+ )?(?:requestId=\S+ )?groupId=([1-9]\d*)(?: |$)',
  );
  static final _opaqueUsageField = RegExp(r' (?:usageKeys|rawUsage)=');
  static final _field = RegExp(r'(?:^| )([A-Za-z0-9_.-]+)=');

  /// Reads completed requests across conversations from the current native log.
  Future<DebugCachePanelProjection> readRecentStats({
    int sampleSize = 100,
  }) =>
      _readRecentStats(sampleSize: sampleSize);

  /// Reads recent completed planner requests belonging to one conversation.
  Future<DebugCachePanelProjection> readRecentPlannerStatsForGroup(
    int groupId, {
    int sampleSize = 100,
  }) =>
      _readRecentStats(sampleSize: sampleSize, plannerGroupId: groupId);

  Future<DebugCachePanelProjection> _readRecentStats({
    required int sampleSize,
    int? plannerGroupId,
  }) async {
    final logFilePath = _logFilePathProvider();
    if (logFilePath == null || logFilePath.trim().isEmpty) {
      return _buildProjection(
        const <LlmCacheRequestRecord>[],
        sampleSize: sampleSize,
        sourceLogPath: logFilePath,
        warningMessage: '当前平台无本地日志文件',
      );
    }
    // Native logs can be several MiB. Decode and parse off the UI isolate.
    return compute(_readLogFile, (logFilePath, sampleSize, plannerGroupId));
  }

  static Future<DebugCachePanelProjection> _readLogFile(
    (String, int, int?) sample,
  ) async {
    final (logFilePath, sampleSize, plannerGroupId) = sample;
    try {
      final lines = await File(logFilePath).readAsLines();
      return _projectLines(
        lines,
        sampleSize: sampleSize,
        sourceLogPath: logFilePath,
        plannerGroupId: plannerGroupId,
      );
    } on FileSystemException {
      return _buildProjection(
        const <LlmCacheRequestRecord>[],
        sampleSize: sampleSize,
        sourceLogPath: logFilePath,
        warningMessage: '无法读取缓存统计日志',
      );
    }
  }

  /// Parses a bounded sample, most recent request first.
  Future<DebugCachePanelProjection> readFromLines(
    List<String> lines, {
    int sampleSize = 100,
    String? sourceLogPath,
  }) async =>
      _projectLines(
        lines,
        sampleSize: sampleSize,
        sourceLogPath: sourceLogPath,
      );

  static DebugCachePanelProjection _projectLines(
    List<String> lines, {
    required int sampleSize,
    required String? sourceLogPath,
    int? plannerGroupId,
  }) {
    final records = <LlmCacheRequestRecord>[];
    for (final line in lines.reversed) {
      if (records.length >= sampleSize) break;
      final record = _parseLine(line);
      if (record == null) continue;
      if (plannerGroupId != null &&
          (record.groupId != plannerGroupId || record.purpose != 'planner')) {
        continue;
      }
      records.add(record);
    }
    return _buildProjection(
      records,
      sampleSize: sampleSize,
      sourceLogPath: sourceLogPath,
      warningMessage:
          plannerGroupId != null && records.isEmpty ? '本对话暂无已完成的规划记录' : null,
    );
  }

  static DebugCachePanelProjection _buildProjection(
    List<LlmCacheRequestRecord> recentRequests, {
    required int sampleSize,
    required String? sourceLogPath,
    String? warningMessage,
  }) {
    final summary = _buildSummary(recentRequests);
    var effectiveWarning = warningMessage;
    if (effectiveWarning == null && recentRequests.isEmpty) {
      effectiveWarning = '暂无模型请求记录。完成一次本地对话后刷新查看。';
    } else if (effectiveWarning == null &&
        summary.requestsWithCacheUsage == 0) {
      effectiveWarning = '服务商未返回缓存读取用量。';
    }

    return DebugCachePanelProjection(
      sampleSize: sampleSize,
      sourceLogPath: sourceLogPath,
      summary: summary,
      bucketsByApiStyle:
          _buildBuckets(recentRequests, (record) => record.apiStyle),
      bucketsByPurpose:
          _buildBuckets(recentRequests, (record) => record.purpose),
      recentRequests: recentRequests,
      warningMessage: effectiveWarning,
    );
  }

  static LlmCacheStatsSummary _buildSummary(
      List<LlmCacheRequestRecord> records) {
    var requestsWithCacheUsage = 0;
    var hitRequests = 0;
    var totalInputTokens = 0;
    var hitInputTokens = 0;
    for (final record in records) {
      final readTokens = record.hitInputTokens;
      if (readTokens == null) continue;
      requestsWithCacheUsage += 1;
      if (readTokens > 0) hitRequests += 1;
      final inputTokens = record.totalInputTokens;
      if (inputTokens != null && inputTokens >= readTokens) {
        totalInputTokens += inputTokens;
        hitInputTokens += readTokens;
      }
    }
    return LlmCacheStatsSummary(
      totalRequests: records.length,
      requestsWithCacheUsage: requestsWithCacheUsage,
      hitRequests: hitRequests,
      totalInputTokens: totalInputTokens,
      hitInputTokens: hitInputTokens,
    );
  }

  static List<LlmCacheStatsBucket> _buildBuckets(
    List<LlmCacheRequestRecord> records,
    String? Function(LlmCacheRequestRecord record) bucketKey,
  ) {
    final grouped = <String, List<LlmCacheRequestRecord>>{};
    for (final record in records) {
      grouped.putIfAbsent(bucketKey(record) ?? 'unknown', () => []).add(record);
    }
    final buckets = grouped.entries
        .map((entry) => LlmCacheStatsBucket(
              key: entry.key,
              summary: _buildSummary(entry.value),
            ))
        .toList(growable: false);
    buckets.sort((left, right) =>
        right.summary.totalRequests.compareTo(left.summary.totalRequests));
    return buckets;
  }

  static LlmCacheRequestRecord? _parseLine(String line) {
    final requestDone = _requestDone.firstMatch(line);
    if (requestDone == null) return null;
    final timestamp = DateTime.tryParse(requestDone.group(1)!);
    if (timestamp == null) return null;

    final payload = line.substring(requestDone.end);
    final opaqueUsage = _opaqueUsageField.firstMatch(payload);
    final values = _parseKeyValues(payload.substring(0, opaqueUsage?.start));
    return LlmCacheRequestRecord(
      timestamp: timestamp,
      apiStyle: values['apiStyle'],
      modelName: values['model'],
      purpose: values['purpose'],
      cacheStrategy: values['cacheStrategy'],
      estimatedInputTokens: _tryParseInt(values['estimatedInputTokens']),
      inputTokens: _tryParseInt(values['inputTokens']),
      outputTokens: _tryParseInt(values['outputTokens']),
      cachedInputTokens: _tryParseInt(values['cachedInputTokens']),
      cacheReadInputTokens: _tryParseInt(values['cacheReadInputTokens']),
      cacheWriteInputTokens: _tryParseInt(values['cacheWriteInputTokens']),
      cacheMissInputTokens: _tryParseInt(values['cacheMissInputTokens']),
      reportedTotalInputTokens: _tryParseInt(values['totalInputTokens']),
      reportedHitInputTokens: _tryParseInt(values['cacheHitInputTokens']),
      reportedUncachedInputTokens:
          _tryParseInt(values['cacheUncachedInputTokens']),
      totalMs: _tryParseInt(values['totalMs']),
      firstChunkMs: _tryParseInt(values['firstChunkMs']),
      requestId: values['requestId'],
      groupId: _tryParseInt(_ownerField.firstMatch(payload)?.group(1)),
      turnId: _tryParseInt(values['turnId']),
      prefixChange: values['prefixChange'],
      prefixScope: values['prefixScope'],
      sharedContextItems: _tryParseInt(values['sharedContextItems']),
      previousContextItems: _tryParseInt(values['previousContextItems']),
    );
  }

  static Map<String, String> _parseKeyValues(String payload) {
    final fields = <String, String>{};
    final matches = _field.allMatches(payload).toList();
    for (var index = 0; index < matches.length; index++) {
      final match = matches[index];
      final next = index + 1 < matches.length ? matches[index + 1].start : null;
      final value = payload.substring(match.end, next).trim();
      if (value.isNotEmpty) fields[match.group(1)!] = value;
    }
    return fields;
  }

  static int? _tryParseInt(String? value) {
    final parsed = int.tryParse(value ?? '');
    return parsed != null && parsed >= 0 ? parsed : null;
  }
}
