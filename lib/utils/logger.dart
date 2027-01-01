import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show appFlavor;
import 'package:flutter/widgets.dart' show AppLifecycleListener;

import 'diagnostics/diagnostic_event.dart';
import 'diagnostics/diagnostic_upload.dart';
import 'log_file_sink.dart';
import 'log_file_sink_base.dart';

/// 日志用途分类。
enum LogKind {
  runtime,
  trace,
  temp,
}

/// 日志级别。
enum LogLevel {
  debug,
  info,
  warning,
  error,
}

extension on LogLevel {
  String get label {
    switch (this) {
      case LogLevel.debug:
        return 'DEBUG';
      case LogLevel.info:
        return 'INFO';
      case LogLevel.warning:
        return 'WARN';
      case LogLevel.error:
        return 'ERROR';
    }
  }
}

/// 应用统一日志入口。
///
/// - `runtime`：正式运行日志，默认同时输出控制台，原生平台追加写入本地文件
/// - `trace`：关键链路观察日志，用于 turn/tool/planner/LLM 链路排障
/// - `temp`：临时调试日志，必须显式调用，方便后续检索和清理
class Logger {
  static LogFileSink? _fileSink;
  static bool _initialized = false;
  static String? _sessionId;
  static int _startup = 0;
  static int _sequence = 0;
  static DiagnosticUpload? _upload;
  static final _mutedScope = Object();

  /// Omits nested logs while executing a task with private background content.
  static T inMutedScope<T>(T Function() execute) =>
      runZoned(execute, zoneValues: {_mutedScope: true});

  /// Null unless a mobile write-only credential was privately provisioned.
  static DiagnosticUpload? get diagnostics => _upload;

  /// 当前原生日志文件路径；Web 环境下为 `null`。
  static String? get logFilePath => _fileSink?.filePath;

  /// 初始化日志系统。
  ///
  /// 原生平台会准备 `logs/app.log`；Web 仅保留控制台输出。
  static Future<void> initialize() async {
    if (_initialized) {
      return;
    }
    _initialized = true;
    _startup = DateTime.now().microsecondsSinceEpoch;
    _sessionId = 'run_$_startup';
    try {
      _fileSink = await createLogFileSink();
      _upload = await _fileSink?.openDiagnosticUpload();
      if (_upload != null) {
        // App-wide listener has the same process lifetime as Logger.
        AppLifecycleListener(onPause: () => unawaited(_upload?.flush()));
      }
    } catch (_) {
      // Logging must not prevent startup when private storage is unavailable.
    }
    runtime(
      'AppRun',
      'app_run.start',
      data: {
        'sessionId': _sessionId,
        if (_fileSink != null) 'logFile': _fileSink!.filePath,
        if (_fileSink == null) 'mode': 'console_only',
      },
    );
  }

  static void d(String tag, String message) {
    runtime(tag, message, level: LogLevel.debug);
  }

  static void i(String tag, String message) {
    runtime(tag, message);
  }

  static void w(String tag, String message) {
    runtime(tag, message, level: LogLevel.warning);
  }

  static void e(String tag, String message, [dynamic error]) {
    _log(
      kind: LogKind.runtime,
      tag: tag,
      message: message,
      error: error,
      level: LogLevel.error,
    );
  }

  static void runtime(
    String tag,
    String message, {
    LogLevel level = LogLevel.info,
    Map<String, dynamic>? data,
  }) {
    _log(
      kind: LogKind.runtime,
      level: level,
      tag: tag,
      message: message,
      data: data,
    );
  }

  static void trace(
    String tag,
    String message, {
    LogLevel level = LogLevel.info,
    Map<String, dynamic>? data,
  }) {
    _log(
      kind: LogKind.trace,
      level: level,
      tag: tag,
      message: message,
      data: data,
    );
  }

  static void temp(
    String tag,
    String message, {
    LogLevel level = LogLevel.debug,
    String? reason,
    Map<String, dynamic>? data,
  }) {
    if (kReleaseMode) return;
    final payload = <String, dynamic>{
      if (reason != null && reason.trim().isNotEmpty) 'reason': reason.trim(),
      ...?data,
    };
    _log(
      kind: LogKind.temp,
      level: level,
      tag: tag,
      message: message,
      data: payload.isEmpty ? null : payload,
    );
  }

  static void _log({
    required LogKind kind,
    required LogLevel level,
    required String tag,
    required String message,
    Object? error,
    Map<String, dynamic>? data,
  }) {
    if (Zone.current[_mutedScope] == true) return;
    final now = DateTime.now();
    final upload = _upload;
    if (upload != null && upload.enabled) {
      upload.record(DiagnosticEvent.capture(
        timestamp: now,
        startup: _startup,
        sequence: ++_sequence,
        labs: appFlavor == 'labs',
        kind: kind.name,
        level: level.name,
        tag: tag,
        message: message,
        data: data,
        error: error,
      ));
    }
    final line = _formatLine(
      timestamp: now,
      kind: kind,
      level: level,
      tag: tag,
      message: error == null ? message : '$message error=${_stringify(error)}',
      data: data,
    );
    if (!kReleaseMode) {
      debugPrint(line);
    }
    unawaited(_fileSink?.writeLine(line));
  }

  static String _formatLine({
    required DateTime timestamp,
    required LogKind kind,
    required LogLevel level,
    required String tag,
    required String message,
    Map<String, dynamic>? data,
  }) {
    final buffer = StringBuffer()
      ..write(formatTimestampForLog(timestamp))
      ..write(' ')
      ..write(level.label)
      ..write(' [')
      ..write(kind.name)
      ..write('] [')
      ..write(tag)
      ..write('] ')
      ..write(_normalize(message));

    final payload = <String, dynamic>{
      if ((_sessionId ?? '').isNotEmpty) 'sessionId': _sessionId,
      ...?data,
    };
    final suffix = _formatKeyValues(payload);
    if (suffix.isNotEmpty) {
      buffer
        ..write(' ')
        ..write(suffix);
    }
    return buffer.toString();
  }

  @visibleForTesting
  static String formatTimestampForLog(DateTime timestamp) {
    final local = timestamp.toLocal();
    final offset = local.timeZoneOffset;
    final sign = offset.isNegative ? '-' : '+';
    final absoluteOffset = offset.abs();
    final hours = absoluteOffset.inHours.toString().padLeft(2, '0');
    final minutes = (absoluteOffset.inMinutes % 60).toString().padLeft(2, '0');
    return '${local.toIso8601String()}$sign$hours:$minutes';
  }

  static String _formatKeyValues(Map<String, dynamic>? data) {
    if (data == null || data.isEmpty) {
      return '';
    }

    final parts = <String>[];
    data.forEach((key, value) {
      if (value == null) {
        return;
      }
      parts.add('$key=${_formatValue(value)}');
    });
    return parts.join(' ');
  }

  static String _formatValue(dynamic value) {
    if (value is List) {
      final items = value.map(_formatValue).join(',');
      return '[${_truncate(items)}]';
    }
    if (value is Map<String, dynamic>) {
      final entries = value.entries
          .map((entry) => '${entry.key}:${_formatValue(entry.value)}')
          .join(',');
      return '{${_truncate(entries)}}';
    }
    return _truncate(_normalize(_stringify(value)));
  }

  static String _stringify(dynamic value) {
    if (value is StackTrace) {
      return value.toString();
    }
    return '$value';
  }

  static String _normalize(String value) {
    return value.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  static String _truncate(String value, {int maxLength = 240}) {
    if (value.length <= maxLength) {
      return value;
    }
    return '${value.substring(0, maxLength - 3)}...';
  }
}
