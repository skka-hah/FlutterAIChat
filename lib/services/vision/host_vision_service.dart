import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Normalized machine-readable error codes for on-device host vision calls.
enum HostVisionErrorCode {
  /// Empty input, invalid arguments, or undecodable image payload.
  invalidArgument('invalid_argument'),

  /// Input image exceeds [HostVisionService.maxImageBytes].
  tooLarge('too_large'),

  /// Recognition succeeded but no readable text or code was detected.
  notFound('not_found'),

  /// Current platform lacks local vision support or native bridge/runtime.
  unavailable('unavailable'),

  /// A concurrent request was rejected while serialization is disabled.
  busy('busy'),

  /// Native decoding or on-device inference failed unexpectedly.
  failed('failed');

  const HostVisionErrorCode(this.wireCode);

  /// Stable wire-level error code shared across capability surfaces.
  final String wireCode;
}

/// Exception thrown by [HostVisionService] with a normalized error code.
///
/// Native exception messages and host paths are intentionally not forwarded.
class HostVisionException implements Exception {
  const HostVisionException(this.code, [this.message]);

  final HostVisionErrorCode code;
  final String? message;

  @override
  String toString() {
    if (message == null || message!.isEmpty) {
      return 'HostVisionException(${code.wireCode})';
    }
    return 'HostVisionException(${code.wireCode}: $message)';
  }
}

/// Result of offline on-device OCR text recognition.
class HostVisionOcrResult {
  const HostVisionOcrResult({
    required this.text,
    required this.lines,
  });

  /// Full recognized text joined by newline characters in native reading order.
  final String text;

  /// Non-empty recognized lines in native reading order.
  final List<String> lines;
}

/// Result of offline on-device QR code or barcode recognition.
class HostVisionCodeResult {
  const HostVisionCodeResult({
    required this.value,
    required this.format,
  });

  /// Raw decoded payload string. Treat as untrusted external text.
  final String value;

  /// Normalized symbology name (for example `qr`, `ean13`, `code128`, `unknown`).
  final String format;
}

/// Shared offline host vision service backed by `ai_chat/application_vision`.
///
/// Accepts encoded image bytes only (never host file paths or URIs), enforces
/// the 16 MiB payload limit, probes platform support, normalizes native errors,
/// and serializes concurrent inference requests in FIFO order by default.
class HostVisionService {
  /// Default platform channel shared with Android ML Kit and iOS Vision hosts.
  static const MethodChannel defaultChannel =
      MethodChannel('ai_chat/application_vision');

  /// Maximum accepted encoded image size (16 MiB).
  static const int maxImageBytes = 16 * 1024 * 1024;

  HostVisionService({
    MethodChannel? channel,
    bool Function()? isPlatformSupported,
    bool serializeRequests = true,
  })  : _channel = channel ?? defaultChannel,
        _isPlatformSupported = isPlatformSupported ?? _defaultPlatformSupported,
        _serializeRequests = serializeRequests;

  final MethodChannel _channel;
  final bool Function() _isPlatformSupported;
  final bool _serializeRequests;

  Future<void> _queueTail = Future<void>.value();
  bool _inFlight = false;

  /// Whether the active Flutter target platform provides native local vision.
  static bool get platformSupported => _defaultPlatformSupported();

  static bool _defaultPlatformSupported() =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  /// Whether this service instance is supported on the current host.
  bool get isSupported => _isPlatformSupported();

  /// Runs offline on-device OCR on encoded image bytes (`ocr.read`).
  Future<HostVisionOcrResult> recognizeText(Uint8List imageBytes) async {
    _validateInput(imageBytes);
    return _enqueue(() async {
      try {
        final raw =
            await _channel.invokeMethod<Object?>('ocr.read', imageBytes);
        if (raw == null) {
          throw const HostVisionException(HostVisionErrorCode.notFound);
        }
        if (raw is! List) {
          throw const HostVisionException(HostVisionErrorCode.failed);
        }
        final lines = <String>[];
        for (final item in raw) {
          if (item is! String) {
            throw const HostVisionException(HostVisionErrorCode.failed);
          }
          if (item.isNotEmpty) {
            lines.add(item);
          }
        }
        if (lines.isEmpty) {
          throw const HostVisionException(HostVisionErrorCode.notFound);
        }
        return HostVisionOcrResult(
          text: lines.join('\n'),
          lines: List<String>.unmodifiable(lines),
        );
      } on HostVisionException {
        rethrow;
      } on MissingPluginException {
        throw const HostVisionException(HostVisionErrorCode.unavailable);
      } on PlatformException catch (error) {
        throw _mapPlatformException(error);
      } catch (_) {
        throw const HostVisionException(HostVisionErrorCode.failed);
      }
    });
  }

  /// Runs offline on-device barcode / QR code scanning on encoded image bytes (`scan.code`).
  Future<HostVisionCodeResult> scanCode(Uint8List imageBytes) async {
    _validateInput(imageBytes);
    return _enqueue(() async {
      try {
        final raw =
            await _channel.invokeMethod<Object?>('scan.code', imageBytes);
        if (raw is Map) {
          final value = raw['value'];
          final format = raw['format'];
          if (value is String &&
              value.isNotEmpty &&
              format is String &&
              format.isNotEmpty) {
            return HostVisionCodeResult(value: value, format: format);
          }
        }
        throw const HostVisionException(HostVisionErrorCode.failed);
      } on HostVisionException {
        rethrow;
      } on MissingPluginException {
        throw const HostVisionException(HostVisionErrorCode.unavailable);
      } on PlatformException catch (error) {
        throw _mapPlatformException(error);
      } catch (_) {
        throw const HostVisionException(HostVisionErrorCode.failed);
      }
    });
  }

  void _validateInput(Uint8List imageBytes) {
    if (!isSupported) {
      throw const HostVisionException(HostVisionErrorCode.unavailable);
    }
    if (imageBytes.isEmpty) {
      throw const HostVisionException(HostVisionErrorCode.invalidArgument);
    }
    if (imageBytes.length > maxImageBytes) {
      throw const HostVisionException(HostVisionErrorCode.tooLarge);
    }
  }

  Future<T> _enqueue<T>(Future<T> Function() action) {
    if (!_serializeRequests) {
      if (_inFlight) {
        return Future<T>.error(
          const HostVisionException(HostVisionErrorCode.busy),
        );
      }
      return _runNonQueued(action);
    }
    final previous = _queueTail;
    final completer = Completer<void>();
    _queueTail = completer.future;
    return previous.then((_) async {
      try {
        return await action();
      } finally {
        if (!completer.isCompleted) {
          completer.complete();
        }
      }
    });
  }

  Future<T> _runNonQueued<T>(Future<T> Function() action) async {
    _inFlight = true;
    try {
      return await action();
    } finally {
      _inFlight = false;
    }
  }

  HostVisionException _mapPlatformException(PlatformException error) {
    final code = switch (error.code) {
      'invalid_argument' => HostVisionErrorCode.invalidArgument,
      'too_large' => HostVisionErrorCode.tooLarge,
      'not_found' => HostVisionErrorCode.notFound,
      'unavailable' => HostVisionErrorCode.unavailable,
      'busy' => HostVisionErrorCode.busy,
      _ => HostVisionErrorCode.failed,
    };
    return HostVisionException(code);
  }
}
