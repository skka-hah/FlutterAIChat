import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/services/attachments/chat_attachment_host_file_resolver.dart';
import 'package:ai_chat/services/attachments/image_payload_normalizer.dart';
import 'package:ai_chat/services/file_tools/file_tool_root_service.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List _pngHeader(int width, int height, {int extraPadding = 0}) {
  final out = BytesBuilder();
  out.add([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  final ihdrLen = ByteData(4)..setUint32(0, 13, Endian.big);
  out.add(ihdrLen.buffer.asUint8List());
  out.add(ascii.encode('IHDR'));
  final dims = ByteData(8)
    ..setUint32(0, width, Endian.big)
    ..setUint32(4, height, Endian.big);
  out.add(dims.buffer.asUint8List());
  out.add([8, 2, 0, 0, 0]);
  if (extraPadding > 0) {
    out.add(Uint8List(extraPadding));
  }
  return out.toBytes();
}

Uint8List _jpegHeader(int width, int height, {int sofMarker = 0xC0}) {
  final out = BytesBuilder();
  // SOI
  out.add([0xFF, 0xD8]);
  // APP0 segment (length 8 including length field)
  out.add([0xFF, 0xE0, 0x00, 0x08, 0x4A, 0x46, 0x49, 0x46, 0x00, 0x01]);
  // SOF segment (length 11: 2 len + 1 precision + 2 height + 2 width + 4 tail)
  final sof = ByteData(9)
    ..setUint16(0, 11, Endian.big)
    ..setUint8(2, 8)
    ..setUint16(3, height, Endian.big)
    ..setUint16(5, width, Endian.big)
    ..setUint8(7, 1)
    ..setUint8(8, 0);
  out.add([0xFF, sofMarker]);
  out.add(sof.buffer.asUint8List());
  out.add([0x00, 0x00]);
  // EOI
  out.add([0xFF, 0xD9]);
  return out.toBytes();
}

Uint8List _webpVp8Header(int width, int height) {
  final bytes = Uint8List(30);
  bytes.setRange(0, 4, ascii.encode('RIFF'));
  bytes.setRange(8, 12, ascii.encode('WEBP'));
  bytes.setRange(12, 16, ascii.encode('VP8 '));
  bytes[20] = 0x00; // keyframe
  bytes[23] = 0x9D;
  bytes[24] = 0x01;
  bytes[25] = 0x2A;
  bytes[26] = width & 0xFF;
  bytes[27] = (width >> 8) & 0x3F;
  bytes[28] = height & 0xFF;
  bytes[29] = (height >> 8) & 0x3F;
  return bytes;
}

Uint8List _webpVp8lHeader(int width, int height) {
  final bytes = Uint8List(25);
  bytes.setRange(0, 4, ascii.encode('RIFF'));
  bytes.setRange(8, 12, ascii.encode('WEBP'));
  bytes.setRange(12, 16, ascii.encode('VP8L'));
  bytes[20] = 0x2F;
  final bits = ((width - 1) & 0x3FFF) | (((height - 1) & 0x3FFF) << 14);
  bytes[21] = bits & 0xFF;
  bytes[22] = (bits >> 8) & 0xFF;
  bytes[23] = (bits >> 16) & 0xFF;
  bytes[24] = (bits >> 24) & 0xFF;
  return bytes;
}

Uint8List _webpVp8xHeader(int width, int height) {
  final bytes = Uint8List(30);
  bytes.setRange(0, 4, ascii.encode('RIFF'));
  bytes.setRange(8, 12, ascii.encode('WEBP'));
  bytes.setRange(12, 16, ascii.encode('VP8X'));
  final w = width - 1;
  final h = height - 1;
  bytes[24] = w & 0xFF;
  bytes[25] = (w >> 8) & 0xFF;
  bytes[26] = (w >> 16) & 0xFF;
  bytes[27] = h & 0xFF;
  bytes[28] = (h >> 8) & 0xFF;
  bytes[29] = (h >> 16) & 0xFF;
  return bytes;
}

void main() {
  group('readImageDimensions and detectImageMimeType', () {
    test('parses PNG IHDR dimensions', () {
      final bytes = _pngHeader(1280, 720);
      expect(ImagePayloadNormalizer.detectImageMimeType(bytes), 'image/png');
      expect(
        readImageDimensions(bytes),
        const ImageDimensions(width: 1280, height: 720),
      );
    });

    test('parses JPEG SOF0, SOF1, and SOF2 dimensions', () {
      for (final marker in [0xC0, 0xC1, 0xC2]) {
        final bytes = _jpegHeader(1920, 1080, sofMarker: marker);
        expect(ImagePayloadNormalizer.detectImageMimeType(bytes), 'image/jpeg');
        expect(
          readImageDimensions(bytes),
          const ImageDimensions(width: 1920, height: 1080),
          reason: 'marker=0x${marker.toRadixString(16)}',
        );
      }
    });

    test('parses WebP VP8, VP8L, and VP8X dimensions', () {
      final vp8 = _webpVp8Header(640, 480);
      final vp8l = _webpVp8lHeader(800, 600);
      final vp8x = _webpVp8xHeader(3000, 2000);

      expect(ImagePayloadNormalizer.detectImageMimeType(vp8), 'image/webp');
      expect(
        readImageDimensions(vp8),
        const ImageDimensions(width: 640, height: 480),
      );
      expect(
        readImageDimensions(vp8l),
        const ImageDimensions(width: 800, height: 600),
      );
      expect(
        readImageDimensions(vp8x),
        const ImageDimensions(width: 3000, height: 2000),
      );
    });

    test('returns null cleanly on truncated or non-image bytes', () {
      expect(readImageDimensions(Uint8List(0)), isNull);
      expect(readImageDimensions(Uint8List.fromList([0x89, 0x50, 0x4E])), isNull);
      expect(readImageDimensions(Uint8List.fromList(utf8.encode('plain text'))), isNull);
      expect(
        ImagePayloadNormalizer.detectImageMimeType(
          Uint8List.fromList(utf8.encode('plain text')),
        ),
        isNull,
      );
    });
  });

  group('ImagePayloadNormalizer', () {
    test('populates width and height and triggers downscale hook when oversized',
        () async {
      var hookCalls = 0;
      final normalizer = ImagePayloadNormalizer(
        maxDimension: 2048,
        maxInlineBytes: 1024,
        downscaleCallback: ({
          required bytes,
          required mimeType,
          required maxDimension,
          required maxBytes,
          dimensions,
        }) async {
          hookCalls++;
          expect(dimensions, const ImageDimensions(width: 4000, height: 3000));
          final smaller = _pngHeader(1600, 1200);
          return NormalizedImageBytes(
            bytes: smaller,
            mimeType: 'image/png',
            dimensions: const ImageDimensions(width: 1600, height: 1200),
          );
        },
      );

      final attachment = ChatAttachment.image(
        localId: 'big-1',
        fileName: 'big.png',
        mimeType: 'image/png',
        status: ChatAttachmentStatus.ready,
      );
      final normalized = await normalizer.normalizeAttachment(
        attachment,
        bytes: _pngHeader(4000, 3000, extraPadding: 2048),
      );

      expect(hookCalls, 1);
      expect(normalized.providerFileRefJson?['width'], 1600);
      expect(normalized.providerFileRefJson?['height'], 1200);
      expect(
        normalized.providerFileRefJson?['data_url'],
        startsWith('data:image/png;base64,'),
      );
    });

    test('omits data_url when bytes still exceed maxInlineBytes after no-op hook',
        () async {
      final normalizer = ImagePayloadNormalizer(
        maxInlineBytes: 64,
        downscaleCallback: ({
          required bytes,
          required mimeType,
          required maxDimension,
          required maxBytes,
          dimensions,
        }) async =>
            null,
      );

      final oversized = _pngHeader(300, 200, extraPadding: 256);
      final attachment = ChatAttachment.image(
        localId: 'huge-1',
        fileName: 'huge.png',
        mimeType: 'image/png',
        status: ChatAttachmentStatus.ready,
        providerFileRefJson: {
          'data_url': 'data:image/png;base64,${base64Encode(oversized)}',
        },
      );

      final normalized = await normalizer.normalizeAttachment(attachment);
      expect(normalized.providerFileRefJson?['width'], 300);
      expect(normalized.providerFileRefJson?['height'], 200);
      expect(normalized.providerFileRefJson?['data_url'], isNull);
      expect(normalized.providerFileRefJson?['oversized_omitted'], isTrue);
    });

    test('default downscale hook degrades gracefully without crashing in unit tests',
        () async {
      final normalizer = ImagePayloadNormalizer(maxDimension: 2048);
      final syntheticHuge = _pngHeader(4096, 2160);
      final prepared = await normalizer.prepareBytes(
        bytes: syntheticHuge,
        mimeType: 'image/png',
      );

      expect(prepared.dimensions, const ImageDimensions(width: 4096, height: 2160));
      expect(prepared.exceedsByteCeiling, isFalse);
    });
  });

  group('ChatAttachmentHostFileResolver multimodal toolResult & security', () {
    late Directory tempRoot;
    late Directory outsideDir;
    late FileToolRootService rootService;
    late ChatAttachmentHostFileResolver resolver;

    setUp(() async {
      tempRoot = await Directory.systemTemp.createTemp('resolver-root-');
      outsideDir = await Directory.systemTemp.createTemp('resolver-outside-');
      rootService = FileToolRootService(rootDirectory: tempRoot);
      await rootService.ensureReady();
      resolver = ChatAttachmentHostFileResolver(rootService: rootService);
    });

    tearDown(() async {
      if (tempRoot.existsSync()) await tempRoot.delete(recursive: true);
      if (outsideDir.existsSync()) await outsideDir.delete(recursive: true);
    });

    test('resolves validated workspace image on toolResult with dimensions and data_url',
        () async {
      final imageFile = File('${tempRoot.path}/workspaces/.default/screens/chart.png');
      await imageFile.parent.create(recursive: true);
      await imageFile.writeAsBytes(_pngHeader(640, 360));

      final carrier = SyntheticCarrier.toolResult(
        toolCallId: 'call_read_1',
        content: 'Read path: /workspaces/.default/screens/chart.png',
        attachments: [
          ChatAttachment.image(
            localId: 'read-1',
            fileName: 'chart.png',
            mimeType: 'image/png',
            status: ChatAttachmentStatus.ready,
            localPath: '/workspaces/.default/screens/chart.png',
          ),
        ],
      );

      final resolved = await resolver.forRequest([carrier]);
      final toolCarrier = resolved.single as SyntheticCarrier;
      expect(toolCarrier.role, SyntheticRole.toolResult);
      expect(toolCarrier.toolCallId, 'call_read_1');
      final attachment = toolCarrier.attachments.single;
      expect(
        attachment.providerFileRefJson?['data_url'],
        startsWith('data:image/png;base64,'),
      );
      expect(attachment.providerFileRefJson?['width'], 640);
      expect(attachment.providerFileRefJson?['height'], 360);
    });

    test('rejects traversal, symlink escape, and non-image workspace files',
        () async {
      final wsDir = Directory('${tempRoot.path}/workspaces/ws1');
      await wsDir.create(recursive: true);

      // Non-image text masquerading as PNG
      final fakePng = File('${wsDir.path}/secret.png');
      await fakePng.writeAsString('not a png file');

      // Outside file targeted by symlink inside workspace
      final outsidePng = File('${outsideDir.path}/escape.png');
      await outsidePng.writeAsBytes(_pngHeader(100, 100));
      final symlinkPath = '${wsDir.path}/link.png';
      await Link(symlinkPath).create(outsidePng.path);

      final traversalAttachment = ChatAttachment.image(
        localId: 't1',
        fileName: 'escape.png',
        mimeType: 'image/png',
        status: ChatAttachmentStatus.ready,
        localPath: '/workspaces/ws1/../../escape.png',
      );
      final fakeAttachment = ChatAttachment.image(
        localId: 't2',
        fileName: 'secret.png',
        mimeType: 'image/png',
        status: ChatAttachmentStatus.ready,
        localPath: '/workspaces/ws1/secret.png',
      );
      final symlinkAttachment = ChatAttachment.image(
        localId: 't3',
        fileName: 'link.png',
        mimeType: 'image/png',
        status: ChatAttachmentStatus.ready,
        localPath: '/workspaces/ws1/link.png',
      );
      final nonImageMimeAttachment = ChatAttachment.image(
        localId: 't4',
        fileName: 'notes.txt',
        mimeType: 'text/plain',
        status: ChatAttachmentStatus.ready,
        localPath: '/workspaces/ws1/secret.png',
      );

      final resolved = await resolver.forRequest([
        SyntheticCarrier.toolResult(
          toolCallId: 'call_sec',
          content: 'test',
          attachments: [
            traversalAttachment,
            fakeAttachment,
            symlinkAttachment,
            nonImageMimeAttachment,
          ],
        ),
      ]);

      final attachments = (resolved.single as SyntheticCarrier).attachments;
      for (final att in attachments) {
        expect(
          att.providerFileRefJson?['data_url'],
          isNull,
          reason: 'attachment ${att.localId} must not be encoded',
        );
      }
    });
  });
}
