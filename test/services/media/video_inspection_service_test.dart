@Tags(['unit'])
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/services/attachments/image_payload_normalizer.dart';
import 'package:ai_chat/services/capabilities/host_capability.dart';
import 'package:ai_chat/services/file_tools/file_tool_root_service.dart';
import 'package:ai_chat/services/media/video_inspection_service.dart';
import 'package:ai_chat/services/media/video_media_host_bridge.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

Uint8List _validPngBytes(int width, int height) {
  final out = BytesBuilder()
    ..add([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    ..add((ByteData(4)..setUint32(0, 13, Endian.big)).buffer.asUint8List())
    ..add(ascii.encode('IHDR'))
    ..add((ByteData(8)
          ..setUint32(0, width, Endian.big)
          ..setUint32(4, height, Endian.big))
        .buffer
        .asUint8List())
    ..add([8, 2, 0, 0, 0]);
  return out.toBytes();
}

class _FakeVideoBridge implements VideoMediaHostBridge {
  _FakeVideoBridge({
    this.available = true,
    this.probeInfo,
    this.audioPcm,
    this.frameWidth = 640,
    this.frameHeight = 360,
  });

  final bool available;
  final VideoProbeInfo? probeInfo;
  final Uint8List? audioPcm;
  final int frameWidth;
  final int frameHeight;

  final List<List<int>> requestedTimestamps = <List<int>>[];
  final List<int> requestedMaxDimensions = <int>[];
  int audioExtractionCalls = 0;

  @override
  Future<bool> isAvailable() async => available;

  @override
  Future<VideoProbeInfo> probeVideo(String hostFilePath) async {
    return probeInfo ??
        const VideoProbeInfo(
          durationMs: 60000,
          width: 1920,
          height: 1080,
          hasAudio: true,
          mimeType: 'video/mp4',
          byteSize: 2048,
        );
  }

  @override
  Future<List<ExtractedVideoFrame>> extractFrames(
    String hostFilePath, {
    required List<int> timestampsMs,
    required int maxDimension,
  }) async {
    requestedTimestamps.add(List<int>.from(timestampsMs));
    requestedMaxDimensions.add(maxDimension);
    final png = _validPngBytes(frameWidth, frameHeight);
    return [
      for (final ts in timestampsMs)
        ExtractedVideoFrame(
          timestampMs: ts,
          bytes: png,
          mimeType: 'image/png',
          width: frameWidth,
          height: frameHeight,
        ),
    ];
  }

  @override
  Future<Uint8List?> extractAudioPcm16k(
    String hostFilePath, {
    required int maxDurationMs,
  }) async {
    audioExtractionCalls++;
    return audioPcm;
  }
}

class _RemoteFallbackVideoProvider
    implements CapabilityProvider<NativeVideoMediaRequest, NativeVideoMediaResult> {
  @override
  CapabilityBackendKind get backendKind => CapabilityBackendKind.remoteMcp;

  @override
  int get priority => 10;

  @override
  Future<CapabilityAvailability> checkAvailability(
    NativeVideoMediaRequest request,
  ) async {
    return const CapabilityRemoteAvailable(
      serverName: 'Cloud Video MCP',
      toolName: 'mcp__video__analyze',
    );
  }

  @override
  Future<NativeVideoMediaResult> execute(
    NativeVideoMediaRequest request, {
    bool Function()? isCancelled,
  }) {
    throw UnimplementedError();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory sandboxRoot;
  late FileToolRootService rootService;

  setUp(() async {
    sandboxRoot = await Directory.systemTemp.createTemp('video_inspect_test_');
    rootService = FileToolRootService(rootDirectory: sandboxRoot);
    await Directory(p.join(sandboxRoot.path, 'workspaces', '.default'))
        .create(recursive: true);
  });

  tearDown(() async {
    if (await sandboxRoot.exists()) {
      await sandboxRoot.delete(recursive: true);
    }
  });

  Future<File> writeSandboxFile(String relativePath, List<int> bytes) async {
    final file = File(p.join(sandboxRoot.path, relativePath));
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes, flush: true);
    return file;
  }

  group('VideoInspectionService', () {
    test('overview distributes interior timestamps, normalizes frames, and bounds transcript',
        () async {
      await writeSandboxFile(
        'workspaces/.default/demo.mp4',
        List<int>.filled(1024, 7),
      );
      final bridge = _FakeVideoBridge(
        probeInfo: const VideoProbeInfo(
          durationMs: 100000,
          width: 1920,
          height: 1080,
          hasAudio: true,
          mimeType: 'video/mp4',
          byteSize: 1024,
        ),
        audioPcm: Uint8List.fromList([1, 2, 3, 4]),
      );

      final longTranscript = 'A' * 4500;
      var receivedPcmLen = 0;
      final service = VideoInspectionService(
        rootService: rootService,
        bridge: bridge,
        audioTranscriber: (pcm, {required durationMs}) async {
          receivedPcmLen = pcm.length;
          return longTranscript;
        },
      );

      final outcome = await service.inspect(
        const VideoInspectionRequest(
          filePath: '/workspaces/.default/demo.mp4',
          action: VideoInspectionAction.overview,
        ),
      );

      expect(outcome.ok, isTrue);
      final data = outcome.data!;
      expect(data.agentPath, '/workspaces/.default/demo.mp4');
      expect(data.frames, hasLength(4));
      expect(data.attachments, hasLength(4));
      expect(bridge.requestedMaxDimensions, [1024]);
      // Avoids exact 0ms and exact 100000ms black frames.
      expect(bridge.requestedTimestamps.single.first, greaterThan(0));
      expect(bridge.requestedTimestamps.single.last, lessThan(100000));

      for (final attachment in data.attachments) {
        expect(attachment.kind, ChatAttachmentKind.image);
        expect(attachment.status, ChatAttachmentStatus.ready);
        expect(attachment.providerFileRefJson?['data_url'], startsWith('data:image/png;base64,'));
        expect(attachment.providerFileRefJson?['timestampMs'], isA<int>());
      }

      expect(receivedPcmLen, 4);
      expect(data.transcript, isNotNull);
      expect(data.transcript!.runes.length, VideoInspectionService.maxTranscriptRunes);
      expect(data.transcriptTruncated, isTrue);
    });

    test('segment validates range/window and extracts higher-res frames without audio by default',
        () async {
      await writeSandboxFile(
        'workspaces/.default/clip.mov',
        List<int>.filled(512, 9),
      );
      final bridge = _FakeVideoBridge(
        probeInfo: const VideoProbeInfo(
          durationMs: 60000,
          width: 1920,
          height: 1080,
          hasAudio: true,
          mimeType: 'video/quicktime',
          byteSize: 512,
        ),
        audioPcm: Uint8List.fromList([1, 2, 3, 4]),
      );

      final service = VideoInspectionService(
        rootService: rootService,
        bridge: bridge,
        audioTranscriber: (pcm, {required durationMs}) async => 'ignored',
      );

      // Window > 30s rejected before hitting bridge.
      final tooWide = await service.inspect(
        const VideoInspectionRequest(
          filePath: '/workspaces/.default/clip.mov',
          action: VideoInspectionAction.segment,
          startSec: 5,
          endSec: 40,
        ),
      );
      expect(tooWide.ok, isFalse);
      expect(tooWide.errorCode, 'segment_window_too_long');

      // End beyond video duration rejected.
      final outOfBounds = await service.inspect(
        const VideoInspectionRequest(
          filePath: '/workspaces/.default/clip.mov',
          action: VideoInspectionAction.segment,
          startSec: 50,
          endSec: 70,
        ),
      );
      expect(outOfBounds.ok, isFalse);
      expect(outOfBounds.errorCode, 'invalid_segment_range');

      // Valid segment zoom-in uses 1536 maxDimension and caps frames to 4.
      final ok = await service.inspect(
        const VideoInspectionRequest(
          filePath: '/workspaces/.default/clip.mov',
          action: VideoInspectionAction.segment,
          startSec: 10,
          endSec: 22,
          maxFrames: 10,
        ),
      );
      expect(ok.ok, isTrue);
      expect(ok.data!.frames, hasLength(4));
      expect(bridge.requestedMaxDimensions.last, 1536);
      expect(bridge.audioExtractionCalls, 0);
      expect(ok.data!.transcript, isNull);
    });

    test('enforces sandbox containment, symlink checks, format, file size, and duration ceilings',
        () async {
      final outsideDir = await Directory.systemTemp.createTemp('outside_vid_');
      addTearDown(() async {
        if (await outsideDir.exists()) await outsideDir.delete(recursive: true);
      });
      final outsideFile = File(p.join(outsideDir.path, 'secret.mp4'));
      await outsideFile.writeAsBytes(List<int>.filled(64, 1));

      final symlinkPath = p.join(
        sandboxRoot.path,
        'workspaces',
        '.default',
        'link.mp4',
      );
      await Link(symlinkPath).create(outsideFile.path);

      await writeSandboxFile('workspaces/.default/bad.avi', [1, 2, 3]);
      await writeSandboxFile('workspaces/.default/long.mp4', [1, 2, 3]);

      final bridge = _FakeVideoBridge(
        probeInfo: const VideoProbeInfo(
          durationMs: 181000,
          width: 1280,
          height: 720,
          hasAudio: false,
          mimeType: 'video/mp4',
          byteSize: 3,
        ),
      );
      final service = VideoInspectionService(
        rootService: rootService,
        bridge: bridge,
      );

      final traversal = await service.inspect(
        const VideoInspectionRequest(filePath: '/workspaces/../../secret.mp4'),
      );
      expect(traversal.ok, isFalse);
      expect(traversal.errorCode, 'path_outside_sandbox');

      final escapedLink = await service.inspect(
        const VideoInspectionRequest(filePath: '/workspaces/.default/link.mp4'),
      );
      expect(escapedLink.ok, isFalse);
      expect(escapedLink.errorCode, 'path_outside_sandbox');

      final badExt = await service.inspect(
        const VideoInspectionRequest(filePath: '/workspaces/.default/bad.avi'),
      );
      expect(badExt.ok, isFalse);
      expect(badExt.errorCode, 'unsupported_video_format');

      final tooLong = await service.inspect(
        const VideoInspectionRequest(filePath: '/workspaces/.default/long.mp4'),
      );
      expect(tooLong.ok, isFalse);
      expect(tooLong.errorCode, 'video_too_long');
    });

    test('triggers Wave 1 ImagePayloadNormalizer downscale hook when frame exceeds maxDimension',
        () async {
      await writeSandboxFile('workspaces/.default/4k.mp4', [1, 2, 3, 4]);
      final bridge = _FakeVideoBridge(
        frameWidth: 3840,
        frameHeight: 2160,
      );
      var downscaleInvoked = false;
      final normalizer = ImagePayloadNormalizer(
        maxDimension: 1024,
        downscaleCallback: ({
          required bytes,
          required mimeType,
          required maxDimension,
          required maxBytes,
          dimensions,
        }) async {
          downscaleInvoked = true;
          return NormalizedImageBytes(
            bytes: _validPngBytes(1024, 576),
            mimeType: 'image/png',
            dimensions: const ImageDimensions(width: 1024, height: 576),
          );
        },
      );

      final service = VideoInspectionService(
        rootService: rootService,
        bridge: bridge,
        overviewNormalizer: normalizer,
      );
      final outcome = await service.inspect(
        const VideoInspectionRequest(
          filePath: '/workspaces/.default/4k.mp4',
          maxFrames: 1,
          includeTranscript: false,
        ),
      );

      expect(outcome.ok, isTrue);
      expect(downscaleInvoked, isTrue);
      expect(outcome.data!.frames.single.width, 1024);
      expect(outcome.data!.frames.single.height, 576);
    });

    test('surfaces CapabilityRemoteAvailable via CapabilityRouter when native bridge is unavailable',
        () async {
      await writeSandboxFile('workspaces/.default/web.mp4', [1, 2, 3]);
      final service = VideoInspectionService(
        rootService: rootService,
        bridge: _FakeVideoBridge(available: false),
        extraProviders: [_RemoteFallbackVideoProvider()],
      );

      final outcome = await service.inspect(
        const VideoInspectionRequest(filePath: '/workspaces/.default/web.mp4'),
      );
      expect(outcome.ok, isFalse);
      expect(outcome.errorCode, 'capability_remote_available');
      expect(outcome.availability, isA<CapabilityRemoteAvailable>());
    });
  });

  group('MethodChannelVideoMediaHostBridge', () {
    const channel = MethodChannel(MethodChannelVideoMediaHostBridge.channelName);

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('serializes probeVideo, extractFrames, and extractAudioPcm16k over ai_chat/media_host',
        () async {
      final png = _validPngBytes(320, 180);
      final pcm = Uint8List.fromList([0, 1, 2, 3]);

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        return switch (call.method) {
          'probeVideo' => <String, Object?>{
              'durationMs': 12500,
              'width': 1280,
              'height': 720,
              'hasAudio': true,
              'mimeType': 'video/mp4',
              'byteSize': 4096,
            },
          'extractFrames' => <Object?>[
              <String, Object?>{
                'timestampMs': 1000,
                'bytes': png,
                'mimeType': 'image/png',
                'width': 320,
                'height': 180,
              },
            ],
          'extractAudioPcm16k' => pcm,
          _ => null,
        };
      });

      final bridge = MethodChannelVideoMediaHostBridge(
        channel: channel,
        platformSupported: true,
      );
      expect(await bridge.isAvailable(), isTrue);

      final probe = await bridge.probeVideo('/tmp/demo.mp4');
      expect(probe.durationMs, 12500);
      expect(probe.width, 1280);
      expect(probe.hasAudio, isTrue);

      final frames = await bridge.extractFrames(
        '/tmp/demo.mp4',
        timestampsMs: const [1000],
        maxDimension: 1024,
      );
      expect(frames, hasLength(1));
      expect(frames.single.timestampMs, 1000);
      expect(frames.single.bytes, png);

      final audio = await bridge.extractAudioPcm16k(
        '/tmp/demo.mp4',
        maxDurationMs: 12500,
      );
      expect(audio, pcm);
    });

    test('reports unavailable cleanly on unsupported hosts', () async {
      final bridge = MethodChannelVideoMediaHostBridge(
        channel: channel,
        platformSupported: false,
      );
      expect(await bridge.isAvailable(), isFalse);
      await expectLater(
        () => bridge.probeVideo('/tmp/demo.mp4'),
        throwsA(
          isA<VideoMediaBridgeException>()
              .having((e) => e.code, 'code', 'host_bridge_unavailable'),
        ),
      );
    });
  });
}
