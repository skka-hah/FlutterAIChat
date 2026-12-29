import 'diagnostics/diagnostic_upload.dart';

abstract class LogFileSink {
  String get filePath;

  Future<void> writeLine(String line);

  /// Only available to privately provisioned mobile installations.
  Future<DiagnosticUpload?> openDiagnosticUpload();
}
