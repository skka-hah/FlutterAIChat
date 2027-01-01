import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import '../../models/chat/chat_attachment.dart';

/// Pixel dimensions extracted from an image header.
class ImageDimensions {
  const ImageDimensions({
    required this.width,
    required this.height,
  });

  final int width;
  final int height;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ImageDimensions &&
          other.width == width &&
          other.height == height;

  @override
  int get hashCode => Object.hash(width, height);

  @override
  String toString() => 'ImageDimensions(${width}x$height)';
}

/// Output returned by an injectable downscale/re-encode callback.
class NormalizedImageBytes {
  const NormalizedImageBytes({
    required this.bytes,
    required this.mimeType,
    this.dimensions,
  });

  final Uint8List bytes;
  final String mimeType;
  final ImageDimensions? dimensions;
}

/// Hook for resizing or re-encoding oversized images before inline transport.
typedef ImageDownscaleCallback = Future<NormalizedImageBytes?> Function({
  required Uint8List bytes,
  required String mimeType,
  required int maxDimension,
  required int maxBytes,
  ImageDimensions? dimensions,
});

/// Result of inspecting and normalizing raw image bytes for transport.
class PreparedImagePayload {
  const PreparedImagePayload({
    required this.bytes,
    required this.mimeType,
    required this.dimensions,
    required this.wasDownscaled,
    required this.exceedsByteCeiling,
  });

  final Uint8List bytes;
  final String mimeType;
  final ImageDimensions? dimensions;
  final bool wasDownscaled;
  final bool exceedsByteCeiling;

  String get dataUrl => 'data:$mimeType;base64,${base64Encode(bytes)}';
}

/// Reads PNG (IHDR), JPEG (SOF0/SOF1/SOF2), or WebP (VP8/VP8L/VP8X) dimensions
/// purely from header bytes without full bitmap decoding.
ImageDimensions? readImageDimensions(Uint8List bytes) =>
    ImagePayloadNormalizer.readImageDimensions(bytes);

/// Pure-Dart image header inspector and pre-send payload normalizer.
class ImagePayloadNormalizer {
  ImagePayloadNormalizer({
    this.maxInlineBytes = defaultMaxInlineBytes,
    this.maxDimension = defaultMaxDimension,
    ImageDownscaleCallback? downscaleCallback,
  }) : _downscaleCallback = downscaleCallback ?? _defaultFlutterDownscale;

  /// Default safe inline transport ceiling (4 MiB).
  static const int defaultMaxInlineBytes = 4 * 1024 * 1024;

  /// Default maximum pixel edge before triggering optional downscaling.
  static const int defaultMaxDimension = 2048;

  /// Supported multimodal image MIME types.
  static const Set<String> supportedMimeTypes = {
    'image/png',
    'image/jpeg',
    'image/webp',
  };

  static final RegExp _dataUrlPattern = RegExp(
    r'^data:(image\/[a-zA-Z0-9.+-]+);base64,(.+)$',
    caseSensitive: false,
    dotAll: true,
  );

  final int maxInlineBytes;
  final int maxDimension;
  final ImageDownscaleCallback _downscaleCallback;

  /// Detects a supported image MIME type strictly from leading magic bytes.
  static String? detectImageMimeType(Uint8List bytes) {
    if (_isPngSignature(bytes)) {
      return 'image/png';
    }
    if (bytes.length >= 3 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xD8 &&
        bytes[2] == 0xFF) {
      return 'image/jpeg';
    }
    if (_isWebpSignature(bytes)) {
      return 'image/webp';
    }
    return null;
  }

  /// Pure-Dart header dimension parser supporting PNG (IHDR), JPEG
  /// (SOF0/SOF1/SOF2), and WebP (VP8/VP8L/VP8X).
  static ImageDimensions? readImageDimensions(Uint8List bytes) {
    if (_isPngSignature(bytes)) {
      return _readPngDimensions(bytes);
    }
    if (bytes.length >= 4 && bytes[0] == 0xFF && bytes[1] == 0xD8) {
      return _readJpegDimensions(bytes);
    }
    if (_isWebpSignature(bytes)) {
      return _readWebpDimensions(bytes);
    }
    return null;
  }

  /// Inspects dimensions, triggers the downscale hook when oversized, and
  /// checks [maxInlineBytes].
  Future<PreparedImagePayload> prepareBytes({
    required Uint8List bytes,
    required String mimeType,
  }) async {
    var workingBytes = bytes;
    var workingMimeType = mimeType.trim().toLowerCase();
    var dimensions = readImageDimensions(workingBytes);
    var wasDownscaled = false;

    final oversizedDimensions = dimensions != null &&
        (dimensions.width > maxDimension || dimensions.height > maxDimension);
    final oversizedBytes = workingBytes.length > maxInlineBytes;

    if (oversizedDimensions || oversizedBytes) {
      try {
        final resized = await _downscaleCallback(
          bytes: workingBytes,
          mimeType: workingMimeType,
          maxDimension: maxDimension,
          maxBytes: maxInlineBytes,
          dimensions: dimensions,
        );
        if (resized != null && resized.bytes.isNotEmpty) {
          final resizedDims =
              resized.dimensions ?? readImageDimensions(resized.bytes);
          final dimensionsReduced = dimensions != null &&
              resizedDims != null &&
              (resizedDims.width < dimensions.width ||
                  resizedDims.height < dimensions.height);
          final bytesReduced = resized.bytes.length < workingBytes.length;
          if (bytesReduced || dimensionsReduced) {
            workingBytes = resized.bytes;
            workingMimeType = resized.mimeType.trim().toLowerCase();
            dimensions = resizedDims;
            wasDownscaled = true;
          }
        }
      } catch (_) {
        // Graceful no-op fallback if resizing fails in headless/VM contexts.
      }
    }

    return PreparedImagePayload(
      bytes: workingBytes,
      mimeType: workingMimeType,
      dimensions: dimensions,
      wasDownscaled: wasDownscaled,
      exceedsByteCeiling: workingBytes.length > maxInlineBytes,
    );
  }

  /// Populates dimensions and normalizes inline `data_url` payloads on
  /// [attachment], enforcing [maxInlineBytes].
  ///
  /// When [bytes] are provided (e.g., freshly read from a validated host file),
  /// they are inspected and normalized into an ephemeral `data_url`. When
  /// [bytes] are omitted and `providerFileRefJson['data_url']` is already a
  /// base64 image data URL, that payload is inspected and normalized in-place.
  Future<ChatAttachment> normalizeAttachment(
    ChatAttachment attachment, {
    Uint8List? bytes,
  }) async {
    if (attachment.kind != ChatAttachmentKind.image) {
      return attachment;
    }

    Uint8List? sourceBytes = bytes;
    var sourceMimeType = attachment.mimeType.trim().toLowerCase();
    final existingRef = attachment.providerFileRefJson;
    final existingDataUrl = existingRef?['data_url'];
    var hadExistingDataUrl = false;

    if (sourceBytes == null && existingDataUrl is String) {
      final match = _dataUrlPattern.firstMatch(existingDataUrl.trim());
      if (match == null) {
        return attachment;
      }
      sourceMimeType = match.group(1)!.toLowerCase();
      try {
        sourceBytes = base64Decode(match.group(2)!);
      } on FormatException {
        return attachment;
      }
      hadExistingDataUrl = true;
    }

    if (sourceBytes == null) {
      return attachment;
    }

    final prepared = await prepareBytes(
      bytes: sourceBytes,
      mimeType: sourceMimeType,
    );

    final updatedRef = <String, dynamic>{...?existingRef};
    if (prepared.dimensions != null) {
      if (prepared.wasDownscaled || updatedRef['width'] == null) {
        updatedRef['width'] = prepared.dimensions!.width;
      }
      if (prepared.wasDownscaled || updatedRef['height'] == null) {
        updatedRef['height'] = prepared.dimensions!.height;
      }
    }

    if (prepared.exceedsByteCeiling) {
      updatedRef.remove('data_url');
      updatedRef['oversized_omitted'] = true;
    } else if (prepared.wasDownscaled || !hadExistingDataUrl) {
      updatedRef['data_url'] = prepared.dataUrl;
    }

    return attachment.copyWith(
      mimeType: prepared.mimeType,
      byteSize: prepared.bytes.length,
      providerFileRefJson: updatedRef,
    );
  }

  static Future<NormalizedImageBytes?> _defaultFlutterDownscale({
    required Uint8List bytes,
    required String mimeType,
    required int maxDimension,
    required int maxBytes,
    ImageDimensions? dimensions,
  }) async {
    final dims = dimensions ?? readImageDimensions(bytes);
    int? targetWidth;
    int? targetHeight;
    if (dims != null &&
        (dims.width > maxDimension || dims.height > maxDimension)) {
      if (dims.width >= dims.height) {
        targetWidth = maxDimension;
      } else {
        targetHeight = maxDimension;
      }
    } else if (dims != null && bytes.length > maxBytes) {
      // Gently step down large uncompressed images that still exceed maxBytes.
      final ratio = (maxBytes / bytes.length).clamp(0.25, 0.75);
      final scaledW = (dims.width * ratio).round().clamp(1, maxDimension);
      if (scaledW < dims.width) {
        targetWidth = scaledW;
      }
    } else {
      return null;
    }

    ui.Codec? codec;
    ui.Image? image;
    try {
      codec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: targetWidth,
        targetHeight: targetHeight,
      );
      final frame = await codec.getNextFrame();
      image = frame.image;
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      if (byteData == null) {
        return null;
      }
      final encoded = byteData.buffer.asUint8List(
        byteData.offsetInBytes,
        byteData.lengthInBytes,
      );
      return NormalizedImageBytes(
        bytes: encoded,
        mimeType: 'image/png',
        dimensions: ImageDimensions(width: image.width, height: image.height),
      );
    } catch (_) {
      return null;
    } finally {
      image?.dispose();
      codec?.dispose();
    }
  }

  static bool _isPngSignature(Uint8List bytes) {
    return bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47 &&
        bytes[4] == 0x0D &&
        bytes[5] == 0x0A &&
        bytes[6] == 0x1A &&
        bytes[7] == 0x0A;
  }

  static ImageDimensions? _readPngDimensions(Uint8List bytes) {
    if (bytes.length < 24) return null;
    // Chunk type at offset 12..15 must be 'IHDR'.
    if (bytes[12] != 0x49 ||
        bytes[13] != 0x48 ||
        bytes[14] != 0x44 ||
        bytes[15] != 0x52) {
      return null;
    }
    final data = ByteData.sublistView(bytes);
    final width = data.getUint32(16, Endian.big);
    final height = data.getUint32(20, Endian.big);
    if (width <= 0 || height <= 0) return null;
    return ImageDimensions(width: width, height: height);
  }

  static ImageDimensions? _readJpegDimensions(Uint8List bytes) {
    var offset = 2;
    while (offset < bytes.length) {
      if (bytes[offset] != 0xFF) {
        return null;
      }
      // Skip 0xFF fill bytes.
      while (offset < bytes.length && bytes[offset] == 0xFF) {
        offset++;
      }
      if (offset >= bytes.length) {
        return null;
      }
      final marker = bytes[offset++];
      // EOI or SOS: stop scanning markers.
      if (marker == 0xD9 || marker == 0xDA) {
        return null;
      }
      // Standalone markers without length payload (SOI, TEM, RST0..RST7).
      if (marker == 0xD8 ||
          marker == 0x01 ||
          (marker >= 0xD0 && marker <= 0xD7)) {
        continue;
      }
      if (offset + 2 > bytes.length) {
        return null;
      }
      final segmentLength = (bytes[offset] << 8) | bytes[offset + 1];
      if (segmentLength < 2 || offset + segmentLength > bytes.length) {
        return null;
      }
      // SOF0 (0xC0), SOF1 (0xC1), SOF2 (0xC2).
      if (marker == 0xC0 || marker == 0xC1 || marker == 0xC2) {
        if (segmentLength < 7 || offset + 7 > bytes.length) {
          return null;
        }
        final height = (bytes[offset + 3] << 8) | bytes[offset + 4];
        final width = (bytes[offset + 5] << 8) | bytes[offset + 6];
        if (width <= 0 || height <= 0) return null;
        return ImageDimensions(width: width, height: height);
      }
      offset += segmentLength;
    }
    return null;
  }

  static bool _isWebpSignature(Uint8List bytes) {
    return bytes.length >= 12 &&
        bytes[0] == 0x52 && // R
        bytes[1] == 0x49 && // I
        bytes[2] == 0x46 && // F
        bytes[3] == 0x46 && // F
        bytes[8] == 0x57 && // W
        bytes[9] == 0x45 && // E
        bytes[10] == 0x42 && // B
        bytes[11] == 0x50; // P
  }

  static ImageDimensions? _readWebpDimensions(Uint8List bytes) {
    if (bytes.length < 16) return null;
    final c0 = bytes[12];
    final c1 = bytes[13];
    final c2 = bytes[14];
    final c3 = bytes[15];

    // 'VP8 ' (lossy)
    if (c0 == 0x56 && c1 == 0x50 && c2 == 0x38 && c3 == 0x20) {
      if (bytes.length < 30) return null;
      // Frame tag bit 0 == 0 indicates keyframe; start code at 23..25 is 9D 01 2A.
      if ((bytes[20] & 0x01) != 0 ||
          bytes[23] != 0x9D ||
          bytes[24] != 0x01 ||
          bytes[25] != 0x2A) {
        return null;
      }
      final width = (bytes[26] | (bytes[27] << 8)) & 0x3FFF;
      final height = (bytes[28] | (bytes[29] << 8)) & 0x3FFF;
      if (width <= 0 || height <= 0) return null;
      return ImageDimensions(width: width, height: height);
    }

    // 'VP8L' (lossless)
    if (c0 == 0x56 && c1 == 0x50 && c2 == 0x38 && c3 == 0x4C) {
      if (bytes.length < 25 || bytes[20] != 0x2F) return null;
      final bits = bytes[21] |
          (bytes[22] << 8) |
          (bytes[23] << 16) |
          (bytes[24] << 24);
      final width = (bits & 0x3FFF) + 1;
      final height = ((bits >> 14) & 0x3FFF) + 1;
      if (width <= 0 || height <= 0) return null;
      return ImageDimensions(width: width, height: height);
    }

    // 'VP8X' (extended)
    if (c0 == 0x56 && c1 == 0x50 && c2 == 0x38 && c3 == 0x58) {
      if (bytes.length < 30) return null;
      final width = (bytes[24] | (bytes[25] << 8) | (bytes[26] << 16)) + 1;
      final height = (bytes[27] | (bytes[28] << 8) | (bytes[29] << 16)) + 1;
      if (width <= 0 || height <= 0) return null;
      return ImageDimensions(width: width, height: height);
    }

    return null;
  }
}
