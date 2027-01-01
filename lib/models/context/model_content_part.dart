import '../chat/chat_attachment.dart';

/// One multimodal content part inside a [SyntheticCarrier].
///
/// Sealed so token estimation and adapters can handle every part explicitly.
sealed class ModelContentPart {
  const ModelContentPart();

  /// Rough token estimate used by budget calculations.
  int get estimatedTokens;
}

/// Plain text content part.
final class TextContentPart extends ModelContentPart {
  const TextContentPart(this.text);

  final String text;

  @override
  int get estimatedTokens => text.length ~/ 4;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TextContentPart && other.text == text;

  @override
  int get hashCode => text.hashCode;

  @override
  String toString() => 'TextContentPart(length: ${text.length})';
}

/// Image content part referencing a [ChatAttachment] with optional dimension
/// and detail hints for token estimation.
final class ImageContentPart extends ModelContentPart {
  const ImageContentPart(
    this.attachment, {
    this.width,
    this.height,
    this.detail,
  });

  final ChatAttachment attachment;
  final int? width;
  final int? height;
  final String? detail;

  /// Base vision token cost for low-detail images and per-image overhead.
  static const int lowDetailTokens = 85;

  /// Token cost per 512x512 tile in auto/high detail mode.
  static const int tokensPerTile = 170;

  /// Conservative fallback when image dimensions are unavailable (4 tiles).
  static const int unknownDimensionAutoTokens =
      lowDetailTokens + tokensPerTile * 4;

  /// Effective image width, falling back to attachment metadata if present.
  int? get resolvedWidth =>
      width ?? _positiveInt(attachment.providerFileRefJson?['width']);

  /// Effective image height, falling back to attachment metadata if present.
  int? get resolvedHeight =>
      height ?? _positiveInt(attachment.providerFileRefJson?['height']);

  @override
  int get estimatedTokens {
    final normalizedDetail = detail?.trim().toLowerCase();
    if (normalizedDetail == 'low') {
      return lowDetailTokens;
    }

    final w = resolvedWidth;
    final h = resolvedHeight;
    if (w == null || h == null || w <= 0 || h <= 0) {
      return unknownDimensionAutoTokens;
    }

    // Fit within 2048x2048 while preserving aspect ratio.
    var scaledW = w.toDouble();
    var scaledH = h.toDouble();
    if (scaledW > 2048 || scaledH > 2048) {
      final scale = 2048.0 / (scaledW > scaledH ? scaledW : scaledH);
      scaledW *= scale;
      scaledH *= scale;
    }

    // Scale down so shortest side is at most 768px.
    final shortest = scaledW < scaledH ? scaledW : scaledH;
    if (shortest > 768) {
      final scale = 768.0 / shortest;
      scaledW *= scale;
      scaledH *= scale;
    }

    final tilesX = (scaledW / 512.0).ceil().clamp(1, 1 << 20);
    final tilesY = (scaledH / 512.0).ceil().clamp(1, 1 << 20);
    return lowDetailTokens + tokensPerTile * tilesX * tilesY;
  }

  static int? _positiveInt(Object? value) {
    if (value is int && value > 0) return value;
    if (value is num && value > 0) return value.round();
    return null;
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ImageContentPart &&
          other.attachment.localId == attachment.localId &&
          other.width == width &&
          other.height == height &&
          other.detail == detail;

  @override
  int get hashCode => Object.hash(attachment.localId, width, height, detail);

  @override
  String toString() =>
      'ImageContentPart(localId: ${attachment.localId}, width: $resolvedWidth, '
      'height: $resolvedHeight, detail: $detail)';
}
