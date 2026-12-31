import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../models/chat/chat_attachment.dart';
import '../../utils/logger.dart';
import '../attachments/chat_attachment_storage_service.dart';

typedef ApplicationSnapshotCaptureBytes = Future<Uint8List?> Function({
  int? webViewIdentifier,
});

/// Captures a bounded JPEG snapshot of the active standalone application WebView
/// and persists it as a ready composer image attachment.
class ApplicationSnapshotService {
  ApplicationSnapshotService({
    ApplicationSnapshotCaptureBytes? captureBytes,
  }) : _captureBytes = captureBytes ?? _defaultCaptureBytes;

  static const String channelName = 'ai_chat/application_snapshot';
  static const String captureMethod = 'captureCurrentWebView';

  /// Upper bound on accepted snapshot bytes (1 MiB).
  static const int maxByteCount = 1048576;

  static const MethodChannel _channel = MethodChannel(channelName);

  final ApplicationSnapshotCaptureBytes _captureBytes;
  bool _inFlight = false;

  static bool get platformSupported =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  static Future<Uint8List?> _defaultCaptureBytes({
    int? webViewIdentifier,
  }) async {
    if (!platformSupported) return null;
    try {
      return await _channel.invokeMethod<Uint8List>(
        captureMethod,
        webViewIdentifier == null
            ? null
            : <String, Object>{'webViewIdentifier': webViewIdentifier},
      );
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    } catch (_) {
      return null;
    }
  }

  /// Captures JPEG bytes from the active native WebView, returning `null`
  /// gracefully when unsupported, busy, oversized, or unavailable.
  Future<Uint8List?> captureCurrentWebView({int? webViewIdentifier}) async {
    if (_inFlight) return null;
    _inFlight = true;
    try {
      final bytes = await _captureBytes(webViewIdentifier: webViewIdentifier)
          .timeout(const Duration(seconds: 3));
      if (bytes == null || bytes.isEmpty || bytes.length > maxByteCount) {
        return null;
      }
      return bytes;
    } on TimeoutException {
      return null;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    } catch (_) {
      return null;
    } finally {
      _inFlight = false;
    }
  }

  /// Captures the active application WebView and persists it directly into the
  /// owning conversation's managed `persisted` attachment directory so composer
  /// previews, recovery checkpoints, and LLM multimodal encoding work cleanly.
  Future<ChatAttachment?> captureAsAttachment({
    required ChatAttachmentStorageService storage,
    required String artifactId,
    int? webViewIdentifier,
  }) async {
    final bytes = await captureCurrentWebView(
      webViewIdentifier: webViewIdentifier,
    );
    if (bytes == null || bytes.isEmpty) return null;

    final safeStem = _sanitizeArtifactStem(artifactId);
    final randomHex = _randomHex(6);
    final timestamp = DateTime.now().microsecondsSinceEpoch;
    final localId = 'appsnap_${timestamp}_$randomHex';
    final fileName = 'snapshot_$safeStem.jpg';

    try {
      return await storage.persistImageBytes(
        localId: localId,
        fileName: fileName,
        mimeType: 'image/jpeg',
        bytes: bytes,
      );
    } catch (error) {
      Logger.w(
        'ApplicationSnapshotService',
        'snapshot_persist_failed: ${error.runtimeType}',
      );
      return null;
    }
  }

  static String _sanitizeArtifactStem(String raw) {
    final cleaned = raw
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9_-]+'), '-')
        .replaceAll(RegExp(r'-{2,}'), '-')
        .replaceAll(RegExp(r'^[-_]+|[-_]+$'), '');
    if (cleaned.isEmpty) return 'app';
    return cleaned.length > 40 ? cleaned.substring(0, 40) : cleaned;
  }

  static String _randomHex(int byteLength) {
    final random = Random.secure();
    return List.generate(
      byteLength,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }
}
