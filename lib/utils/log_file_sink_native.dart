import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import 'diagnostics/axiom_ingest.dart';
import 'diagnostics/diagnostic_upload.dart';
import 'log_file_sink_base.dart';
import 'serial_operations.dart';

class NativeLogFileSink implements LogFileSink {
  NativeLogFileSink({
    required this.file,
    this.maxBytes = 8 * 1024 * 1024,
  });

  final File file;

  /// Rotate once, keeping at most two files in the private log directory.
  final int maxBytes;
  final _writes = SerialOperations();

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
    return _writes.run(() async {
      var bytes = utf8.encode('$line\n');
      if (bytes.length > maxBytes) {
        bytes = utf8.encode('[oversized local log omitted]\n');
      }
      if (await file.exists() &&
          await file.length() + bytes.length > maxBytes) {
        await file.rename('${file.path}.1');
      }
      await file.writeAsBytes(
        bytes,
        mode: FileMode.append,
        flush: true,
      );
    }).catchError((Object _) {
      // A full disk must neither break the app nor poison subsequent writes.
    });
  }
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
