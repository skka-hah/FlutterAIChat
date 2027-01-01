import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Container and stream metadata probed from a local video file.
class VideoProbeInfo {
  const VideoProbeInfo({
    required this.durationMs,
    required this.width,
    required this.height,
    required this.hasAudio,
    required this.mimeType,
    required this.byteSize,
  });

  final int durationMs;
  final int width;
  final int height;
  final bool hasAudio;
  final String mimeType;
  final int byteSize;

  double get durationSec => durationMs / 1000.0;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'durationMs': durationMs,
        'width': width,
        'height': height,
        'hasAudio': hasAudio,
        'mimeType': mimeType,
        'byteSize': byteSize,
      };

  static VideoProbeInfo? tryFromMap(Map<Object?, Object?> raw) {
    final durationMs = _asNonNegativeInt(raw['durationMs']);
    final width = _asNonNegativeInt(raw['width']);
    final height = _asNonNegativeInt(raw['height']);
    final byteSize = _asNonNegativeInt(raw['byteSize']);
    final mimeType = raw['mimeType'];
    if (durationMs == null ||
        width == null ||
        height == null ||
        byteSize == null ||
        mimeType is! String ||
        mimeType.trim().isEmpty) {
      return null;
    }
    return VideoProbeInfo(
      durationMs: durationMs,
      width: width,
      height: height,
      hasAudio: raw['hasAudio'] == true,
      mimeType: mimeType.trim().toLowerCase(),
      byteSize: byteSize,
    );
  }
}

/// One decoded video keyframe returned by the native media host bridge.
class ExtractedVideoFrame {
  const ExtractedVideoFrame({
    required this.timestampMs,
    required this.bytes,
    required this.mimeType,
    required this.width,
    required this.height,
  });

  final int timestampMs;
  final Uint8List bytes;
  final String mimeType;
  final int width;
  final int height;

  static ExtractedVideoFrame? tryFromMap(Map<Object?, Object?> raw) {
    final timestampMs = _asNonNegativeInt(raw['timestampMs']);
    final width = _asNonNegativeInt(raw['width']);
    final height = _asNonNegativeInt(raw['height']);
    final mimeType = raw['mimeType'];
    final rawBytes = raw['bytes'];
    final Uint8List? bytes;
    if (rawBytes is Uint8List) {
      bytes = rawBytes;
    } else if (rawBytes is List<int>) {
      bytes = Uint8List.fromList(rawBytes);
    } else {
      bytes = null;
    }

    if (timestampMs == null ||
        width == null ||
        height == null ||
        width <= 0 ||
        height <= 0 ||
        mimeType is! String ||
        mimeType.trim().isEmpty ||
        bytes == null ||
        bytes.isEmpty) {
      return null;
    }

    return ExtractedVideoFrame(
      timestampMs: timestampMs,
      bytes: bytes,
      mimeType: mimeType.trim().toLowerCase(),
      width: width,
      height: height,
    );
  }
}

/// Structured failure thrown by a [VideoMediaHostBridge] implementation.
class VideoMediaBridgeException implements Exception {
  const VideoMediaBridgeException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => 'VideoMediaBridgeException($code): $message';
}

/// Platform-agnostic contract for lightweight native video probing, keyframe
/// extraction, and 16 kHz mono PCM audio decoding.
abstract class VideoMediaHostBridge {
  /// Returns whether the native media bridge is available on this host.
  Future<bool> isAvailable();

  /// Reads duration, dimensions, audio-track presence, MIME type, and file size.
  Future<VideoProbeInfo> probeVideo(String hostFilePath);

  /// Extracts scaled JPEG/PNG keyframes at [timestampsMs] with longest edge
  /// bounded by [maxDimension].
  Future<List<ExtractedVideoFrame>> extractFrames(
    String hostFilePath, {
    required List<int> timestampsMs,
    required int maxDimension,
  });

  /// Decodes the primary audio track to 16 kHz, mono, signed 16-bit LE PCM
  /// up to [maxDurationMs]. Returns `null` when the video has no audio track.
  Future<Uint8List?> extractAudioPcm16k(
    String hostFilePath, {
    required int maxDurationMs,
  });
}

/// Default [VideoMediaHostBridge] backed by MethodChannel `ai_chat/media_host`.
class MethodChannelVideoMediaHostBridge implements VideoMediaHostBridge {
  MethodChannelVideoMediaHostBridge({
    MethodChannel channel = const MethodChannel(channelName),
    bool? platformSupported,
  })  : _channel = channel,
        _platformSupported = platformSupported;

  static const String channelName = 'ai_chat/media_host';

  final MethodChannel _channel;
  final bool? _platformSupported;

  bool get _isSupportedHost =>
      _platformSupported ??
      (!kIsWeb &&
          (defaultTargetPlatform == TargetPlatform.android ||
              defaultTargetPlatform == TargetPlatform.iOS ||
              defaultTargetPlatform == TargetPlatform.macOS));

  @override
  Future<bool> isAvailable() async => _isSupportedHost;

  @override
  Future<VideoProbeInfo> probeVideo(String hostFilePath) async {
    _ensureSupportedHost();
    try {
      final response = await _channel.invokeMapMethod<Object?, Object?>(
        'probeVideo',
        <String, Object?>{'filePath': hostFilePath},
      );
      if (response == null) {
        throw const VideoMediaBridgeException(
          'decode_failed',
          'Native media bridge returned an empty probe response.',
        );
      }
      final info = VideoProbeInfo.tryFromMap(response);
      if (info == null) {
        throw const VideoMediaBridgeException(
          'decode_failed',
          'Native media bridge returned malformed video metadata.',
        );
      }
      return info;
    } on MissingPluginException {
      throw const VideoMediaBridgeException(
        'host_bridge_unavailable',
        'Native video inspection bridge is not registered on this host.',
      );
    } on PlatformException catch (error) {
      throw VideoMediaBridgeException(
        error.code.trim().isEmpty ? 'decode_failed' : error.code.trim(),
        error.message?.trim().isNotEmpty == true
            ? error.message!.trim()
            : 'Native video probe failed.',
      );
    }
  }

  @override
  Future<List<ExtractedVideoFrame>> extractFrames(
    String hostFilePath, {
    required List<int> timestampsMs,
    required int maxDimension,
  }) async {
    _ensureSupportedHost();
    if (timestampsMs.isEmpty) {
      return const <ExtractedVideoFrame>[];
    }
    try {
      final rawList = await _channel.invokeListMethod<Object?>(
        'extractFrames',
        <String, Object?>{
          'filePath': hostFilePath,
          'timestampsMs': timestampsMs,
          'maxDimension': maxDimension,
        },
      );
      if (rawList == null) {
        return const <ExtractedVideoFrame>[];
      }
      final frames = <ExtractedVideoFrame>[];
      for (final item in rawList) {
        if (item is Map<Object?, Object?>) {
          final frame = ExtractedVideoFrame.tryFromMap(item);
          if (frame != null) {
            frames.add(frame);
          }
        }
      }
      return List<ExtractedVideoFrame>.unmodifiable(frames);
    } on MissingPluginException {
      throw const VideoMediaBridgeException(
        'host_bridge_unavailable',
        'Native video inspection bridge is not registered on this host.',
      );
    } on PlatformException catch (error) {
      throw VideoMediaBridgeException(
        error.code.trim().isEmpty ? 'decode_failed' : error.code.trim(),
        error.message?.trim().isNotEmpty == true
            ? error.message!.trim()
            : 'Native video frame extraction failed.',
      );
    }
  }

  @override
  Future<Uint8List?> extractAudioPcm16k(
    String hostFilePath, {
    required int maxDurationMs,
  }) async {
    _ensureSupportedHost();
    try {
      final result = await _channel.invokeMethod<Object?>(
        'extractAudioPcm16k',
        <String, Object?>{
          'filePath': hostFilePath,
          'maxDurationMs': maxDurationMs,
        },
      );
      if (result == null) {
        return null;
      }
      if (result is Uint8List) {
        return result.isEmpty ? null : result;
      }
      if (result is List<int>) {
        return result.isEmpty ? null : Uint8List.fromList(result);
      }
      return null;
    } on MissingPluginException {
      throw const VideoMediaBridgeException(
        'host_bridge_unavailable',
        'Native video inspection bridge is not registered on this host.',
      );
    } on PlatformException catch (error) {
      throw VideoMediaBridgeException(
        error.code.trim().isEmpty ? 'audio_decode_failed' : error.code.trim(),
        error.message?.trim().isNotEmpty == true
            ? error.message!.trim()
            : 'Native audio extraction failed.',
      );
    }
  }

  void _ensureSupportedHost() {
    if (!_isSupportedHost) {
      throw const VideoMediaBridgeException(
        'host_bridge_unavailable',
        'Native video inspection is unsupported on this platform.',
      );
    }
  }
}

int? _asNonNegativeInt(Object? value) {
  if (value is int && value >= 0) return value;
  if (value is num && value.isFinite && value >= 0) return value.round();
  return null;
}
