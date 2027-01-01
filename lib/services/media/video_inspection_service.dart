import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../../models/chat/chat_attachment.dart';
import '../attachments/image_payload_normalizer.dart';
import '../capabilities/host_capability.dart';
import '../file_tools/file_tool_path_policy.dart';
import '../file_tools/file_tool_root_service.dart';
import 'video_media_host_bridge.dart';

/// Optional speech-to-text callback consuming 16 kHz mono signed 16-bit LE PCM.
///
/// Decouples video inspection from concrete STT engines (Aliyun, Apple offline
/// recognizer, or deterministic test fakes).
typedef VideoAudioTranscriber = Future<String?> Function(
  Uint8List pcm16k, {
  required int durationMs,
});

/// Supported actions for lightweight two-stage video inspection.
enum VideoInspectionAction {
  overview,
  segment,
}

/// Request accepted by [VideoInspectionService.inspect].
class VideoInspectionRequest {
  const VideoInspectionRequest({
    required this.filePath,
    this.cwd = '/',
    this.action = VideoInspectionAction.overview,
    this.startSec,
    this.endSec,
    this.maxFrames,
    this.includeTranscript,
  });

  final String filePath;
  final String cwd;
  final VideoInspectionAction action;
  final double? startSec;
  final double? endSec;
  final int? maxFrames;
  final bool? includeTranscript;

  bool get effectiveIncludeTranscript =>
      includeTranscript ?? (action == VideoInspectionAction.overview);
}

/// Per-frame metadata paired with an attached normalized keyframe image.
class VideoFrameMetadata {
  const VideoFrameMetadata({
    required this.timestampMs,
    required this.width,
    required this.height,
    required this.mimeType,
    required this.byteSize,
    required this.attachmentLocalId,
  });

  final int timestampMs;
  final int width;
  final int height;
  final String mimeType;
  final int byteSize;
  final String attachmentLocalId;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'timestampMs': timestampMs,
        'timestampSec': double.parse((timestampMs / 1000.0).toStringAsFixed(2)),
        'width': width,
        'height': height,
        'mimeType': mimeType,
        'byteSize': byteSize,
        'attachmentLocalId': attachmentLocalId,
      };
}

/// Successful video inspection result containing normalized keyframes and
/// bounded optional audio transcript.
class VideoInspectionSuccess {
  const VideoInspectionSuccess({
    required this.agentPath,
    required this.action,
    required this.probe,
    required this.frames,
    required this.attachments,
    required this.backendKind,
    this.segmentStartSec,
    this.segmentEndSec,
    this.transcript,
    this.transcriptTruncated = false,
    this.transcriptNote,
    this.warnings = const <String>[],
  });

  final String agentPath;
  final VideoInspectionAction action;
  final VideoProbeInfo probe;
  final double? segmentStartSec;
  final double? segmentEndSec;
  final List<VideoFrameMetadata> frames;
  final List<ChatAttachment> attachments;
  final CapabilityBackendKind backendKind;
  final String? transcript;
  final bool transcriptTruncated;
  final String? transcriptNote;
  final List<String> warnings;
}

/// Outcome returned by [VideoInspectionService.inspect].
class VideoInspectionOutcome {
  const VideoInspectionOutcome.success(this.data)
      : ok = true,
        errorCode = null,
        message = null,
        availability = null;

  const VideoInspectionOutcome.failure({
    required String this.errorCode,
    required String this.message,
    this.availability,
  })  : ok = false,
        data = null;

  final bool ok;
  final VideoInspectionSuccess? data;
  final String? errorCode;
  final String? message;
  final CapabilityAvailability? availability;
}

/// Internal request passed through [CapabilityRouter] to video decoding backends.
class NativeVideoMediaRequest {
  const NativeVideoMediaRequest({
    required this.hostFilePath,
    required this.action,
    required this.maxFrames,
    required this.maxDimension,
    required this.extractAudio,
    this.startSec,
    this.endSec,
  });

  final String hostFilePath;
  final VideoInspectionAction action;
  final int maxFrames;
  final int maxDimension;
  final bool extractAudio;
  final double? startSec;
  final double? endSec;
}

/// Internal result returned by a video decoding [CapabilityProvider].
class NativeVideoMediaResult {
  const NativeVideoMediaResult({
    required this.probe,
    required this.frames,
    this.audioPcm16k,
    this.audioError,
  });

  final VideoProbeInfo probe;
  final List<ExtractedVideoFrame> frames;
  final Uint8List? audioPcm16k;
  final String? audioError;
}

/// Native platform [CapabilityProvider] backed by [VideoMediaHostBridge].
class NativeVideoMediaProvider
    implements CapabilityProvider<NativeVideoMediaRequest, NativeVideoMediaResult> {
  NativeVideoMediaProvider({
    required VideoMediaHostBridge bridge,
    this.priority = 100,
  }) : _bridge = bridge;

  final VideoMediaHostBridge _bridge;

  @override
  CapabilityBackendKind get backendKind => CapabilityBackendKind.nativePlatform;

  @override
  final int priority;

  @override
  Future<CapabilityAvailability> checkAvailability(
    NativeVideoMediaRequest request,
  ) async {
    final available = await _bridge.isAvailable();
    if (!available) {
      return const CapabilityUnsupported(
        'Native video decoding is unavailable on this host platform.',
      );
    }
    return const CapabilityReady(
      CapabilityBackendKind.nativePlatform,
      detail: 'ai_chat/media_host',
    );
  }

  @override
  Future<NativeVideoMediaResult> execute(
    NativeVideoMediaRequest request, {
    bool Function()? isCancelled,
  }) async {
    if (isCancelled?.call() == true) {
      throw const VideoMediaBridgeException(
        'cancelled',
        'Video inspection was cancelled.',
      );
    }

    final probe = await _bridge.probeVideo(request.hostFilePath);
    if (isCancelled?.call() == true) {
      throw const VideoMediaBridgeException(
        'cancelled',
        'Video inspection was cancelled.',
      );
    }

    if (probe.durationMs <= 0) {
      throw const VideoMediaBridgeException(
        'invalid_video_duration',
        'Video duration could not be determined or is empty.',
      );
    }
    if (probe.durationMs > VideoInspectionService.maxDurationMs) {
      throw VideoMediaBridgeException(
        'video_too_long',
        'Video duration (${probe.durationSec.toStringAsFixed(1)}s) exceeds '
            'the ${VideoInspectionService.maxDurationSeconds}s limit.',
      );
    }

    final List<int> timestampsMs;
    if (request.action == VideoInspectionAction.segment) {
      final startSec = request.startSec;
      final endSec = request.endSec;
      if (startSec == null ||
          endSec == null ||
          !startSec.isFinite ||
          !endSec.isFinite ||
          startSec < 0 ||
          endSec <= startSec ||
          endSec > probe.durationSec + 0.05) {
        throw VideoMediaBridgeException(
          'invalid_segment_range',
          'Segment [$startSec, $endSec] is outside valid video duration '
              '(0..${probe.durationSec.toStringAsFixed(2)}s).',
        );
      }
      if (endSec - startSec > VideoInspectionService.maxSegmentWindowSeconds) {
        throw const VideoMediaBridgeException(
          'segment_window_too_long',
          'Segment window cannot exceed 30 seconds.',
        );
      }
      timestampsMs = VideoInspectionService.computeSegmentTimestampsMs(
        startMs: (startSec * 1000.0).round().clamp(0, probe.durationMs),
        endMs: (endSec * 1000.0).round().clamp(0, probe.durationMs),
        durationMs: probe.durationMs,
        maxFrames: request.maxFrames,
      );
    } else {
      timestampsMs = VideoInspectionService.computeOverviewTimestampsMs(
        durationMs: probe.durationMs,
        maxFrames: request.maxFrames,
      );
    }

    final frames = await _bridge.extractFrames(
      request.hostFilePath,
      timestampsMs: timestampsMs,
      maxDimension: request.maxDimension,
    );

    if (isCancelled?.call() == true) {
      throw const VideoMediaBridgeException(
        'cancelled',
        'Video inspection was cancelled.',
      );
    }

    Uint8List? audioPcm16k;
    String? audioError;
    if (request.extractAudio && probe.hasAudio) {
      try {
        audioPcm16k = await _bridge.extractAudioPcm16k(
          request.hostFilePath,
          maxDurationMs: math.min(
            probe.durationMs,
            VideoInspectionService.maxDurationMs,
          ),
        );
      } on VideoMediaBridgeException catch (error) {
        audioError = error.code;
      } catch (_) {
        audioError = 'audio_decode_failed';
      }
    }

    return NativeVideoMediaResult(
      probe: probe,
      frames: frames,
      audioPcm16k: audioPcm16k,
      audioError: audioError,
    );
  }
}

/// Shared host service for sandboxed, mobile-safe video inspection built on
/// [CapabilityRouter] and Wave 1's [ImagePayloadNormalizer].
class VideoInspectionService {
  VideoInspectionService({
    required FileToolRootService rootService,
    FileToolPathPolicy? pathPolicy,
    VideoMediaHostBridge? bridge,
    CapabilityRouter<NativeVideoMediaRequest, NativeVideoMediaResult>? router,
    List<CapabilityProvider<NativeVideoMediaRequest, NativeVideoMediaResult>>
        extraProviders =
        const <CapabilityProvider<NativeVideoMediaRequest,
            NativeVideoMediaResult>>[],
    VideoAudioTranscriber? audioTranscriber,
    ImagePayloadNormalizer? overviewNormalizer,
    ImagePayloadNormalizer? segmentNormalizer,
  })  : _rootService = rootService,
        _pathPolicy = pathPolicy ?? FileToolPathPolicy(rootService: rootService),
        _router = router ??
            CapabilityRouter<NativeVideoMediaRequest, NativeVideoMediaResult>(
              providers: [
                NativeVideoMediaProvider(
                  bridge: bridge ?? MethodChannelVideoMediaHostBridge(),
                ),
                ...extraProviders,
              ],
            ),
        _audioTranscriber = audioTranscriber,
        _overviewNormalizer = overviewNormalizer ??
            ImagePayloadNormalizer(maxDimension: overviewMaxDimension),
        _segmentNormalizer = segmentNormalizer ??
            ImagePayloadNormalizer(maxDimension: segmentMaxDimension);

  /// Mobile-safe maximum video file size (50 MiB).
  static const int maxFileSizeBytes = 50 * 1024 * 1024;

  /// Mobile-safe maximum video duration (180 seconds / 3 minutes).
  static const int maxDurationSeconds = 180;
  static const int maxDurationMs = maxDurationSeconds * 1000;

  /// Maximum segment inspection window (30 seconds).
  static const double maxSegmentWindowSeconds = 30.0;

  /// Overview keyframe limits.
  static const int defaultOverviewFrames = 4;
  static const int maxOverviewFrames = 6;
  static const int overviewMaxDimension = 1024;

  /// Segment zoom-in keyframe limits.
  static const int defaultSegmentFrames = 3;
  static const int maxSegmentFrames = 4;
  static const int segmentMaxDimension = 1536;

  /// Maximum transcript Unicode scalars returned to planner context.
  static const int maxTranscriptRunes = 4000;

  /// Supported video file extensions.
  static const Set<String> supportedExtensions = <String>{
    '.mp4',
    '.mov',
    '.m4v',
    '.webm',
    '.mkv',
  };

  final FileToolRootService _rootService;
  final FileToolPathPolicy _pathPolicy;
  final CapabilityRouter<NativeVideoMediaRequest, NativeVideoMediaResult>
      _router;
  final VideoAudioTranscriber? _audioTranscriber;
  final ImagePayloadNormalizer _overviewNormalizer;
  final ImagePayloadNormalizer _segmentNormalizer;

  /// Computes evenly spaced overview timestamps avoiding exact 0ms and end
  /// black frames whenever the clip is long enough.
  static List<int> computeOverviewTimestampsMs({
    required int durationMs,
    required int maxFrames,
  }) {
    final count = maxFrames.clamp(1, maxOverviewFrames);
    if (durationMs <= 0) return const <int>[0];
    if (durationMs <= 200) {
      return <int>[(durationMs ~/ 2).clamp(0, durationMs)];
    }
    var marginMs = math.min((durationMs * 0.05).round(), 1000);
    if (durationMs <= marginMs * 2) {
      marginMs = math.max(1, durationMs ~/ 10);
    }
    final innerStart = marginMs.clamp(1, durationMs - 1);
    final innerEnd = (durationMs - marginMs).clamp(innerStart, durationMs - 1);
    return _distributeTimestamps(innerStart, innerEnd, count);
  }

  /// Computes evenly spaced segment timestamps inside `[startMs, endMs]`.
  static List<int> computeSegmentTimestampsMs({
    required int startMs,
    required int endMs,
    required int durationMs,
    required int maxFrames,
  }) {
    final count = maxFrames.clamp(1, maxSegmentFrames);
    final clampedStart = startMs.clamp(0, durationMs);
    final clampedEnd = endMs.clamp(clampedStart, durationMs);
    if (clampedEnd <= clampedStart) {
      return <int>[clampedStart];
    }

    // Nudge slightly inside only when touching 0ms or exact video end.
    final span = clampedEnd - clampedStart;
    final nudge = math.min(200, span ~/ 10);
    final effectiveStart =
        clampedStart == 0 && span > nudge * 2 ? nudge : clampedStart;
    final effectiveEnd = clampedEnd == durationMs && span > nudge * 2
        ? clampedEnd - nudge
        : clampedEnd;

    return _distributeTimestamps(effectiveStart, effectiveEnd, count);
  }

  static List<int> _distributeTimestamps(int startMs, int endMs, int count) {
    if (count <= 1 || endMs <= startMs) {
      return <int>[(startMs + endMs) ~/ 2];
    }
    final result = <int>[];
    for (var i = 0; i < count; i++) {
      final ts = startMs + ((endMs - startMs) * i / (count - 1)).round();
      if (result.isEmpty || result.last != ts) {
        result.add(ts);
      }
    }
    return List<int>.unmodifiable(result);
  }

  /// Probes, samples keyframes, normalizes images, and optionally transcribes
  /// audio for a sandboxed video file.
  Future<VideoInspectionOutcome> inspect(
    VideoInspectionRequest request, {
    bool Function()? isCancelled,
  }) async {
    if (isCancelled?.call() == true) {
      return const VideoInspectionOutcome.failure(
        errorCode: 'cancelled',
        message: 'Video inspection was cancelled.',
      );
    }

    final resolution = _pathPolicy.normalizeSandboxPath(
      request.filePath,
      cwd: request.cwd,
    );
    if (!resolution.isValid ||
        resolution.agentPath == null ||
        resolution.relativePath == null) {
      return VideoInspectionOutcome.failure(
        errorCode: resolution.errorCode ?? 'invalid_file_path',
        message: 'Video path is invalid or outside the sandbox.',
      );
    }

    final agentPath = resolution.agentPath!;
    final extension = p.posix.extension(agentPath).toLowerCase();
    if (!supportedExtensions.contains(extension)) {
      return VideoInspectionOutcome.failure(
        errorCode: 'unsupported_video_format',
        message:
            'Unsupported video extension "$extension". Supported formats: '
            '${supportedExtensions.join(', ')}.',
      );
    }

    final candidateFile = _rootService.resolveFile(resolution.relativePath!);
    if (!await candidateFile.exists()) {
      return VideoInspectionOutcome.failure(
        errorCode: 'file_not_found',
        message: 'Video file not found: $agentPath',
      );
    }

    // Canonical symlink containment check against the sandbox root.
    final String canonicalRoot;
    final String canonicalFile;
    try {
      canonicalRoot = await _rootService.rootDirectory.resolveSymbolicLinks();
      canonicalFile = await candidateFile.resolveSymbolicLinks();
    } on FileSystemException {
      return VideoInspectionOutcome.failure(
        errorCode: 'file_not_found',
        message: 'Video file cannot be resolved: $agentPath',
      );
    }

    if (!(p.equals(canonicalFile, canonicalRoot) ||
        p.isWithin(canonicalRoot, canonicalFile))) {
      return const VideoInspectionOutcome.failure(
        errorCode: 'path_outside_sandbox',
        message: 'Video file resolves outside the sandbox root.',
      );
    }
    if (!await FileSystemEntity.isFile(canonicalFile)) {
      return VideoInspectionOutcome.failure(
        errorCode: 'not_a_file',
        message: 'Target path is not a regular file: $agentPath',
      );
    }

    final stat = await File(canonicalFile).stat();
    if (stat.size <= 0) {
      return VideoInspectionOutcome.failure(
        errorCode: 'empty_video_file',
        message: 'Video file is empty: $agentPath',
      );
    }
    if (stat.size > maxFileSizeBytes) {
      final sizeMb = (stat.size / (1024 * 1024)).toStringAsFixed(1);
      return VideoInspectionOutcome.failure(
        errorCode: 'video_too_large',
        message:
            'Video file ($sizeMb MiB) exceeds the 50 MiB mobile inspection limit.',
      );
    }

    if (request.action == VideoInspectionAction.segment) {
      final startSec = request.startSec;
      final endSec = request.endSec;
      if (startSec == null || endSec == null) {
        return const VideoInspectionOutcome.failure(
          errorCode: 'missing_segment_bounds',
          message:
              'segment action requires both start_sec and end_sec parameters.',
        );
      }
      if (!startSec.isFinite ||
          !endSec.isFinite ||
          startSec < 0 ||
          endSec <= startSec) {
        return const VideoInspectionOutcome.failure(
          errorCode: 'invalid_segment_range',
          message: 'Segment range must satisfy 0 <= start_sec < end_sec.',
        );
      }
      if (endSec - startSec > maxSegmentWindowSeconds) {
        return const VideoInspectionOutcome.failure(
          errorCode: 'segment_window_too_long',
          message: 'Segment window cannot exceed 30 seconds.',
        );
      }
    }

    final maxFrames = request.action == VideoInspectionAction.segment
        ? (request.maxFrames ?? defaultSegmentFrames)
            .clamp(1, maxSegmentFrames)
        : (request.maxFrames ?? defaultOverviewFrames)
            .clamp(1, maxOverviewFrames);
    final maxDimension = request.action == VideoInspectionAction.segment
        ? segmentMaxDimension
        : overviewMaxDimension;
    final wantTranscript = request.effectiveIncludeTranscript;

    final routeRequest = NativeVideoMediaRequest(
      hostFilePath: canonicalFile,
      action: request.action,
      maxFrames: maxFrames,
      maxDimension: maxDimension,
      extractAudio: wantTranscript && _audioTranscriber != null,
      startSec: request.startSec,
      endSec: request.endSec,
    );

    final CapabilityRouteResult<NativeVideoMediaResult> routeResult;
    try {
      routeResult = await _router.execute(
        routeRequest,
        isCancelled: isCancelled,
      );
    } on VideoMediaBridgeException catch (error) {
      return VideoInspectionOutcome.failure(
        errorCode: error.code,
        message: error.message,
      );
    } catch (error) {
      return VideoInspectionOutcome.failure(
        errorCode: 'decode_failed',
        message: 'Video decoding failed: $error',
      );
    }

    switch (routeResult) {
      case CapabilityRouteUnavailable(:final availability):
        return _mapUnavailableOutcome(availability);
      case CapabilityRouteSuccess(:final value, :final backend):
        return _finalizeSuccess(
          agentPath: agentPath,
          request: request,
          raw: value,
          backend: backend,
          fileSizeBytes: stat.size,
          isCancelled: isCancelled,
        );
    }
  }

  Future<VideoInspectionOutcome> _finalizeSuccess({
    required String agentPath,
    required VideoInspectionRequest request,
    required NativeVideoMediaResult raw,
    required CapabilityBackendKind backend,
    required int fileSizeBytes,
    bool Function()? isCancelled,
  }) async {
    if (isCancelled?.call() == true) {
      return const VideoInspectionOutcome.failure(
        errorCode: 'cancelled',
        message: 'Video inspection was cancelled.',
      );
    }

    final normalizer = request.action == VideoInspectionAction.segment
        ? _segmentNormalizer
        : _overviewNormalizer;
    final baseName = p.posix.basenameWithoutExtension(agentPath);
    final pathHash = agentPath.hashCode.toUnsigned(32).toRadixString(16);

    final frames = <VideoFrameMetadata>[];
    final attachments = <ChatAttachment>[];
    final warnings = <String>[];

    for (var i = 0; i < raw.frames.length; i++) {
      if (isCancelled?.call() == true) {
        return const VideoInspectionOutcome.failure(
          errorCode: 'cancelled',
          message: 'Video inspection was cancelled.',
        );
      }
      final extracted = raw.frames[i];
      final detectedMime =
          ImagePayloadNormalizer.detectImageMimeType(extracted.bytes) ??
              extracted.mimeType;
      if (!ImagePayloadNormalizer.supportedMimeTypes.contains(detectedMime)) {
        warnings.add(
          'Skipped frame at ${(extracted.timestampMs / 1000.0).toStringAsFixed(2)}s '
          '(unsupported image format).',
        );
        continue;
      }

      final prepared = await normalizer.prepareBytes(
        bytes: extracted.bytes,
        mimeType: detectedMime,
      );
      if (prepared.exceedsByteCeiling) {
        warnings.add(
          'Omitted oversized frame at '
          '${(extracted.timestampMs / 1000.0).toStringAsFixed(2)}s.',
        );
        continue;
      }

      final width = prepared.dimensions?.width ?? extracted.width;
      final height = prepared.dimensions?.height ?? extracted.height;
      final localId =
          'video_${pathHash}_${request.action.name}_${extracted.timestampMs}_$i';
      final ext = prepared.mimeType == 'image/png'
          ? 'png'
          : prepared.mimeType == 'image/webp'
              ? 'webp'
              : 'jpg';
      final frameFileName = '${baseName}_t${extracted.timestampMs}ms.$ext';

      final attachment = ChatAttachment.image(
        localId: localId,
        fileName: frameFileName,
        mimeType: prepared.mimeType,
        status: ChatAttachmentStatus.ready,
        byteSize: prepared.bytes.length,
        providerFileRefJson: <String, dynamic>{
          'data_url': prepared.dataUrl,
          'width': width,
          'height': height,
          'timestampMs': extracted.timestampMs,
        },
      );

      attachments.add(attachment);
      frames.add(
        VideoFrameMetadata(
          timestampMs: extracted.timestampMs,
          width: width,
          height: height,
          mimeType: prepared.mimeType,
          byteSize: prepared.bytes.length,
          attachmentLocalId: localId,
        ),
      );
    }

    if (frames.isEmpty) {
      return const VideoInspectionOutcome.failure(
        errorCode: 'no_frames_extracted',
        message: 'Native decoder could not extract any usable keyframes from '
            'this video container.',
      );
    }

    String? transcript;
    var transcriptTruncated = false;
    String? transcriptNote;

    if (request.effectiveIncludeTranscript) {
      if (!raw.probe.hasAudio) {
        transcriptNote = 'no_audio_track';
      } else if (_audioTranscriber == null) {
        transcriptNote = 'transcriber_unavailable';
      } else if (raw.audioError != null) {
        transcriptNote = raw.audioError;
      } else if (raw.audioPcm16k == null || raw.audioPcm16k!.isEmpty) {
        transcriptNote = 'empty_audio_track';
      } else {
        try {
          final rawTranscript = await _audioTranscriber!(
            raw.audioPcm16k!,
            durationMs: raw.probe.durationMs,
          );
          final cleaned = rawTranscript?.trim();
          if (cleaned != null && cleaned.isNotEmpty) {
            final bounded = String.fromCharCodes(
              cleaned.runes.take(maxTranscriptRunes),
            );
            transcriptTruncated = bounded.length < cleaned.length;
            transcript = bounded;
          } else {
            transcriptNote = 'no_speech_detected';
          }
        } catch (_) {
          transcriptNote = 'transcription_failed';
        }
      }
    }

    final normalizedProbe = raw.probe.byteSize > 0
        ? raw.probe
        : VideoProbeInfo(
            durationMs: raw.probe.durationMs,
            width: raw.probe.width,
            height: raw.probe.height,
            hasAudio: raw.probe.hasAudio,
            mimeType: raw.probe.mimeType,
            byteSize: fileSizeBytes,
          );

    return VideoInspectionOutcome.success(
      VideoInspectionSuccess(
        agentPath: agentPath,
        action: request.action,
        probe: normalizedProbe,
        segmentStartSec: request.action == VideoInspectionAction.segment
            ? request.startSec
            : null,
        segmentEndSec: request.action == VideoInspectionAction.segment
            ? request.endSec
            : null,
        frames: List<VideoFrameMetadata>.unmodifiable(frames),
        attachments: List<ChatAttachment>.unmodifiable(attachments),
        backendKind: backend,
        transcript: transcript,
        transcriptTruncated: transcriptTruncated,
        transcriptNote: transcriptNote,
        warnings: List<String>.unmodifiable(warnings),
      ),
    );
  }

  VideoInspectionOutcome _mapUnavailableOutcome(
    CapabilityAvailability availability,
  ) {
    return switch (availability) {
      CapabilityInstallable(
        :final assetId,
        :final version,
        :final description,
      ) =>
        VideoInspectionOutcome.failure(
          errorCode: 'capability_installable',
          message:
              'Video inspection requires installing asset $assetId@$version '
              '($description).',
          availability: availability,
        ),
      CapabilityRemoteAvailable(:final serverName, :final toolName) =>
        VideoInspectionOutcome.failure(
          errorCode: 'capability_remote_available',
          message: 'Local video decoding is unavailable; consider remote MCP '
              'tool "$toolName" on "$serverName".',
          availability: availability,
        ),
      CapabilityUnsupported(:final reason) => VideoInspectionOutcome.failure(
          errorCode: reason == 'cancelled'
              ? 'cancelled'
              : 'video_inspection_unsupported',
          message: reason,
          availability: availability,
        ),
      CapabilityReady() => const VideoInspectionOutcome.failure(
          errorCode: 'video_inspection_unsupported',
          message: 'Video inspection capability did not execute.',
        ),
    };
  }
}
