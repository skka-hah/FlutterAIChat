import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

const _saveChannel = MethodChannel('ai_chat/conversation_file_save');

/// Whether a separate system "Save as" picker is available on this platform.
bool get supportsConversationFileSave =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

/// Saves a copy of [bytes] using [name] as the suggested filename.
///
/// Returns false only if the user dismissed the picker. Picker and write
/// errors propagate so callers can distinguish failure from cancellation.
Future<bool> saveConversationFile({
  required String name,
  required String mimeType,
  required Uint8List bytes,
}) async {
  if (!supportsConversationFileSave) {
    throw UnsupportedError('System document export is unavailable');
  }
  final filename = name.trim();
  if (filename.isEmpty ||
      filename == '.' ||
      filename == '..' ||
      filename.contains(RegExp(r'[\\/\x00]'))) {
    throw ArgumentError('Expected a filename without a path');
  }
  final type = mimeType.split(';').first.trim();
  if (type.isEmpty) throw ArgumentError('Missing document MIME type');
  final saved = await _saveChannel.invokeMethod<bool>('save', {
    'name': filename,
    'mimeType': type,
    'bytes': bytes,
  });
  if (saved == null) throw StateError('Missing document picker result');
  return saved;
}
