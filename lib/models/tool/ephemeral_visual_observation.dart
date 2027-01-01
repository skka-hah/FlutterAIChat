import 'dart:collection';

import '../chat/chat_attachment.dart';
import '../context/planner_context_carrier.dart';
import 'tool_result.dart';

/// Transient visual payload returned by a tool call (for example an on-demand
/// compressed screenshot) that should be shown to a vision-capable planner for
/// the immediate sliding window without ever being persisted to SQLite or
/// dumped as raw base64 into prompt text.
class EphemeralVisualObservation {
  const EphemeralVisualObservation({
    required this.toolCallId,
    required this.toolName,
    required this.mimeType,
    required this.base64Data,
    this.width,
    this.height,
    this.somAnnotated = false,
    this.label,
  });

  /// Provider tool call ID (or synthetic call ID) used to pair this visual
  /// observation with its matching [SyntheticCarrier] tool result.
  final String toolCallId;

  /// Originating tool name (e.g. `phone_screen`).
  final String toolName;

  /// Image MIME type (e.g. `image/jpeg`, `image/png`).
  final String mimeType;

  /// Raw base64-encoded image bytes (without the `data:...;base64,` prefix).
  final String base64Data;

  /// Optional image width in pixels.
  final int? width;

  /// Optional image height in pixels.
  final int? height;

  /// Whether Set-of-Mark element tags were drawn onto the image.
  final bool somAnnotated;

  /// Optional concise human/context label (never contains raw base64).
  final String? label;

  /// Data URL consumed by multimodal LLM protocol adapters.
  String get dataUrl => 'data:$mimeType;base64,$base64Data';

  /// Concise text marker safe for persisted transcript projection.
  String get markerText => formatMarker(
        width: width,
        height: height,
        somAnnotated: somAnnotated,
      );

  /// Converts this transient image into an in-memory [ChatAttachment] whose
  /// `data_url` is carried directly for the outbound planner request.
  ChatAttachment toEphemeralAttachment() {
    final extension = switch (mimeType.toLowerCase()) {
      'image/png' => 'png',
      'image/webp' => 'webp',
      _ => 'jpg',
    };
    return ChatAttachment.generatedImage(
      localId: 'ephemeral_visual_$toolCallId',
      fileName: 'tool_visual.$extension',
      mimeType: mimeType,
      dataUrl: dataUrl,
      providerFileRefJson: {
        'ephemeralVisualObservation': true,
        'toolName': toolName,
        'toolCallId': toolCallId,
        if (width != null) 'width': width,
        if (height != null) 'height': height,
        if (somAnnotated) 'somAnnotated': true,
        if (label != null && label!.trim().isNotEmpty) 'label': label!.trim(),
      },
    );
  }

  /// Formats a concise prompt-safe marker describing an attached visual frame.
  static String formatMarker({
    int? width,
    int? height,
    bool somAnnotated = false,
  }) {
    final hasDims =
        width != null && width > 0 && height != null && height > 0;
    if (hasDims && somAnnotated) {
      return '[visual screenshot attached: ${width}x$height, SoM]';
    }
    if (hasDims) {
      return '[visual screenshot attached: ${width}x$height]';
    }
    if (somAnnotated) {
      return '[visual screenshot attached: SoM]';
    }
    return '[visual screenshot attached]';
  }

  /// Whether [data] contains raw transient base64 image fields that must be
  /// stripped before persisting to SQLite or projecting to text.
  static bool hasEphemeralImagePayload(Map<String, dynamic> data) {
    if (data.containsKey('imageBase64') || data.containsKey('ephemeralImage')) {
      return true;
    }
    return false;
  }

  /// Attempts to extract an [EphemeralVisualObservation] from structured tool
  /// result [data].
  ///
  /// Supports both nested `data['ephemeralImage']` maps and flat
  /// `data['imageBase64']` + `data['imageMime']` payloads.
  static EphemeralVisualObservation? tryExtractFromData(
    Map<String, dynamic> data, {
    required String toolName,
    String? toolCallId,
  }) {
    final nested = data['ephemeralImage'];
    final source = nested is Map
        ? Map<String, dynamic>.from(nested)
        : data;

    final rawBase64 = _cleanBase64(
      source['base64'] ?? source['imageBase64'] ?? source['data'],
    );
    if (rawBase64 == null) {
      return null;
    }
    final extracted = _extractMimeAndBase64(
      rawBase64,
      fallbackMime: _normalizeImageMime(
        source['mimeType'] ?? source['imageMime'] ?? data['imageMime'],
      ),
    );
    if (extracted == null) {
      return null;
    }

    final resolvedCallId = (toolCallId ?? '').trim().isNotEmpty
        ? toolCallId!.trim()
        : '${toolName}_${DateTime.now().microsecondsSinceEpoch}';
    final width = _asPositiveInt(
      source['width'] ?? source['imageWidth'] ?? data['imageWidth'],
    );
    final height = _asPositiveInt(
      source['height'] ?? source['imageHeight'] ?? data['imageHeight'],
    );
    final somAnnotated = source['somAnnotated'] == true ||
        data['somAnnotated'] == true;
    final label = _nonEmptyString(
      source['label'] ?? data['screenId'] ?? data['appName'],
    );

    return EphemeralVisualObservation(
      toolCallId: resolvedCallId,
      toolName: toolName,
      mimeType: extracted.mimeType,
      base64Data: extracted.base64Data,
      width: width,
      height: height,
      somAnnotated: somAnnotated,
      label: label,
    );
  }

  /// Returns a sanitized copy of [data] with raw base64 payloads removed so
  /// persisted DB events and step records never store large screenshots.
  ///
  /// Lightweight non-pixel metadata (`hasVisualImage`, `imageMime`,
  /// `imageWidth`, `imageHeight`, `somAnnotated`) is preserved so transcript
  /// replay can still show `[visual screenshot attached: WxH]`.
  static Map<String, dynamic> stripFromData(Map<String, dynamic> data) {
    if (!hasEphemeralImagePayload(data)) {
      return data;
    }
    final extracted = tryExtractFromData(data, toolName: 'tool');
    final sanitized = Map<String, dynamic>.from(data)
      ..remove('imageBase64')
      ..remove('ephemeralImage');
    if (extracted != null) {
      sanitized['hasVisualImage'] = true;
      sanitized['imageMime'] = extracted.mimeType;
      if (extracted.width != null) {
        sanitized['imageWidth'] = extracted.width;
      }
      if (extracted.height != null) {
        sanitized['imageHeight'] = extracted.height;
      }
      if (extracted.somAnnotated) {
        sanitized['somAnnotated'] = true;
      }
    }
    return sanitized;
  }

  /// Returns a persistence-safe [ToolResult] with raw base64 image payloads
  /// removed from `data`.
  static ToolResult stripFromToolResult(ToolResult result) {
    if (!hasEphemeralImagePayload(result.data)) {
      return result;
    }
    return ToolResult(
      toolName: result.toolName,
      status: result.status,
      summary: result.summary,
      data: stripFromData(result.data),
      executionPolicy: result.executionPolicy,
      toolAccess: result.toolAccess,
      errorMessage: result.errorMessage,
      providerCallId: result.providerCallId,
    );
  }

  /// Derives the concise prompt marker if [data] carries either a live or
  /// previously stripped visual observation.
  static String? visualMarkerFromData(Map<String, dynamic> data) {
    final extracted = tryExtractFromData(data, toolName: 'tool');
    if (extracted != null) {
      return extracted.markerText;
    }
    if (data['hasVisualImage'] == true) {
      return formatMarker(
        width: _asPositiveInt(data['imageWidth']),
        height: _asPositiveInt(data['imageHeight']),
        somAnnotated: data['somAnnotated'] == true,
      );
    }
    return null;
  }

  static String? _cleanBase64(Object? value) {
    if (value is! String) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  static ({String mimeType, String base64Data})? _extractMimeAndBase64(
    String raw, {
    required String fallbackMime,
  }) {
    final dataUrlMatch = RegExp(
      r'^data:(image\/[a-zA-Z0-9.+-]+);base64,(.+)$',
      dotAll: true,
    ).firstMatch(raw);
    if (dataUrlMatch != null) {
      final mime = dataUrlMatch.group(1)!.trim().toLowerCase();
      final body = dataUrlMatch.group(2)!.replaceAll(RegExp(r'\s+'), '');
      if (body.isEmpty) return null;
      return (mimeType: mime, base64Data: body);
    }
    final cleaned = raw.replaceAll(RegExp(r'\s+'), '');
    if (cleaned.isEmpty) return null;
    return (mimeType: fallbackMime, base64Data: cleaned);
  }

  static String _normalizeImageMime(Object? value) {
    if (value is String) {
      final trimmed = value.trim().toLowerCase();
      if (trimmed.startsWith('image/')) {
        return trimmed;
      }
    }
    return 'image/jpeg';
  }

  static int? _asPositiveInt(Object? value) {
    final parsed = switch (value) {
      int v => v,
      double v when v.isFinite => v.round(),
      String v => int.tryParse(v.trim()),
      _ => null,
    };
    return parsed != null && parsed > 0 ? parsed : null;
  }

  static String? _nonEmptyString(Object? value) {
    if (value is! String) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }
}

/// Bounded in-memory sliding window of the most recent transient visual tool
/// observations within a single turn execution.
///
/// Older frames are evicted automatically so multi-step visual tasks never
/// accumulate unbounded image payloads in context or database storage.
class EphemeralToolVisualBuffer {
  EphemeralToolVisualBuffer({this.maxFrames = 2})
      : assert(maxFrames >= 1, 'maxFrames must be at least 1');

  /// Maximum number of most recent visual frames retained in memory.
  final int maxFrames;

  final ListQueue<EphemeralVisualObservation> _frames =
      ListQueue<EphemeralVisualObservation>();

  bool get isEmpty => _frames.isEmpty;

  int get length => _frames.length;

  List<EphemeralVisualObservation> get frames =>
      List<EphemeralVisualObservation>.unmodifiable(_frames);

  /// Records a new visual observation, replacing any prior entry with the same
  /// `toolCallId` and evicting the oldest frame when exceeding [maxFrames].
  void record(EphemeralVisualObservation observation) {
    _frames.removeWhere((item) => item.toolCallId == observation.toolCallId);
    _frames.addLast(observation);
    while (_frames.length > maxFrames) {
      _frames.removeFirst();
    }
  }

  /// Looks up the active buffered frame for [toolCallId], or null if evicted.
  EphemeralVisualObservation? forToolCallId(String toolCallId) {
    for (final frame in _frames) {
      if (frame.toolCallId == toolCallId) {
        return frame;
      }
    }
    return null;
  }

  /// Clears all buffered frames.
  void clear() => _frames.clear();

  /// Attaches buffered ephemeral visual observations to their matching
  /// [SyntheticCarrier] tool result carriers for the next planner request.
  ///
  /// Frames evicted from the sliding window are omitted automatically; carriers
  /// without a matching buffered frame are returned unmodified.
  List<PlannerContextCarrier> attachToCarriers(
    List<PlannerContextCarrier> carriers,
  ) {
    if (_frames.isEmpty || carriers.isEmpty) {
      return carriers;
    }
    final byCallId = <String, EphemeralVisualObservation>{
      for (final frame in _frames) frame.toolCallId: frame,
    };
    var changed = false;
    final enriched = <PlannerContextCarrier>[];
    for (final carrier in carriers) {
      if (carrier is SyntheticCarrier &&
          carrier.role == SyntheticRole.toolResult &&
          carrier.toolCallId != null) {
        final observation = byCallId[carrier.toolCallId!];
        if (observation != null) {
          changed = true;
          enriched.add(
            SyntheticCarrier.toolResult(
              toolCallId: carrier.toolCallId!,
              content: carrier.content,
              attachments: [
                ...carrier.attachments,
                observation.toEphemeralAttachment(),
              ],
            ),
          );
          continue;
        }
      }
      enriched.add(carrier);
    }
    return changed ? enriched : carriers;
  }
}
