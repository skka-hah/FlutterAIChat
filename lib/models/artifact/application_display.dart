/// Display presentation chosen for a standalone application.
enum ApplicationDisplayMode {
  utility('utility'),
  immersive('immersive');

  const ApplicationDisplayMode(this.wireValue);

  /// Stable identifier persisted in create_application tool results.
  final String wireValue;

  static ApplicationDisplayMode fromSaved(Object? value) {
    if (value is! String) return utility;
    return values.where((mode) => mode.wireValue == value).firstOrNull ??
        utility;
  }

  static ApplicationDisplayMode? tryParse(Object? value) {
    if (value is! String) return null;
    return values.where((mode) => mode.wireValue == value).firstOrNull;
  }
}

/// Preferred screen orientation while an application is open in the foreground.
enum ApplicationOrientation {
  auto('auto'),
  portrait('portrait'),
  landscape('landscape');

  const ApplicationOrientation(this.wireValue);

  /// Stable identifier persisted in create_application tool results.
  final String wireValue;

  static ApplicationOrientation fromSaved(Object? value) {
    if (value is! String) return auto;
    return values.where((item) => item.wireValue == value).firstOrNull ?? auto;
  }

  static ApplicationOrientation? tryParse(Object? value) {
    if (value is! String) return null;
    return values.where((item) => item.wireValue == value).firstOrNull;
  }
}

/// Sanitized, bounded runtime error reported by an application document.
class ApplicationRuntimeError {
  const ApplicationRuntimeError({
    required this.kind,
    required this.message,
    this.line,
    this.column,
  });

  /// Event category such as 'error' or 'unhandledrejection'.
  final String kind;

  /// Bounded error summary without host filesystem paths.
  final String message;

  /// Optional 1-based line number inside the sandboxed script.
  final int? line;

  /// Optional 1-based column number inside the sandboxed script.
  final int? column;

  static const int maxMessageLength = 320;

  /// Build from an untrusted sandbox envelope, sanitizing paths and length.
  factory ApplicationRuntimeError.fromWire(Map<Object?, Object?> request) {
    final rawKind = request['kind'];
    final kind = rawKind == 'unhandledrejection' ? 'unhandledrejection' : 'error';
    final rawMessage = request['message'];
    final sanitized = sanitizeMessage(rawMessage is String ? rawMessage : '');
    final rawLine = request['line'];
    final rawCol = request['column'];
    return ApplicationRuntimeError(
      kind: kind,
      message: sanitized,
      line: rawLine is int && rawLine > 0 ? rawLine : null,
      column: rawCol is int && rawCol > 0 ? rawCol : null,
    );
  }

  static String sanitizeMessage(String raw) {
    var text = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
    // Redact accidental file://, content:// or native path fragments.
    text = text.replaceAll(RegExp(r'(?:file|content)://[^\s)]+'), '<sandbox>');
    text = text.replaceAll(
      RegExp(
          r'/(?:private/)?(?:Users|var|data|storage|home|sdcard|mnt|android_asset)/[^\s:)]+'),
      '<sandbox>',
    );
    if (text.isEmpty) return 'Script error';
    final runes = text.runes;
    if (runes.length > maxMessageLength) {
      text = '${String.fromCharCodes(runes.take(maxMessageLength - 1))}…';
    }
    return text;
  }

  /// Short single-line location suffix such as ' (L12:4)'.
  String get locationLabel {
    if (line == null) return '';
    return column == null ? ' (L$line)' : ' (L$line:$column)';
  }

  /// Concise diagnostic for UI display.
  String formatForUser() => '$message$locationLabel';

  /// Structured draft prompt handed back to the owning chat (never auto-sent).
  String formatForAssistant({
    required String title,
    required String sourcePath,
  }) {
    final location = line == null
        ? ''
        : column == null
            ? '（第 $line 行）'
            : '（第 $line 行第 $column 列）';
    return '应用「$title」（$sourcePath）运行时发生错误$location：$message\n请先 Read 检查源码并 Edit 修复这个问题。';
  }
}
