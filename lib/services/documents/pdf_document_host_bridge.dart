import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Basic structural metadata returned by the native PDF host bridge.
class PdfDocumentInfo {
  const PdfDocumentInfo({
    required this.pageCount,
    this.title,
    this.isEncrypted = false,
    this.canExtractText = true,
  });

  final int pageCount;
  final String? title;
  final bool isEncrypted;
  final bool canExtractText;

  factory PdfDocumentInfo.fromMap(Map<Object?, Object?> map) {
    final rawPageCount = map['pageCount'];
    final rawTitle = map['title'];
    final normalizedTitle =
        rawTitle is String && rawTitle.trim().isNotEmpty ? rawTitle.trim() : null;
    return PdfDocumentInfo(
      pageCount: rawPageCount is num ? rawPageCount.toInt() : 0,
      title: normalizedTitle,
      isEncrypted: map['isEncrypted'] == true,
      canExtractText: map['canExtractText'] != false,
    );
  }

  Map<String, dynamic> toJson() => {
        'pageCount': pageCount,
        if (title != null) 'title': title,
        'isEncrypted': isEncrypted,
        'canExtractText': canExtractText,
      };
}

/// One rasterized PDF page image returned by the native host bridge.
class RenderedPdfPage {
  const RenderedPdfPage({
    required this.pageNumber,
    required this.bytes,
    required this.mimeType,
    required this.width,
    required this.height,
  });

  /// 1-indexed page number within the PDF document.
  final int pageNumber;
  final Uint8List bytes;
  final String mimeType;
  final int width;
  final int height;

  static RenderedPdfPage? tryFromMap(Map<Object?, Object?> map) {
    final rawPageNumber = map['pageNumber'];
    final rawBytes = map['bytes'];
    final rawMimeType = map['mimeType'];
    final rawWidth = map['width'];
    final rawHeight = map['height'];
    if (rawPageNumber is! num || rawBytes is! Uint8List || rawBytes.isEmpty) {
      return null;
    }
    final pageNumber = rawPageNumber.toInt();
    if (pageNumber <= 0) {
      return null;
    }
    final mimeType =
        rawMimeType is String && rawMimeType.trim().isNotEmpty
            ? rawMimeType.trim().toLowerCase()
            : 'image/jpeg';
    return RenderedPdfPage(
      pageNumber: pageNumber,
      bytes: rawBytes,
      mimeType: mimeType,
      width: rawWidth is num ? rawWidth.toInt() : 0,
      height: rawHeight is num ? rawHeight.toInt() : 0,
    );
  }
}

/// Structured exception raised by [PdfDocumentHostBridge] for host-side PDF
/// failures such as encryption or copy-restriction.
class PdfDocumentHostException implements Exception {
  const PdfDocumentHostException(this.code, [this.message]);

  final String code;
  final String? message;

  @override
  String toString() =>
      message == null
          ? 'PdfDocumentHostException($code)'
          : 'PdfDocumentHostException($code: $message)';
}

/// Shared host bridge contract for inspecting, extracting text from, and
/// visually rendering PDF files stored inside the validated app sandbox.
abstract class PdfDocumentHostBridge {
  /// Maximum number of PDF pages rendered in a single bridge call.
  static const int maxPagesPerRender = 3;

  /// Default maximum pixel edge for rendered PDF pages.
  static const int defaultMaxRenderDimension = 1536;

  /// Default character ceiling for text extraction calls.
  static const int defaultMaxExtractChars = 16000;

  /// Reads page count, title, and encryption status without extracting body text.
  /// Returns `null` when the current platform has no PDF host implementation.
  Future<PdfDocumentInfo?> inspectPdf(String hostFilePath);

  /// Extracts text for the 1-indexed inclusive page range `[startPage, endPage]`.
  /// Returns `null` when the current platform has no PDF host implementation.
  Future<String?> extractPdfPageText(
    String hostFilePath, {
    required int startPage,
    required int endPage,
    int maxChars = defaultMaxExtractChars,
  });

  /// Renders up to [maxPagesPerRender] 1-indexed pages as bounded PNG/JPEG
  /// images for visual inspection.
  /// Returns an empty list when the current platform has no PDF host bridge.
  Future<List<RenderedPdfPage>> renderPdfPages(
    String hostFilePath, {
    required List<int> pages,
    int maxDimension = defaultMaxRenderDimension,
  });
}

/// Default MethodChannel implementation backed by `ai_chat/document_host` on
/// Android (PDFBox + PdfRenderer) and iOS (PDFKit).
class MethodChannelPdfDocumentHostBridge implements PdfDocumentHostBridge {
  static const String channelName = 'ai_chat/document_host';

  MethodChannelPdfDocumentHostBridge({
    MethodChannel? channel,
    bool? platformSupportedOverride,
  })  : _channel = channel ?? const MethodChannel(channelName),
        _platformSupportedOverride = platformSupportedOverride;

  final MethodChannel _channel;
  final bool? _platformSupportedOverride;

  bool get isSupported {
    final override = _platformSupportedOverride;
    if (override != null) {
      return override;
    }
    return !kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS);
  }

  @override
  Future<PdfDocumentInfo?> inspectPdf(String hostFilePath) async {
    if (!isSupported || hostFilePath.trim().isEmpty) {
      return null;
    }
    try {
      final result = await _channel.invokeMapMethod<Object?, Object?>(
        'inspectPdf',
        <String, Object?>{'hostFilePath': hostFilePath},
      );
      if (result == null) {
        return null;
      }
      return PdfDocumentInfo.fromMap(result);
    } on MissingPluginException {
      return null;
    } on PlatformException catch (error) {
      throw PdfDocumentHostException(
        error.code.trim().isEmpty ? 'pdf_host_error' : error.code.trim(),
        error.message,
      );
    }
  }

  @override
  Future<String?> extractPdfPageText(
    String hostFilePath, {
    required int startPage,
    required int endPage,
    int maxChars = PdfDocumentHostBridge.defaultMaxExtractChars,
  }) async {
    if (!isSupported || hostFilePath.trim().isEmpty) {
      return null;
    }
    final safeStart = startPage < 1 ? 1 : startPage;
    final safeEnd = endPage < safeStart ? safeStart : endPage;
    final safeMaxChars = maxChars.clamp(256, 64000);
    try {
      return await _channel.invokeMethod<String>(
        'extractPdfPageText',
        <String, Object?>{
          'hostFilePath': hostFilePath,
          'startPage': safeStart,
          'endPage': safeEnd,
          'maxChars': safeMaxChars,
        },
      );
    } on MissingPluginException {
      return null;
    } on PlatformException catch (error) {
      throw PdfDocumentHostException(
        error.code.trim().isEmpty ? 'pdf_host_error' : error.code.trim(),
        error.message,
      );
    }
  }

  @override
  Future<List<RenderedPdfPage>> renderPdfPages(
    String hostFilePath, {
    required List<int> pages,
    int maxDimension = PdfDocumentHostBridge.defaultMaxRenderDimension,
  }) async {
    if (!isSupported || hostFilePath.trim().isEmpty) {
      return const <RenderedPdfPage>[];
    }
    final boundedPages = <int>[];
    for (final page in pages) {
      if (page <= 0 || boundedPages.contains(page)) continue;
      boundedPages.add(page);
      if (boundedPages.length >= PdfDocumentHostBridge.maxPagesPerRender) {
        break;
      }
    }
    if (boundedPages.isEmpty) {
      return const <RenderedPdfPage>[];
    }
    final safeMaxDimension = maxDimension.clamp(
      128,
      PdfDocumentHostBridge.defaultMaxRenderDimension,
    );
    try {
      final rawList = await _channel.invokeListMethod<Object?>(
        'renderPdfPages',
        <String, Object?>{
          'hostFilePath': hostFilePath,
          'pages': boundedPages,
          'maxDimension': safeMaxDimension,
        },
      );
      if (rawList == null || rawList.isEmpty) {
        return const <RenderedPdfPage>[];
      }
      final rendered = <RenderedPdfPage>[];
      for (final item in rawList) {
        if (item is! Map) continue;
        final page = RenderedPdfPage.tryFromMap(item);
        if (page != null) {
          rendered.add(page);
        }
        if (rendered.length >= PdfDocumentHostBridge.maxPagesPerRender) {
          break;
        }
      }
      return List<RenderedPdfPage>.unmodifiable(rendered);
    } on MissingPluginException {
      return const <RenderedPdfPage>[];
    } on PlatformException catch (error) {
      throw PdfDocumentHostException(
        error.code.trim().isEmpty ? 'pdf_host_error' : error.code.trim(),
        error.message,
      );
    }
  }
}
