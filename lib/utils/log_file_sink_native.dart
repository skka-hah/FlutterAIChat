import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import 'diagnostics/axiom_ingest.dart';
import 'diagnostics/diagnostic_upload.dart';
import 'log_file_sink_base.dart';

class NativeLogFileSink implements LogFileSink {
  NativeLogFileSink({
    required this.file,
    this.maxBytes = 8 * 1024 * 1024,
  });

  final File file;

  /// Rotate once, keeping at most two files in the private log directory.
  final int maxBytes;
  final List<_PendingLogWrite> _pending = <_PendingLogWrite>[];
  bool _draining = false;
  int _writeCallCount = 0;

  @visibleForTesting
  int get debugWriteCallCount => _writeCallCount;

  @override
  Future<DiagnosticUpload?> openDiagnosticUpload() async {
    if (!Platform.isAndroid && !Platform.isIOS) return null;
    final support = file.parent.parent;
    final root = Platform.isAndroid
        ? path.join(support.parent.path, 'no_backup')
        : (await getApplicationCacheDirectory()).path;
    final credential = File(path.join(root, 'diagnostics.token'));
    if (!await credential.exists()) return null;
    final token = (await credential.readAsString()).trim();
    if (!RegExp(r'^xaat-[A-Za-z0-9_-]{20,100}$').hasMatch(token)) return null;
    return DiagnosticUpload.open(
        path.join(root, 'diagnostics.db'), AxiomIngest(token));
  }

  @override
  String get filePath => file.path;

  @override
  Future<void> writeLine(String line) {
    var bytes = utf8.encode('$line\n');
    if (bytes.length > maxBytes) {
      bytes = utf8.encode('[oversized local log omitted]\n');
    }
    final entry = _PendingLogWrite(bytes);
    _pending.add(entry);
    if (!_draining) {
      _draining = true;
      unawaited(_drain());
    }
    return entry.completer.future;
  }

  Future<void> _drain() async {
    try {
      while (_pending.isNotEmpty) {
        final batch = List<_PendingLogWrite>.of(_pending);
        _pending.clear();
        try {
          await _flushBatch(batch);
        } catch (_) {
          // A full disk or missing directory must neither break the app nor
          // poison subsequent writes.
        } finally {
          for (final entry in batch) {
            if (!entry.completer.isCompleted) {
              entry.completer.complete();
            }
          }
        }
      }
    } finally {
      _draining = false;
      if (_pending.isNotEmpty) {
        _draining = true;
        unawaited(_drain());
      }
    }
  }

  Future<void> _flushBatch(List<_PendingLogWrite> batch) async {
    var currentSize = await file.exists() ? await file.length() : 0;
    final buffer = BytesBuilder(copy: false);

    Future<void> writeBuffer() async {
      if (buffer.isEmpty) return;
      final chunk = buffer.takeBytes();
      _writeCallCount += 1;
      await file.writeAsBytes(
        chunk,
        mode: FileMode.append,
        flush: true,
      );
      currentSize += chunk.length;
    }

    for (final entry in batch) {
      final nextLength = entry.bytes.length;
      if (currentSize + buffer.length + nextLength > maxBytes) {
        await writeBuffer();
        if (currentSize > 0 && await file.exists()) {
          await file.rename('${file.path}.1');
        }
        currentSize = 0;
      }
      buffer.add(entry.bytes);
    }
    await writeBuffer();
  }
}

class _PendingLogWrite {
  _PendingLogWrite(this.bytes);

  final List<int> bytes;
  final Completer<void> completer = Completer<void>();
}

Future<LogFileSink?> createPlatformLogFileSink() async {
  final appSupportDirectory = await getApplicationSupportDirectory();
  final logsDirectory = Directory(path.join(appSupportDirectory.path, 'logs'));
  await logsDirectory.create(recursive: true);
  final file = File(path.join(logsDirectory.path, 'app.log'));
  if (!await file.exists()) {
    await file.create(recursive: true);
  }
  return NativeLogFileSink(file: file);
}
