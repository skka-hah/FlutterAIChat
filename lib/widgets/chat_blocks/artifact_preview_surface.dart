import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'package:ai_chat/models/artifact/artifact_render_session_snapshot.dart';
import 'package:ai_chat/providers/streaming_trace_providers.dart';
import 'package:ai_chat/services/artifact/artifact_render_session_recorder.dart';
import 'package:ai_chat/services/artifact/artifact_host_style_builder.dart';
import 'package:ai_chat/services/artifact/artifact_icons.dart';
import 'package:ai_chat/services/artifact/artifact_control_script.dart';
import 'package:ai_chat/services/artifact/artifact_motion_script.dart';
import 'package:ai_chat/services/artifact/artifact_label_layout_script.dart';
import 'package:ai_chat/services/artifact/artifact_streaming_dom.dart';
import 'package:ai_chat/services/web_search_images.dart';
import 'package:ai_chat/services/artifact/artifact_source_edits.dart';
import 'package:ai_chat/services/artifact/artifact_webview_lease_coordinator.dart';
import 'package:ai_chat/services/debug/streaming_visibility_reporter.dart';
import 'package:ai_chat/services/artifact/artifact_theme_token_mapper.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/utils/logger.dart';
import 'package:ai_chat/widgets/chat_blocks/artifact_page_loading.dart';
import 'package:ai_chat/widgets/chat_blocks/artifact_preview_page_storage.dart';
import 'package:ai_chat/widgets/chat_timeline/viewport_geometry.dart';
import 'package:ai_chat/widgets/tool_renderers/tool_running_effects.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart'
    show OptionalMethodChannel, PlatformException;
import 'package:flutter_riverpod/flutter_riverpod.dart' show ProviderScope;
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

const double _minArtifactPreviewHeight = 180;
const double _defaultArtifactPreviewHeight = 260;
const double _maxArtifactPreviewHeightFloor = 12000;
const String _artifactHeightChannelName = 'ArtifactHeight';
const String _artifactRenderStateChannelName = 'ArtifactRenderState';
const Duration _streamingDebounceDelay = Duration(milliseconds: 240);
const Duration _heightUpdateDebounceDelay = Duration(milliseconds: 100);
const String _artifactPreviewLogTag = 'ArtifactPreviewSurface';
const String _artifactPreviewSweepShellKey = 'artifact-preview-sweep-shell';
const String _artifactPreviewResizeShieldKey = 'artifact-preview-resize-shield';
const int _maxRuntimeApplyRetries = 3;
const int _artifactHeightRenderProbeMaxFrames = 3;

/// Upper bound for waiting on the host document before a runtime apply.
/// Mutable so tests can shorten it; production code never reassigns it.
@visibleForTesting
Duration artifactControllerReadyTimeout = const Duration(seconds: 8);

/// Bound a JavaScript bridge call even when the content process stops replying.
@visibleForTesting
Duration artifactRuntimeApplyTimeout = const Duration(seconds: 8);

/// How long a prepared final controller may stay un-promoted before the
/// surface falls back to reloading the final document on the active
/// controller.
@visibleForTesting
Duration artifactTakeoverFallbackDelay = const Duration(seconds: 10);

/// Delay before probing a re-attached WebView (controllerOnly → mounted).
/// iOS may have killed the suspended content process while the view was
/// off-screen; the probe detects that and triggers a full reload.
@visibleForTesting
Duration artifactLeaseReattachProbeDelay = const Duration(milliseconds: 300);

/// Upper bound for the re-attach probe JavaScript round trip.
@visibleForTesting
Duration artifactLeaseReattachProbeTimeout = const Duration(seconds: 2);

const Key artifactPreviewLeasePlaceholderKey =
    Key('artifact-preview-lease-placeholder');

void _defaultLeaseObservationSink(String event, Map<String, Object?> data) {
  Logger.temp(
    'ArtifactWebViewLease',
    event,
    reason: 'artifact webview lease coordination',
    data: Map<String, dynamic>.from(data),
  );
}

double clampArtifactPreviewHeight(
  double rawHeight, {
  required double viewportHeight,
}) {
  if (!rawHeight.isFinite) {
    return _defaultArtifactPreviewHeight;
  }
  final maxHeight = math.max(
    viewportHeight.isFinite && viewportHeight > 0 ? viewportHeight * 8.0 : 0.0,
    _maxArtifactPreviewHeightFloor,
  );
  return rawHeight
      .clamp(
        _minArtifactPreviewHeight,
        maxHeight,
      )
      .toDouble();
}

@visibleForTesting
double resolveNextArtifactPreviewHeight({
  required double currentAppliedHeight,
  required double sampledHeight,
  required bool isRuntimePreview,
}) {
  if (!isRuntimePreview) {
    return sampledHeight;
  }
  return math.max(currentAppliedHeight, sampledHeight).toDouble();
}

@visibleForTesting
bool shouldApplyArtifactHeightImmediately({
  required double currentAppliedHeight,
  required double nextResolvedHeight,
  required bool isRuntimePreview,
}) {
  return isRuntimePreview && nextResolvedHeight > currentAppliedHeight;
}

@visibleForTesting
bool shouldStartArtifactHeightRenderShield({
  required double currentAppliedHeight,
  required double nextResolvedHeight,
  required bool isRuntimePreview,
  required bool enableInternalScroll,
}) {
  return isRuntimePreview &&
      !enableInternalScroll &&
      nextResolvedHeight > currentAppliedHeight;
}

@visibleForTesting
bool shouldContinueArtifactHeightRenderProbe({
  required double configuredHeight,
  required double? renderHeight,
  required int remainingFrames,
}) {
  if (remainingFrames <= 0) {
    return false;
  }
  final normalizedRenderHeight = _normalizePositiveHeight(renderHeight);
  if (normalizedRenderHeight == null) {
    return true;
  }
  return (configuredHeight - normalizedRenderHeight).abs() > 0.5;
}

enum ArtifactMeasuredHeightBasis {
  reported,
  artifactRect,
  body,
  rootOffset,
  rootScroll,
}

class ArtifactMeasuredHeightResolution {
  const ArtifactMeasuredHeightResolution({
    required this.height,
    required this.basis,
  });

  final double height;
  final ArtifactMeasuredHeightBasis basis;
}

class ArtifactHostViewportMetrics {
  const ArtifactHostViewportMetrics({
    required this.configuredPreviewHeight,
    required this.renderHeight,
    required this.overshootPx,
    required this.gapFromMeasuredHeightPx,
    required this.gapFromClampedHeightPx,
  });

  final double configuredPreviewHeight;
  final double renderHeight;
  final double overshootPx;
  final double? gapFromMeasuredHeightPx;
  final double? gapFromClampedHeightPx;
}

@visibleForTesting
bool shouldPrepareFinalArtifactTakeover({
  required String source,
  required String? lastRenderedSource,
  required String? pendingFinalSource,
  required bool hasPendingFinalController,
  required bool isRuntimePreview,
  required bool previousWasRuntimePreview,
}) {
  if (isRuntimePreview) {
    return false;
  }
  if (pendingFinalSource == source && hasPendingFinalController) {
    return false;
  }
  if (previousWasRuntimePreview) {
    return true;
  }
  return lastRenderedSource != source || hasPendingFinalController;
}

@visibleForTesting
bool shouldReloadArtifactHostDocumentForThemeChange({
  required String? source,
}) {
  return source != null && source.trim().isNotEmpty;
}

@visibleForTesting
bool shouldRebuildArtifactHostForRuntimeRestart({
  required bool isRuntimePreview,
  required bool previousWasRuntimePreview,
}) {
  return isRuntimePreview && !previousWasRuntimePreview;
}

/// Sub-resource failures (images, fonts, blocked requests) must not replace
/// the whole preview; only main-frame errors should surface. Platforms that
/// don't report the frame (`null`) are treated as main-frame to stay safe.
@visibleForTesting
bool shouldSurfaceArtifactWebResourceError({required bool? isForMainFrame}) {
  return isForMainFrame != false;
}

/// `runJavaScriptReturningResult` wraps string results in JSON quotes on
/// Android but returns them raw on iOS, so both forms must be accepted.
@visibleForTesting
bool isArtifactApplyResultSuccess(Object? rawResult) {
  if (rawResult == null) {
    return false;
  }
  var text = rawResult.toString().trim();
  if (text.length >= 2 && text.startsWith('"') && text.endsWith('"')) {
    text = text.substring(1, text.length - 1);
  }
  return text == 'success';
}

enum ArtifactHostViewportProbeStatus {
  ok,
  noContext,
  noRenderObject,
  nonRenderBox,
  noSize,
  invalidHeight,
}

extension ArtifactHostViewportProbeStatusWireName
    on ArtifactHostViewportProbeStatus {
  String get wireName {
    switch (this) {
      case ArtifactHostViewportProbeStatus.ok:
        return 'ok';
      case ArtifactHostViewportProbeStatus.noContext:
        return 'no_context';
      case ArtifactHostViewportProbeStatus.noRenderObject:
        return 'no_render_object';
      case ArtifactHostViewportProbeStatus.nonRenderBox:
        return 'non_render_box';
      case ArtifactHostViewportProbeStatus.noSize:
        return 'no_size';
      case ArtifactHostViewportProbeStatus.invalidHeight:
        return 'invalid_height';
    }
  }
}

class ArtifactHostViewportProbeSample {
  const ArtifactHostViewportProbeSample({
    required this.status,
    required this.renderHeight,
  });

  final ArtifactHostViewportProbeStatus status;
  final double? renderHeight;
}

@visibleForTesting
ArtifactHostViewportProbeStatus resolveArtifactHostViewportProbeStatus({
  required bool hasContext,
  required bool hasRenderObject,
  required bool isRenderBox,
  required bool hasSize,
  required double? renderHeight,
}) {
  if (!hasContext) {
    return ArtifactHostViewportProbeStatus.noContext;
  }
  if (!hasRenderObject) {
    return ArtifactHostViewportProbeStatus.noRenderObject;
  }
  if (!isRenderBox) {
    return ArtifactHostViewportProbeStatus.nonRenderBox;
  }
  if (!hasSize) {
    return ArtifactHostViewportProbeStatus.noSize;
  }
  if (_normalizePositiveHeight(renderHeight) == null) {
    return ArtifactHostViewportProbeStatus.invalidHeight;
  }
  return ArtifactHostViewportProbeStatus.ok;
}

@visibleForTesting
ArtifactMeasuredHeightResolution? resolveArtifactMeasuredHeight({
  required double? reportedHeight,
  double? artifactRectHeight,
  double? bodyScrollHeight,
  double? bodyOffsetHeight,
  double? rootScrollHeight,
  double? rootOffsetHeight,
}) {
  final hasStructuredMetrics = artifactRectHeight != null ||
      bodyScrollHeight != null ||
      bodyOffsetHeight != null ||
      rootScrollHeight != null ||
      rootOffsetHeight != null;

  final artifactRect = _normalizePositiveHeight(
    artifactRectHeight,
    roundUp: true,
  );
  if (artifactRect != null) {
    return ArtifactMeasuredHeightResolution(
      height: artifactRect,
      basis: ArtifactMeasuredHeightBasis.artifactRect,
    );
  }

  final bodyHeight = _maxNormalizedPositiveHeight(
    bodyScrollHeight,
    bodyOffsetHeight,
  );
  if (bodyHeight != null) {
    return ArtifactMeasuredHeightResolution(
      height: bodyHeight,
      basis: ArtifactMeasuredHeightBasis.body,
    );
  }

  final rootOffset = _normalizePositiveHeight(rootOffsetHeight);
  if (rootOffset != null) {
    return ArtifactMeasuredHeightResolution(
      height: rootOffset,
      basis: ArtifactMeasuredHeightBasis.rootOffset,
    );
  }

  final rootScroll = _normalizePositiveHeight(rootScrollHeight);
  if (rootScroll != null) {
    return ArtifactMeasuredHeightResolution(
      height: rootScroll,
      basis: ArtifactMeasuredHeightBasis.rootScroll,
    );
  }

  final reported = _normalizePositiveHeight(reportedHeight);
  if (reported != null || !hasStructuredMetrics) {
    if (reported == null) {
      return null;
    }
    return ArtifactMeasuredHeightResolution(
      height: reported,
      basis: ArtifactMeasuredHeightBasis.reported,
    );
  }

  return null;
}

@visibleForTesting
ArtifactHostViewportMetrics? resolveArtifactHostViewportMetrics({
  required double configuredPreviewHeight,
  required double? hostRenderHeight,
  required double? measuredHeight,
  required double? clampedHeight,
}) {
  final renderHeight = _normalizePositiveHeight(hostRenderHeight);
  if (renderHeight == null) {
    return null;
  }
  final configuredHeight =
      _normalizePositiveHeight(configuredPreviewHeight) ?? renderHeight;
  final normalizedMeasuredHeight = _normalizePositiveHeight(measuredHeight);
  final normalizedClampedHeight = _normalizePositiveHeight(clampedHeight);
  return ArtifactHostViewportMetrics(
    configuredPreviewHeight: configuredHeight,
    renderHeight: renderHeight,
    overshootPx: (renderHeight - configuredHeight).clamp(0.0, double.infinity),
    gapFromMeasuredHeightPx: normalizedMeasuredHeight == null
        ? null
        : (renderHeight - normalizedMeasuredHeight).clamp(0.0, double.infinity),
    gapFromClampedHeightPx: normalizedClampedHeight == null
        ? null
        : (renderHeight - normalizedClampedHeight).clamp(0.0, double.infinity),
  );
}

double? _normalizePositiveHeight(
  double? value, {
  bool roundUp = false,
}) {
  if (value == null || !value.isFinite || value <= 0) {
    return null;
  }
  return roundUp ? value.ceilToDouble() : value;
}

double? _maxNormalizedPositiveHeight(double? first, double? second) {
  final a = _normalizePositiveHeight(first);
  final b = _normalizePositiveHeight(second);
  if (a == null) {
    return b;
  }
  if (b == null) {
    return a;
  }
  return a > b ? a : b;
}

// Both documents must agree on whether to supply the outer host. Only a
// leading document declaration counts. Tags in literal content do not.
const _documentStart =
    r'^\s*(?:<!--[\s\S]*?-->\s*)*(?:<!doctype\s+html\b|<(?:html|head)(?=[\s>]))';
final _documentStartPattern = RegExp(_documentStart, caseSensitive: false);

// Restrict network loads to the photo paths known to this document.
// CSP ignores URL queries, so keep the exact URL in the ID map only.
String _artifactResourcePolicy(Iterable<String> photos) {
  final paths = photos.map((url) {
    final uri = Uri.parse(url);
    final path = uri.path.replaceAll(';', '%3B').replaceAll(',', '%2C');
    return const HtmlEscape().convert('${uri.origin}$path');
  }).toSet();
  final sources = ['data:', 'blob:', ...paths].join(' ');
  return '''<meta name="referrer" content="no-referrer">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src $sources; style-src 'unsafe-inline' data:; font-src data:; script-src 'unsafe-inline' 'unsafe-eval' data: blob:; connect-src 'none'; media-src data: blob:; frame-src data: blob:; object-src 'none'; base-uri 'none'; form-action 'none'; navigate-to 'none'">''';
}

// A saved document contains the resolved photos, including when reopened
// without its chat timeline. Ignore unrelated URLs and mismatched IDs.
Iterable<String> _savedPhotos(String source) sync* {
  if (!source.toLowerCase().contains('data-photo-id')) return;
  final doc = html.parseFragment(source);
  for (final image in doc.querySelectorAll('img[data-photo-id][src]')) {
    final url = image.attributes['src']!;
    if (isPublicImageUrl(url) &&
        webSearchPhotoId(url) == image.attributes['data-photo-id']) {
      yield url;
    }
  }
}

/// Builds a constrained HTML document for native artifact preview.
String buildArtifactPreviewDocument({
  bool lockScroll = true,
  String? initialMarkup,
  Map<String, String> photoUrls = const {},
  Map<String, String> hostCssVariables = const <String, String>{},
}) {
  final hostStyles = buildArtifactPreviewHostStyles(hostCssVariables);
  final photos = {
    for (final entry in photoUrls.entries)
      if (isPublicImageUrl(entry.value) &&
          webSearchPhotoId(entry.value) == entry.key)
        entry.key: entry.value,
  };
  // Bootstrap through the same inert DOM path as subsequent deltas. Encoding
  // the markup keeps even a literal closing script tag out of the host code.
  final firstPaint = initialMarkup == null
      ? ''
      : '<script>window.__applyArtifactPayload__("${base64Encode(utf8.encode(initialMarkup))}")</script>';
  final headInjection = '''
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
${_artifactResourcePolicy(photos.values)}
<base target="_self">
<script>
  (function() {
${ArtifactIcons.scriptForSource(initialMarkup ?? '', allowDynamicAdd: true)}
$_artifactReadoutScript
    const isFullDocumentSource = source => /$_documentStart/i.test(source);
    const applyManagedHead = (parsed) => {
      document.head
        .querySelectorAll('[data-artifact-managed-head="true"]')
        .forEach((node) => node.remove());
      Array.from(parsed.head.children).forEach((node) => {
        // The preview is inert. Only the document's own styles apply.
        if (node.localName !== 'style') return;
        const clone = node.cloneNode(true);
        clone.setAttribute('data-artifact-managed-head', 'true');
        document.head.appendChild(clone);
      });
    };
$artifactLabelLayoutScript
    document.addEventListener('DOMContentLoaded', () => {
      labelLayout.watch(document.getElementById('artifact-root'), false);
    });
    const photoUrls = ${jsonEncode(photos)};
$artifactStreamingDom
    window.__applyArtifactSource__ = (rawSource) => {
      try {
        const root = document.getElementById('artifact-root');
        if (!root) {
          return 'no-root';
        }
        const source = rawSource || '';
        if (!paintPreview(root, source)) return 'success';
        fitReadouts(root);
        lockScroll();
        requestAnimationFrame(postHeight);
        if (window.__artifactDomCommit__) {
          window.__artifactDomCommit__({
            sourceLength: source.length,
            artifactRectHeight: root.getBoundingClientRect().height
          });
        }
        return 'success';
      } catch (e) {
        return 'error:' + e.message;
      }
    };
    const decodeArtifactPayload = (base64Payload) => {
      const binary = atob(base64Payload || '');
      const bytes = Uint8Array.from(binary, (ch) => ch.charCodeAt(0));
      if (typeof TextDecoder !== 'undefined') {
        return new TextDecoder().decode(bytes);
      }
      let percentEncoded = '';
      bytes.forEach((value) => {
        percentEncoded += '%' + value.toString(16).padStart(2, '0');
      });
      return decodeURIComponent(percentEncoded);
    };
    window.__applyArtifactPayload__ = (base64Payload) => {
      try {
        return window.__applyArtifactSource__(decodeArtifactPayload(base64Payload));
      } catch (e) {
        return 'error:' + e.message;
      }
    };
    window.__artifactDomCommit__ = (meta) => {
      if (window.ArtifactRenderState &&
          typeof window.ArtifactRenderState.postMessage === 'function') {
        window.ArtifactRenderState.postMessage(JSON.stringify({
          event: 'dom_commit',
          sourceLength: meta && meta.sourceLength,
          artifactRectHeight: meta && meta.artifactRectHeight
        }));
      }
    };
${_artifactViewportScript(lockScroll: lockScroll, isRuntimePreview: true)}
  })();
</script>
$hostStyles
${ArtifactIcons.style}
${ArtifactHostStyleBuilder.controlPaint}
<style>
#artifact-root * { animation: none !important; transition: none !important; }
</style>
''';
  return '''
<!DOCTYPE html>
<html>
  <head>
    $headInjection
  </head>
  <body>
    <div id="artifact-root"></div>
    $firstPaint
  </body>
</html>
''';
}

/// Builds the final preview document by loading the complete source as a
/// browser document, with host measurement, theme and touch handling.
String buildFinalArtifactPreviewDocument(
  String source, {
  bool lockScroll = true,
  bool reduceMotion = false,
  Map<String, String> hostCssVariables = const <String, String>{},
}) {
  final headInjection = _buildArtifactPreviewHeadInjection(
    source: source,
    photoUrls: _savedPhotos(source),
    lockScroll: lockScroll,
    reduceMotion: reduceMotion,
    hostCssVariables: hostCssVariables,
  );
  if (_documentStartPattern.hasMatch(source)) {
    // Insert after an actual opening tag. Preserve the rest byte for byte,
    // including quoted > characters, scripts, comments and SVG attributes.
    final doc = html.parse(source, generateSpans: true);
    final head = doc.head?.sourceSpan == null ? null : doc.head;
    final anchor = head ??
        (doc.documentElement?.sourceSpan != null
            ? doc.documentElement
            : doc.nodes.whereType<dom.DocumentType>().firstOrNull);
    if (anchor != null) {
      final offset = ArtifactSourceEdits(source).endOf(anchor);
      return source.replaceRange(offset, offset,
          head == null ? '<head>$headInjection</head>' : headInjection);
    }
  }
  return '''
<!DOCTYPE html>
<html>
  <head>
    $headInjection
  </head>
  <body>
    <div id="artifact-root">
      $source
    </div>
  </body>
</html>
''';
}

// Preview and final layout must agree before their first height reports.
// Keep a fitted size during dragging so adjacent controls remain stationary.
const _artifactReadoutScript = r'''
    const fitReadout = output => {
      if (output.childElementCount) return;
      const wrap = output.style.whiteSpace;
      output.style.whiteSpace = 'nowrap';
      const width = output.clientWidth;
      const content = output.scrollWidth;
      if (width > 0 && content > width) {
        const size = parseFloat(getComputedStyle(output).fontSize);
        if (size > 16) {
          output.style.fontSize = Math.max(16, Math.floor(size * width / content)) + 'px';
        }
      }
      output.style.whiteSpace = wrap;
    };
    const fitReadouts = root => {
      root.querySelectorAll('.viz output.viz-readout').forEach(fitReadout);
    };
''';

// Keep the sizing and explicit remeasurement contract identical across hosts.
String _artifactViewportScript({
  required bool lockScroll,
  required bool isRuntimePreview,
}) {
  final loadProbes = isRuntimePreview
      ? '      requestAnimationFrame(postHeight);'
      : '''
      postHeight();
      requestAnimationFrame(postHeight);
      setTimeout(postHeight, 120);
      setTimeout(postHeight, 360);''';
  return '''
    const lockScroll = () => {
      if (document.documentElement) {
        document.documentElement.style.overflow = '${lockScroll ? 'hidden' : 'auto'}';
        document.documentElement.style.touchAction = '${lockScroll ? 'none' : 'auto'}';
      }
      if (document.body) {
        document.body.style.overflow = '${lockScroll ? 'hidden' : 'auto'}';
        document.body.style.touchAction = '${lockScroll ? 'none' : 'auto'}';
      }
    };
    // The same layout can be reported by apply, resize, ResizeObserver and
    // load. Remember only the most recent row extent for this document.
    let lastHeight, lastBasis;
    const postHeight = (force = false) => {
      const channel = window.ArtifactHeight;
      if (!channel || typeof channel.postMessage !== 'function') return;
      const root = document.documentElement;
      // A detached WebView can wrap every character onto its own line.
      if (!root || !root.clientWidth) return;
      const body = document.body;
      const artifactRoot = document.getElementById('artifact-root');
      const artifactRectHeight = artifactRoot
        ? artifactRoot.getBoundingClientRect().height
        : 0;
      // An empty host's viewport must not size the row.
      if (artifactRoot && !artifactRectHeight) return;
      let height = Math.ceil(artifactRectHeight);
      let heightBasis = 'artifactRect';
      if (!height) {
        height = Math.max(body?.scrollHeight || 0, body?.offsetHeight || 0);
        heightBasis = 'body';
        if (!height) {
          height = root.offsetHeight || root.scrollHeight;
          heightBasis = root.offsetHeight ? 'rootOffset' : 'rootScroll';
        }
      }
      // Animation-frame callbacks pass a timestamp, never an explicit true.
      if (!height || (force !== true && height === lastHeight && heightBasis === lastBasis)) return;
      channel.postMessage(JSON.stringify({
        event: 'height_measure',
        height,
        heightBasis,
        artifactRectHeight,
        artifactOffsetHeight: artifactRoot?.offsetHeight || 0,
        artifactScrollHeight: artifactRoot?.scrollHeight || 0,
        artifactClientHeight: artifactRoot?.clientHeight || 0,
        bodyScrollHeight: body?.scrollHeight || 0,
        bodyOffsetHeight: body?.offsetHeight || 0,
        bodyClientHeight: body?.clientHeight || 0,
        rootScrollHeight: root.scrollHeight,
        rootOffsetHeight: root.offsetHeight,
        rootClientHeight: root.clientHeight
      }));
      lastHeight = height;
      lastBasis = heightBasis;
    };
    window.__artifactLockScroll__ = lockScroll;
    // A preloaded controller's reports are ignored until it is promoted.
    window.__artifactHeight__ = () => postHeight(true);
    lockScroll();
    window.addEventListener('load', () => {
      lockScroll();
$loadProbes
    });
    window.addEventListener('resize', () => {
      fitReadouts(document);
      lockScroll();
      postHeight();
    });
    if (typeof ResizeObserver !== 'undefined') {
      const observer = new ResizeObserver(() => {
        lockScroll();
        postHeight();
      });
      window.addEventListener('DOMContentLoaded', () => {
        if (document.body) observer.observe(document.body);
        if (document.documentElement) observer.observe(document.documentElement);
        lockScroll();
        postHeight();
      });
    } else {
      window.addEventListener('DOMContentLoaded', () => {
        lockScroll();
        postHeight();
      });
    }
''';
}

String _motionPreferenceScript(bool reduce) =>
    "document.documentElement.dataset.artifactReducedMotion = '$reduce';";

String _buildArtifactPreviewHeadInjection({
  required String source,
  required Iterable<String> photoUrls,
  required bool lockScroll,
  required bool reduceMotion,
  required Map<String, String> hostCssVariables,
}) {
  final hostStyles = buildArtifactPreviewHostStyles(hostCssVariables);
  return '''
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
${_artifactResourcePolicy(photoUrls)}
<base target="_self">
<script>
  (function() {
${ArtifactIcons.scriptForSource(source)}
$_artifactReadoutScript
${_motionPreferenceScript(reduceMotion)}
$artifactMotionScript
$artifactControlScript
$artifactLabelLayoutScript
    // Capture initialization failures before authored scripts run. Preserve
    // only a category and location for diagnostics, never the source/message.
    const recordIssue = (kind, line, column) => {
      if (window.__artifactScriptIssue__) return;
      window.__artifactScriptIssue__ = {kind, line, column};
      window.ArtifactRenderState?.postMessage(JSON.stringify({
        event: 'script_issue', kind, line, column
      }));
    };
    // WKWebView can mask inline errors as a null error at 0:0. Use the
    // engine to parse only the active classic script, never run it again.
    const compileBody = Function;
    window.addEventListener('error', event => {
      if (event instanceof ErrorEvent) {
        const script = document.currentScript;
        if (event.isTrusted && !event.error && !event.lineno &&
            script instanceof HTMLScriptElement && !script.hasAttribute('src')) {
          try {
            compileBody(script.textContent);
          } catch (error) {
            if (error instanceof SyntaxError) {
              // JavaScriptCore counts two Function wrapper lines before the body.
              recordIssue('syntax', Math.max(0, (error.line || 0) - 2), error.column || 0);
              return;
            }
          }
        }
        recordIssue(event.error instanceof SyntaxError ? 'syntax' : 'runtime',
          event.lineno, event.colno);
      }
    });
    window.addEventListener('unhandledrejection', () => recordIssue('promise', 0, 0));
    // A missing external photo should not displace the surrounding text.
    document.addEventListener('error', event => {
      const image = event.target;
      if (image instanceof HTMLImageElement && image.hasAttribute('data-photo-id')) {
        image.hidden = true;
      }
    }, true);
    window.addEventListener('DOMContentLoaded', () => {
      fitReadouts(document);
      labelLayout.watch(document.getElementById('artifact-root') || document.body, true);
      document.querySelectorAll('.viz output.viz-readout').forEach(output => {
        let pending = false;
        new MutationObserver(() => {
          if (pending) return;
          pending = true;
          requestAnimationFrame(() => {
            pending = false;
            if (output.isConnected) fitReadout(output);
          });
        }).observe(output, {
          childList: true, characterData: true, subtree: true
        });
      });
    });
    // WebView can coalesce the last move before pointerup. Only reconcile a
    // horizontal touch released beyond a thumb center. Keep native stepping,
    // taps, intermediate values, keyboard input and cancellations untouched.
    const finishRange = (drag, event) => {
      const {input, x, y} = drag;
      if (event.pointerType !== 'touch' || !input.isConnected || input.disabled ||
          Math.abs(event.clientX - x) <= Math.max(8, Math.abs(event.clientY - y))) return;
      const box = input.getBoundingClientRect();
      if (box.width <= box.height) return;
      const radius = ${ArtifactHostStyleBuilder.rangeThumbSize} / 2;
      const left = event.clientX <= box.left + radius;
      if (!left && event.clientX < box.right - radius) return;
      const towardMin = left !== (getComputedStyle(input).direction === 'rtl');
      const previous = input.value;
      input.value = towardMin ? input.min || '0' : input.max || '100';
      if (input.value !== previous) {
        input.dispatchEvent(new Event('input', {bubbles: true}));
      }
    };
    // Android drops :active during native tracking. Paint only at gesture
    // boundaries. No move listener competes with the timeline for scrolling.
    const drags = new Map();
    const release = event => {
      const drag = drags.get(event.pointerId);
      if (!drag) return;
      drags.delete(event.pointerId);
      drag.input.removeAttribute('data-artifact-drag');
      if (event.type === 'pointerup') finishRange(drag, event);
    };
    const passive = {capture: true, passive: true};
    document.addEventListener('pointerdown', event => {
      const input = event.target;
      if (!event.isPrimary || !input.matches('${ArtifactHostStyleBuilder.rangeSelector}:enabled')) return;
      drags.set(event.pointerId, {input, x: event.clientX, y: event.clientY});
      input.setAttribute('data-artifact-drag', '');
    }, passive);
    for (const type of ['pointerup', 'pointercancel', 'lostpointercapture']) {
      document.addEventListener(type, release, passive);
    }
    window.addEventListener('blur', () => {
      drags.forEach(({input}) => input.removeAttribute('data-artifact-drag'));
      drags.clear();
    });
${_artifactViewportScript(lockScroll: lockScroll, isRuntimePreview: false)}
  })();
</script>
$hostStyles
${ArtifactIcons.style}
${ArtifactHostStyleBuilder.controlPaint}
''';
}

String buildArtifactPreviewHostStyles(Map<String, String> hostCssVariables) {
  return const ArtifactHostStyleBuilder().buildStyleBlock(hostCssVariables);
}

/// Minimal native preview surface for inline artifacts.
class ArtifactPreviewSurface extends StatefulWidget {
  const ArtifactPreviewSurface({
    super.key,
    required this.artifactId,
    required this.source,
    required this.sourcePath,
    this.isRuntimePreview = false,
    this.lastProgressAt,
    this.loadingAnimationEnabled = true,
    this.authoringProgress,
    this.photoUrls = const {},
    this.waitForInteractiveContent = false,
    this.enableInternalScroll = false,
    this.sessionRecorder,
    this.leaseCoordinator,
    this.turnId,
    this.providerCallId,
  });

  final String artifactId;
  final String? source;
  final String sourcePath;
  final bool isRuntimePreview;

  /// Last generated content received by the owning tool call.
  final DateTime? lastProgressAt;

  /// Leaf-only progress updates preserve the platform view widget.
  final ValueListenable<DateTime>? authoringProgress;

  /// The visible timeline or floating host owns generation motion exclusively.
  final bool loadingAnimationEnabled;

  /// Approved candidate references from successful tools in this turn.
  final Map<String, String> photoUrls;

  /// Reserve space for HTML and defer expensive mounts during list gestures.
  final bool waitForInteractiveContent;
  final bool enableInternalScroll;
  final ArtifactRenderSessionRecorder? sessionRecorder;

  /// Budget manager for live WebViews; defaults to the process-wide
  /// [ArtifactWebViewLeaseCoordinator.instance].
  final ArtifactWebViewLeaseCoordinator? leaseCoordinator;

  final String? turnId;
  final String? providerCallId;

  @override
  State<ArtifactPreviewSurface> createState() => _ArtifactPreviewSurfaceState();
}

class _ArtifactPreviewSurfaceState extends State<ArtifactPreviewSurface>
    implements ArtifactWebViewLeaseClient {
  final GlobalKey _previewViewportKey = GlobalKey(
    debugLabel: 'artifactPreviewViewport',
  );
  final Expando<String> _controllerDebugIds = Expando<String>(
    'artifactPreviewControllerId',
  );
  final Expando<String> _controllerDebugOrigins = Expando<String>(
    'artifactPreviewControllerOrigin',
  );
  final Expando<String> _controllerDebugSourcePaths = Expando<String>(
    'artifactPreviewControllerSourcePath',
  );

  WebViewController? _controller;
  WebViewController? _pendingFinalController;
  String? _errorText;
  double _previewHeight = _defaultArtifactPreviewHeight;

  // Fixed-rate streaming update state.
  Timer? _streamingUpdateTimer;
  bool _isStreamingUpdateInFlight = false;
  String? _pendingSource;
  String? _pendingFinalSource;
  String? _lastRenderedSource;
  String? _lastThemeSignature;
  bool _isControllerReady = false;
  // An inert preview must be promoted even if its last source happens to be
  // byte-for-byte identical to the final document (e.g. after reattachment).
  bool _isPreviewDocument = false;
  Completer<void>? _controllerReadyCompleter;
  // Incremented whenever the active controller (or its document) is replaced;
  // in-flight applies compare generations after each await and abandon
  // silently when superseded.
  int _controllerGeneration = 0;
  final Set<String> _injectedRuntimeIcons = <String>{};
  int _runtimeApplyRetryCount = 0;
  bool _hasRebuiltControllerForApplyFailure = false;
  bool _runtimeApplyUnavailable = false;
  Timer? _takeoverFallbackTimer;
  ValueNotifier<bool>? _waitingForScroll;

  // Height update debouncing
  Timer? _heightDebounceTimer;
  int _heightRenderProbeGeneration = 0;
  bool _isWaitingForHeightRenderCatchUp = false;
  late final ArtifactRenderSessionRecorder _sessionRecorder;
  late final StreamingVisibilityReporter _streamingVisibilityReporter;
  late final String _flowId;
  late final String _sessionId;
  bool _hasFinishedSession = false;
  bool _hasRenderedVisibleContent = false;
  late bool _canRevealFirstContent;
  bool _revealingFirstContent = false;
  int _lastObservedSourceLength = 0;
  int _controllerOrdinal = 0;

  // WebView lease state.
  ArtifactWebViewLeaseHandle? _leaseHandle;
  bool _isResidentLease = false;
  bool _pendingThemeReload = false;
  bool _holdsStreamingPin = false;
  bool _holdsTakeoverPin = false;
  ArtifactWebViewLeaseState _lastAppliedLeaseState =
      ArtifactWebViewLeaseState.released;
  ArtifactLeaseVisibilitySample _lastLeaseSample =
      const ArtifactLeaseVisibilitySample.detached();

  bool get _leaseAllowsWebView =>
      _leaseHandle == null ||
      _leaseHandle!.state == ArtifactWebViewLeaseState.mounted;

  @override
  void initState() {
    super.initState();
    _canRevealFirstContent = widget.isRuntimePreview &&
        widget.waitForInteractiveContent &&
        !widget.enableInternalScroll;
    _lastRenderedSource = null;
    _sessionRecorder =
        widget.sessionRecorder ?? ArtifactRenderSessionRecorder();
    _streamingVisibilityReporter = const StreamingVisibilityReporter();
    _flowId = _buildFlowId();
    _sessionId = _buildSurfaceSessionId(_flowId);
    _startRenderSession();
    _recordSurfaceLifecycle('initState');
  }

  bool _reduceMotion = false;

  Future<void> _syncMotionPreference(WebViewController? controller) async {
    if (controller == null) return;
    try {
      await controller.runJavaScript(_motionPreferenceScript(_reduceMotion));
    } catch (_) {
      // A detached WebView gets the latest preference on its next load.
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduce = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (_reduceMotion != reduce) {
      _reduceMotion = reduce;
      if (reduce) _revealingFirstContent = false;
      unawaited(_syncMotionPreference(_controller));
      unawaited(_syncMotionPreference(_pendingFinalController));
    }
    // PageStorage seeds a new surface. Reparenting a live platform view
    // must not overwrite a measured height with an old or missing snapshot.
    if (_lastThemeSignature == null) _restorePreviewStateFromPageStorage();
    _syncLeaseRegistration();
    final nextSignature = _currentThemeSignature();
    if (_lastThemeSignature == nextSignature) {
      if (_leaseAllowsWebView) {
        _controller ??= _createController();
      }
      return;
    }
    final didThemeChange = _lastThemeSignature != null;
    _lastThemeSignature = nextSignature;
    if (_leaseAllowsWebView) {
      _controller ??= _createController();
    }
    final source = widget.source;
    if (didThemeChange &&
        shouldReloadArtifactHostDocumentForThemeChange(source: source)) {
      if (_leaseAllowsWebView) {
        _reloadHostDocumentForThemeChange(source!);
      } else {
        // Reloading every kept-alive off-screen surface on a theme switch
        // would recreate all their documents at once; defer until regrant.
        _pendingThemeReload = true;
      }
    }
  }

  void _syncLeaseRegistration() {
    final scrollable =
        widget.enableInternalScroll ? null : Scrollable.maybeOf(context);
    _isResidentLease = widget.enableInternalScroll || scrollable == null;
    if (_leaseHandle == null) {
      final coordinator =
          widget.leaseCoordinator ?? ArtifactWebViewLeaseCoordinator.instance;
      coordinator.observationSink ??= _defaultLeaseObservationSink;
      _leaseHandle = coordinator.register(this);
      _lastAppliedLeaseState = _leaseHandle!.state;
    }
    _leaseHandle!.attachScrollPosition(
      _isResidentLease ? null : scrollable?.position,
    );
  }

  @override
  void didUpdateWidget(covariant ArtifactPreviewSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    _recordSurfaceLifecycle(
      'didUpdateWidget',
      data: <String, dynamic>{
        'oldArtifactId': oldWidget.artifactId,
        'newArtifactId': widget.artifactId,
        'oldSourcePath': oldWidget.sourcePath,
        'newSourcePath': widget.sourcePath,
        'oldSourceLength': oldWidget.source?.length ?? 0,
        'newSourceLength': widget.source?.length ?? 0,
        'oldIsRuntimePreview': oldWidget.isRuntimePreview,
        'newIsRuntimePreview': widget.isRuntimePreview,
      },
    );

    if (widget.isRuntimePreview &&
        oldWidget.isRuntimePreview &&
        !mapEquals(widget.photoUrls, oldWidget.photoUrls)) {
      _restartRuntimePreviewHostDocument(widget.source);
      return;
    }
    if (oldWidget.source != widget.source ||
        oldWidget.isRuntimePreview != widget.isRuntimePreview) {
      if (!widget.isRuntimePreview || widget.enableInternalScroll) {
        _isWaitingForHeightRenderCatchUp = false;
      }
      final oldLength = oldWidget.source?.length ?? 0;
      final newLength = widget.source?.length ?? 0;
      Logger.temp(
        _artifactPreviewLogTag,
        'source changed, scheduling update',
        reason: 'diagnose streaming performance',
        data: {
          'sourcePath': widget.sourcePath,
          'oldLength': oldLength,
          'newLength': newLength,
          'delta': newLength - oldLength,
        },
      );
      _recordSourceProgress(widget.source);
      // Each new source gets a fresh retry budget.
      _runtimeApplyRetryCount = 0;

      final source = widget.source;
      if (shouldRebuildArtifactHostForRuntimeRestart(
        isRuntimePreview: widget.isRuntimePreview,
        previousWasRuntimePreview: oldWidget.isRuntimePreview,
      )) {
        _restartRuntimePreviewHostDocument(source);
        return;
      }
      if (source == null || source.trim().isEmpty) {
        _pendingSource = source;
        _ensureStreamingUpdateLoop();
      } else if (widget.isRuntimePreview) {
        if (_runtimeApplyUnavailable) return;
        // The first paintable HTML should not pay the update throttle.
        // Creation still defers to the scroll-idle listener during a drag.
        if (widget.waitForInteractiveContent &&
            _controller == null &&
            _leaseAllowsWebView) {
          _pendingSource = null;
          _controller = _createController();
          _stopStreamingUpdateLoopIfIdle();
          return;
        }
        _pendingSource = source;
        _ensureStreamingUpdateLoop();
      } else {
        _pendingSource = null;
        _streamingUpdateTimer?.cancel();
        _streamingUpdateTimer = null;
        _releaseStreamingPin();
        if (_runtimeApplyUnavailable) {
          // The final document must not inherit an unresponsive preview host.
          _invalidateDocument();
          _abandonControllerReadyWaiters();
          _controller = null;
          _lastRenderedSource = null;
        }
        _runtimeApplyUnavailable = false;
        _errorText = null;
        _loadFinalSource(source);
      }
    }
  }

  void _restartRuntimePreviewHostDocument(String? source) {
    _streamingUpdateTimer?.cancel();
    _streamingUpdateTimer = null;
    _takeoverFallbackTimer?.cancel();
    _takeoverFallbackTimer = null;
    _releaseTakeoverPin();
    _pendingSource = null;
    _pendingFinalController = null;
    _pendingFinalSource = null;
    _lastRenderedSource = null;
    _invalidateDocument();
    _abandonControllerReadyWaiters();
    _isControllerReady = false;
    _controllerReadyCompleter = null;
    _hasRebuiltControllerForApplyFailure = false;
    _runtimeApplyUnavailable = false;
    _errorText = null;
    _hasRenderedVisibleContent = false;
    _revealingFirstContent = false;
    _isWaitingForHeightRenderCatchUp = false;
    _recordSurfaceLifecycle(
      'runtime_restart_host_rebuild',
      data: <String, dynamic>{
        'sourceLength': source?.length ?? 0,
      },
    );
    if (mounted) {
      setState(() {
        _controller = _createController();
      });
    }
  }

  void _ensureStreamingUpdateLoop() {
    if (!_holdsStreamingPin && _leaseHandle != null) {
      // Active streaming must not lose its live webview to the budget.
      _holdsStreamingPin = true;
      _leaseHandle!.acquirePin();
    }
    _streamingUpdateTimer ??= Timer.periodic(_streamingDebounceDelay, (_) {
      _drainPendingSource();
    });
  }

  void _stopStreamingUpdateLoopIfIdle() {
    if (_pendingSource != null || _isStreamingUpdateInFlight) {
      return;
    }
    _streamingUpdateTimer?.cancel();
    _streamingUpdateTimer = null;
    _releaseStreamingPin();
  }

  Future<void> _drainPendingSource() async {
    if (!mounted || _isStreamingUpdateInFlight || _runtimeApplyUnavailable) {
      return;
    }
    if (!_leaseAllowsWebView) {
      // Keep the newest pending source for the regrant; ticking while the
      // webview is unmounted only burns cycles.
      _streamingUpdateTimer?.cancel();
      _streamingUpdateTimer = null;
      return;
    }
    final newSource = _pendingSource;
    if (newSource == null) {
      _stopStreamingUpdateLoopIfIdle();
      return;
    }
    if (_deferHtmlWorkUntilIdle()) {
      _streamingUpdateTimer?.cancel();
      _streamingUpdateTimer = null;
      return;
    }
    _pendingSource = null;

    if (newSource == _lastRenderedSource) {
      Logger.temp(
        _artifactPreviewLogTag,
        'skipped: source unchanged from last render',
        reason: 'diagnose streaming performance',
        data: {'sourcePath': widget.sourcePath},
      );
      _stopStreamingUpdateLoopIfIdle();
      return;
    }

    Logger.temp(
      _artifactPreviewLogTag,
      'executing scheduled update',
      reason: 'diagnose streaming performance',
      data: {
        'sourcePath': widget.sourcePath,
        'sourceLength': newSource.length,
        'lastRenderedLength': _lastRenderedSource?.length ?? 0,
      },
    );

    _isStreamingUpdateInFlight = true;
    try {
      if (_controller != null && newSource.isNotEmpty) {
        await _updateControllerContent(newSource);
      } else if (mounted) {
        setState(() {
          _errorText = null;
          _controller = _createController();
        });
      }
    } finally {
      _isStreamingUpdateInFlight = false;
      if (_pendingSource == null) {
        _stopStreamingUpdateLoopIfIdle();
      }
    }
  }

  Future<void> _updateControllerContent(String source) async {
    final controller = _controller;
    if (controller == null) return;
    await _applySourceToController(controller, source);
  }

  void _reloadHostDocumentForThemeChange(String source) {
    _streamingUpdateTimer?.cancel();
    _streamingUpdateTimer = null;
    _takeoverFallbackTimer?.cancel();
    _takeoverFallbackTimer = null;
    _releaseTakeoverPin();
    _releaseStreamingPin();
    _pendingSource = null;
    _pendingFinalController = null;
    _pendingFinalSource = null;
    _lastRenderedSource = null;
    // Release any apply awaiting the old document before swapping controllers
    // so the streaming loop's in-flight flag cannot get stuck.
    _invalidateDocument();
    _abandonControllerReadyWaiters();
    _isControllerReady = false;
    _controllerReadyCompleter = null;
    _runtimeApplyRetryCount = 0;
    _hasRebuiltControllerForApplyFailure = false;
    _runtimeApplyUnavailable = false;
    _errorText = null;
    _isWaitingForHeightRenderCatchUp = false;
    _controller = _createController();
    if (mounted) {
      setState(() {});
    }
  }

  void _loadFinalSource(String source) {
    if (!_leaseAllowsWebView) {
      // Deferred: `_handleLeaseMountGranted` re-runs the takeover on regrant.
      return;
    }
    if (_deferHtmlWorkUntilIdle()) return;
    // Script-only content may finish before its first preview ever mounted.
    if (_controller == null && widget.waitForInteractiveContent) {
      _controller = _createController();
      return;
    }
    if (!shouldPrepareFinalArtifactTakeover(
      source: source,
      lastRenderedSource: _lastRenderedSource,
      pendingFinalSource: _pendingFinalSource,
      hasPendingFinalController: _pendingFinalController != null,
      isRuntimePreview: widget.isRuntimePreview,
      previousWasRuntimePreview: _isPreviewDocument,
    )) {
      return;
    }
    final active = _controller;
    if (active != null && _inlineAndroidHtml && _isPreviewDocument) {
      // Android can starve an invisible preloaded WebView while the user is
      // scrolling. Navigate the mounted view once, at its established width.
      _beginControllerDocumentLoad();
      _isPreviewDocument = false;
      _pendingFinalSource = source;
      _lastRenderedSource = source;
      _sessionRecorder.recordFinalControllerPrepared(
        sessionId: _sessionId,
        sourceLength: source.length,
        timestamp: DateTime.now(),
      );
      unawaited(_loadFinalDocument(active, source));
      return;
    }
    final controller = _createFinalController(source);
    if (controller == null) {
      return;
    }
    _sessionRecorder.recordFinalControllerPrepared(
      sessionId: _sessionId,
      sourceLength: source.length,
      timestamp: DateTime.now(),
    );
    setState(() {
      _errorText = null;
      _pendingFinalSource = source;
      _pendingFinalController = controller;
    });
    if (!_holdsTakeoverPin && _leaseHandle != null) {
      // Both controllers must stay mounted until the takeover resolves; the
      // fallback timer bounds the pin's lifetime.
      _holdsTakeoverPin = true;
      _leaseHandle!.acquirePin();
    }
    _takeoverFallbackTimer?.cancel();
    _takeoverFallbackTimer = Timer(
      artifactTakeoverFallbackDelay,
      _handleTakeoverFallback,
    );
  }

  /// Bounded recovery for a pending final controller that never promoted
  /// (onPageFinished lost, source mismatch, controller replaced): drop the
  /// hidden controller and load the final document on the active one.
  void _handleTakeoverFallback() {
    _takeoverFallbackTimer = null;
    _releaseTakeoverPin();
    if (!mounted || _pendingFinalController == null) {
      return;
    }
    final source = widget.source;
    _recordSurfaceLifecycle(
      'takeover_fallback',
      data: <String, dynamic>{
        'pendingFinalSourceLength': _pendingFinalSource?.length ?? 0,
        'currentSourceLength': source?.length ?? 0,
      },
    );
    if (widget.isRuntimePreview || source == null || source.trim().isEmpty) {
      setState(() {
        _pendingFinalController = null;
        _pendingFinalSource = null;
      });
      return;
    }
    final activeController = _controller;
    if (activeController == null) {
      _lastRenderedSource = null;
      setState(() {
        _pendingFinalController = null;
        _pendingFinalSource = null;
        _controller = _createController();
      });
      return;
    }
    _beginControllerDocumentLoad();
    _isPreviewDocument = false;
    activeController.loadHtmlString(
      buildFinalArtifactPreviewDocument(
        source,
        reduceMotion: _reduceMotion,
        lockScroll: !widget.enableInternalScroll,
        hostCssVariables: _resolveHostCssVariables(),
      ),
    );
    _lastRenderedSource = source;
    setState(() {
      _pendingFinalController = null;
      _pendingFinalSource = null;
    });
  }

  void _promotePendingFinalController(
    WebViewController controller,
    String source,
  ) {
    if (!mounted ||
        widget.isRuntimePreview ||
        widget.source != source ||
        _pendingFinalController != controller) {
      return;
    }
    _sessionRecorder.recordFinalTakeover(
      sessionId: _sessionId,
      sourceLength: source.length,
      timestamp: DateTime.now(),
    );
    _takeoverFallbackTimer?.cancel();
    _takeoverFallbackTimer = null;
    _releaseTakeoverPin();
    // Abandon applies still targeting the superseded runtime controller.
    _invalidateDocument();
    setState(() {
      _controller = controller;
      _isPreviewDocument = false;
      _pendingFinalController = null;
      _pendingFinalSource = null;
      _lastRenderedSource = source;
      _markControllerReady();
    });
    _markVisibleContentReady();
    // A preloaded page can finish measuring before it becomes the active
    // controller. Its early height messages were intentionally ignored.
    unawaited(controller.runJavaScript('window.__artifactHeight__?.()'));
  }

  Future<void> _applySourceToController(
    WebViewController controller,
    String source,
  ) async {
    final generation = _controllerGeneration;
    try {
      _sessionRecorder.recordRuntimeApplyStarted(
        sessionId: _sessionId,
        sourceLength: source.length,
        timestamp: DateTime.now(),
      );
      Logger.temp(
        _artifactPreviewLogTag,
        'using runtime apply path',
        reason: 'diagnose streaming performance',
        data: {
          'sourcePath': widget.sourcePath,
          'sourceLength': source.length,
          'hasRenderedSource': _lastRenderedSource != null,
        },
      );

      await _awaitControllerReady();
      if (!mounted || generation != _controllerGeneration) {
        _recordRuntimeApplyAbandoned(generation, source);
        return;
      }
      final iconPatch =
          ArtifactIcons.deltaAddScriptForSource(source, _injectedRuntimeIcons);
      final encodedPayload = base64Encode(utf8.encode(source));
      final payloadJson = jsonEncode(encodedPayload);
      final updateScript = '''
        (function() {
          try {
            ${iconPatch ?? ''}
            if (window.__applyArtifactPayload__) {
              return window.__applyArtifactPayload__($payloadJson);
            }
            return 'no-apply-function';
          } catch (e) {
            return 'error:' + e.message;
          }
        })();
      ''';

      final result = await controller
          .runJavaScriptReturningResult(updateScript)
          .timeout(artifactRuntimeApplyTimeout);
      if (!mounted || generation != _controllerGeneration) {
        _recordRuntimeApplyAbandoned(generation, source);
        return;
      }
      final applySucceeded = isArtifactApplyResultSuccess(result);
      if (applySucceeded) {
        _lastRenderedSource = source;
        _runtimeApplyRetryCount = 0;
      } else {
        _handleRuntimeApplyFailure(source: source, result: result.toString());
      }
      _sessionRecorder.recordRuntimeApplyCompleted(
        sessionId: _sessionId,
        sourceLength: source.length,
        result: result.toString(),
        timestamp: DateTime.now(),
      );
      if (applySucceeded &&
          widget.enableInternalScroll &&
          source.trim().isNotEmpty) {
        _markVisibleContentReady();
      }
      Logger.temp(
        _artifactPreviewLogTag,
        'runtime apply completed',
        reason: 'diagnose streaming performance',
        data: {
          'sourcePath': widget.sourcePath,
          'result': result.toString(),
        },
      );
    } catch (error) {
      if (!mounted || generation != _controllerGeneration) {
        _recordRuntimeApplyAbandoned(generation, source);
        return;
      }
      if (error is TimeoutException) {
        _recoverTimedOutRuntimeApply();
        return;
      }
      Logger.temp(
        _artifactPreviewLogTag,
        'runtime apply exception',
        level: LogLevel.error,
        reason: 'diagnose streaming performance',
        data: {
          'sourcePath': widget.sourcePath,
          'error': error.toString(),
        },
      );
      setState(() {
        _errorText = '$error';
      });
    }
  }

  void _recoverTimedOutRuntimeApply() {
    _recordSurfaceLifecycle('runtime_apply_timeout');
    _invalidateDocument();
    _abandonControllerReadyWaiters();
    _pendingSource = null;
    if (!_hasRebuiltControllerForApplyFailure) {
      _hasRebuiltControllerForApplyFailure = true;
      _lastRenderedSource = null;
      setState(() {
        _errorText = null;
        // The current widget owns the newest source, not the timed-out call.
        _controller = _createController();
      });
      return;
    }
    _streamingUpdateTimer?.cancel();
    _streamingUpdateTimer = null;
    _releaseStreamingPin();
    _runtimeApplyUnavailable = true;
    setState(() => _errorText = '预览暂时无法响应，生成仍可继续。完成后可重新打开。');
  }

  void _recordRuntimeApplyAbandoned(int staleGeneration, String source) {
    _recordSurfaceLifecycle(
      'runtime_apply_abandoned',
      data: <String, dynamic>{
        'staleGeneration': staleGeneration,
        'currentGeneration': _controllerGeneration,
        'abandonedSourceLength': source.length,
      },
    );
  }

  /// A failed apply must not be book-kept as rendered, otherwise the same
  /// source is skipped as "unchanged" forever. Retries go through the regular
  /// streaming loop; a broken host document gets one full controller rebuild.
  void _handleRuntimeApplyFailure({
    required String source,
    required String result,
  }) {
    _runtimeApplyRetryCount += 1;
    final isHostDocumentBroken =
        result.contains('no-root') || result.contains('no-apply-function');
    _recordSurfaceLifecycle(
      'runtime_apply_failed',
      data: <String, dynamic>{
        'result': result,
        'retryCount': _runtimeApplyRetryCount,
        'hostDocumentBroken': isHostDocumentBroken,
      },
    );
    if (_runtimeApplyRetryCount <= _maxRuntimeApplyRetries) {
      _pendingSource ??= source;
      _ensureStreamingUpdateLoop();
      return;
    }
    _runtimeApplyRetryCount = 0;
    if (isHostDocumentBroken &&
        !_hasRebuiltControllerForApplyFailure &&
        mounted) {
      _hasRebuiltControllerForApplyFailure = true;
      _recordSurfaceLifecycle('runtime_apply_controller_rebuild');
      _lastRenderedSource = null;
      setState(() {
        _controller = _createController();
      });
      return;
    }
    _recordSurfaceLifecycle(
      'runtime_apply_gave_up',
      data: <String, dynamic>{'result': result},
    );
  }

  @override
  void dispose() {
    _stopWaitingForScroll();
    _streamingUpdateTimer?.cancel();
    _heightDebounceTimer?.cancel();
    _takeoverFallbackTimer?.cancel();
    _invalidateDocument();
    _abandonControllerReadyWaiters();
    _leaseHandle?.unregister();
    _leaseHandle = null;
    _isWaitingForHeightRenderCatchUp = false;
    _recordSurfaceLifecycle(
      'dispose',
      data: <String, dynamic>{
        'hasRenderedVisibleContent': _hasRenderedVisibleContent,
      },
    );
    _finishRenderSession();
    super.dispose();
  }

  bool get _inlineAndroidHtml =>
      !kIsWeb &&
      defaultTargetPlatform == TargetPlatform.android &&
      !widget.enableInternalScroll &&
      widget.waitForInteractiveContent;

  WebViewController? _createController() {
    final source = widget.source;
    if (kIsWeb || source == null || source.trim().isEmpty) {
      return null;
    }
    if (_deferHtmlWorkUntilIdle()) return null;

    try {
      // A replacement controller has no painted document yet. Keep the
      // measured row height, but wait for this controller's own ready event.
      _hasRenderedVisibleContent = false;
      _revealingFirstContent = false;
      _beginControllerDocumentLoad();
      late final WebViewController controller;
      controller = WebViewController(
        onPermissionRequest: (request) => unawaited(request.deny()),
      )
        ..setJavaScriptMode(JavaScriptMode.unrestricted)
        ..enableZoom(widget.enableInternalScroll)
        ..setNavigationDelegate(
          NavigationDelegate(
            onNavigationRequest: (request) {
              if (request.url == 'about:blank') {
                return NavigationDecision.navigate;
              }
              return NavigationDecision.prevent;
            },
            onPageFinished: (_) {
              // A superseded controller (theme reload, apply-failure rebuild)
              // must not complete the ready gate of its replacement.
              if (!identical(controller, _controller) || _isControllerReady) {
                return;
              }
              _markControllerReady();
              if (!_isPreviewDocument &&
                  !widget.isRuntimePreview &&
                  widget.source != null &&
                  widget.source!.trim().isNotEmpty) {
                if (_pendingFinalController == null &&
                    _pendingFinalSource == widget.source) {
                  _sessionRecorder.recordFinalTakeover(
                    sessionId: _sessionId,
                    sourceLength: widget.source!.length,
                    timestamp: DateTime.now(),
                  );
                  setState(() => _pendingFinalSource = null);
                }
                _markVisibleContentReady();
              }
            },
            onWebResourceError: (error) {
              if (!identical(controller, _controller)) {
                return;
              }
              _handleWebResourceError(error);
            },
          ),
        );
      _registerControllerDebugMetadata(
        controller,
        origin: widget.isRuntimePreview ? 'runtime_host' : 'initial_final',
        sourcePath: widget.sourcePath,
      );
      _configureInlineController(controller);
      _isPreviewDocument = widget.isRuntimePreview;
      if (_isPreviewDocument) {
        final bootstrap = _inlineAndroidHtml;
        if (bootstrap) {
          _injectedRuntimeIcons.addAll(
            ArtifactIcons.extractReferencedIcons(source).canonical,
          );
        }
        controller.loadHtmlString(buildArtifactPreviewDocument(
          lockScroll: !widget.enableInternalScroll,
          initialMarkup: bootstrap ? source : null,
          photoUrls: widget.photoUrls,
          hostCssVariables: _resolveHostCssVariables(),
        ));
        if (bootstrap) {
          _lastRenderedSource = source;
        } else {
          unawaited(_applySourceToController(controller, source));
        }
      } else {
        _lastRenderedSource = source;
        unawaited(_loadFinalDocument(controller, source));
      }
      return controller;
    } catch (error) {
      _errorText = '$error';
      return null;
    }
  }

  // Android can run inline scripts before the platform view has a width.
  // A later resize repaints a canvas but cannot recover initial coordinates
  // computed from zero. Wait only for a new scripted view, never on a drag.
  Future<void> _loadFinalDocument(
    WebViewController controller,
    String source,
  ) async {
    bool current() =>
        mounted &&
        widget.source == source &&
        (identical(controller, _controller) ||
            identical(controller, _pendingFinalController));
    if (defaultTargetPlatform == TargetPlatform.android &&
        RegExp(r'<script\b', caseSensitive: false).hasMatch(source)) {
      await WidgetsBinding.instance.endOfFrame;
      if (!current()) return;
      // The blank document can lag the Flutter layout by a few frames.
      // Bound the wait for WebViews that have no DOM until navigation.
      for (var i = 0; i < 5; ++i) {
        try {
          final width = await controller
              .runJavaScriptReturningResult('window.innerWidth')
              .timeout(const Duration(milliseconds: 150));
          if (width != 0) break;
        } catch (_) {
          break;
        }
        await WidgetsBinding.instance.endOfFrame;
        if (!current()) return;
      }
      if (!current()) return;
    }
    await controller.loadHtmlString(buildFinalArtifactPreviewDocument(
      source,
      reduceMotion: _reduceMotion,
      lockScroll: !widget.enableInternalScroll,
      hostCssVariables: _resolveHostCssVariables(),
    ));
  }

  bool _deferHtmlWorkUntilIdle() {
    if (!widget.waitForInteractiveContent) return false;
    final scrolling = Scrollable.maybeOf(context)?.position.isScrollingNotifier;
    _stopWaitingForScroll();
    if (scrolling == null || !scrolling.value) return false;
    _waitingForScroll = scrolling;
    scrolling.addListener(_onScrollIdle);
    return true;
  }

  void _stopWaitingForScroll() {
    _waitingForScroll?.removeListener(_onScrollIdle);
    _waitingForScroll = null;
  }

  void _onScrollIdle() {
    if (_waitingForScroll?.value != false) return;
    _stopWaitingForScroll();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_leaseAllowsWebView || _deferHtmlWorkUntilIdle()) return;
      final source = widget.source;
      if (source == null || source.isEmpty) return;
      if (_controller == null) {
        _pendingSource = null;
        setState(() => _controller = _createController());
        _stopStreamingUpdateLoopIfIdle();
      } else if (widget.isRuntimePreview) {
        unawaited(_drainPendingSource());
      } else {
        _loadFinalSource(source);
      }
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  WebViewController? _createFinalController(String source) {
    if (kIsWeb || source.trim().isEmpty) {
      return null;
    }

    try {
      late final WebViewController controller;
      controller = WebViewController(
        onPermissionRequest: (request) => unawaited(request.deny()),
      )
        ..setJavaScriptMode(JavaScriptMode.unrestricted)
        ..enableZoom(widget.enableInternalScroll)
        ..setNavigationDelegate(
          NavigationDelegate(
            onNavigationRequest: (request) {
              if (request.url == 'about:blank') {
                return NavigationDecision.navigate;
              }
              return NavigationDecision.prevent;
            },
            onPageFinished: (_) {
              _promotePendingFinalController(controller, source);
            },
            onWebResourceError: (error) {
              if (!identical(controller, _pendingFinalController) &&
                  !identical(controller, _controller)) {
                return;
              }
              _handleWebResourceError(error);
            },
          ),
        );
      _registerControllerDebugMetadata(
        controller,
        origin: 'final_preload',
        sourcePath: widget.sourcePath,
      );
      _configureInlineController(controller);
      unawaited(_loadFinalDocument(controller, source));
      return controller;
    } catch (error) {
      _errorText = '$error';
      return null;
    }
  }

  // --- ArtifactWebViewLeaseClient ---

  @override
  String get debugLabel => '${widget.artifactId}:${widget.sourcePath}';

  @override
  bool get isResident => _isResidentLease;

  @override
  bool get allowsMountGrantNow {
    if (!mounted) {
      return false;
    }
    try {
      // A cache registration can request a grant during a slow drag, below
      // Flutter's velocity threshold. The lease retries on scroll end.
      if (Scrollable.maybeOf(context)?.position.isScrollingNotifier.value ==
          true) {
        return false;
      }
      return !Scrollable.recommendDeferredLoadingForContext(context);
    } catch (_) {
      return true;
    }
  }

  @override
  ArtifactLeaseVisibilitySample sampleVisibility() {
    if (!mounted) {
      return const ArtifactLeaseVisibilitySample.detached();
    }
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      // Mid-frame pass (a sibling registering during build): probing the
      // render tree is not allowed here, reuse the last settled sample.
      return _lastLeaseSample;
    }
    final renderObject = context.findRenderObject();
    if (renderObject == null ||
        !renderObject.attached ||
        renderObject is! RenderBox ||
        !renderObject.hasSize) {
      _lastLeaseSample = const ArtifactLeaseVisibilitySample.detached();
      return _lastLeaseSample;
    }
    final scrollPosition = widget.enableInternalScroll
        ? null
        : Scrollable.maybeOf(context)?.position;
    final viewport = RenderAbstractViewport.maybeOf(renderObject);
    if (scrollPosition == null ||
        viewport == null ||
        !scrollPosition.hasPixels ||
        !scrollPosition.hasViewportDimension) {
      _lastLeaseSample =
          const ArtifactLeaseVisibilitySample.attached(distanceToViewportPx: 0);
      return _lastLeaseSample;
    }
    final leadingOffset = viewport.measuredLeadingOffset(renderObject);
    if (leadingOffset == null) {
      _lastLeaseSample = const ArtifactLeaseVisibilitySample.detached();
      return _lastLeaseSample;
    }
    final trailingOffset = leadingOffset + renderObject.size.height;
    final visibleStart = scrollPosition.pixels;
    final visibleEnd = visibleStart + scrollPosition.viewportDimension;
    double distance = 0;
    if (trailingOffset < visibleStart) {
      distance = visibleStart - trailingOffset;
    } else if (leadingOffset > visibleEnd) {
      distance = leadingOffset - visibleEnd;
    }
    _lastLeaseSample = ArtifactLeaseVisibilitySample.attached(
      distanceToViewportPx: distance,
    );
    return _lastLeaseSample;
  }

  @override
  void onLeaseStateChanged(ArtifactWebViewLeaseState state) {
    _recordSurfaceLifecycle(
      'lease_state_changed',
      data: <String, dynamic>{'leaseState': state.name},
    );
    if (!mounted) {
      return;
    }
    // The coordinator may emit this synchronously while a sibling surface is
    // registering inside its own build; rebuilding now is forbidden.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      _applyLeaseState(_leaseHandle?.state ?? state);
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  void _applyLeaseState(ArtifactWebViewLeaseState state) {
    final previous = _lastAppliedLeaseState;
    _lastAppliedLeaseState = state;
    setState(() {});
    switch (state) {
      case ArtifactWebViewLeaseState.mounted:
        _handleLeaseMountGranted(
          wasControllerOnly:
              previous == ArtifactWebViewLeaseState.controllerOnly,
        );
        break;
      case ArtifactWebViewLeaseState.controllerOnly:
        // The build branch unmounts the WebViewWidget; the controller and its
        // loaded document stay alive for a cheap re-attach.
        break;
      case ArtifactWebViewLeaseState.released:
        _releaseControllerResources();
        break;
    }
  }

  void _handleLeaseMountGranted({required bool wasControllerOnly}) {
    final source = widget.source;
    if (_pendingThemeReload) {
      _pendingThemeReload = false;
      if (shouldReloadArtifactHostDocumentForThemeChange(source: source)) {
        // The retained document still carries the old theme CSS.
        _reloadHostDocumentForThemeChange(source!);
        return;
      }
    }
    final controller = _controller;
    if (controller == null) {
      if (source != null && source.trim().isNotEmpty) {
        setState(() {
          _controller = _createController();
        });
      }
    } else {
      if (wasControllerOnly) {
        _scheduleLeaseReattachProbe(controller);
      }
      if (!widget.isRuntimePreview &&
          source != null &&
          source.trim().isNotEmpty &&
          (_isPreviewDocument || _lastRenderedSource != source) &&
          _pendingFinalController == null) {
        // A final source arrived while the webview was unmounted.
        _loadFinalSource(source);
      }
    }
    if (_pendingSource != null) {
      _ensureStreamingUpdateLoop();
    }
  }

  /// Released tier: drop the controller and every piece of bookkeeping that
  /// would make a later regrant skip work (`_lastRenderedSource` in
  /// particular — keeping it would skip the source as "unchanged" → blank).
  /// `_previewHeight` survives so the placeholder keeps the row's extent.
  void _releaseControllerResources() {
    if (_controller == null && _pendingFinalController == null) {
      return;
    }
    _streamingUpdateTimer?.cancel();
    _streamingUpdateTimer = null;
    _takeoverFallbackTimer?.cancel();
    _takeoverFallbackTimer = null;
    _releaseTakeoverPin();
    _invalidateDocument();
    _abandonControllerReadyWaiters();
    _isControllerReady = false;
    _controllerReadyCompleter = null;
    _lastRenderedSource = null;
    _pendingFinalController = null;
    _pendingFinalSource = null;
    _controller = null;
    _runtimeApplyRetryCount = 0;
    _hasRebuiltControllerForApplyFailure = false;
    _runtimeApplyUnavailable = false;
    _isWaitingForHeightRenderCatchUp = false;
    _recordSurfaceLifecycle('lease_released_cleanup');
  }

  /// iOS may terminate the content process of a WKWebView that sat detached;
  /// verify the document still responds after re-attach, reload otherwise.
  void _scheduleLeaseReattachProbe(WebViewController controller) {
    Future<void>.delayed(artifactLeaseReattachProbeDelay, () async {
      if (!mounted ||
          !identical(controller, _controller) ||
          !_leaseAllowsWebView) {
        return;
      }
      var healthy = false;
      String probeResult;
      try {
        final result = await controller
            .runJavaScriptReturningResult(
              "(document.readyState || 'unknown') + ':' + (!!window.__artifactHeight__)",
            )
            .timeout(artifactLeaseReattachProbeTimeout);
        probeResult = result.toString();
        healthy = probeResult.contains(':true');
      } catch (error) {
        probeResult = 'error:$error';
      }
      _recordSurfaceLifecycle(
        'lease_reattach_probe',
        data: <String, dynamic>{
          'result': probeResult,
          'healthy': healthy,
        },
      );
      if (healthy ||
          !mounted ||
          !identical(controller, _controller) ||
          !_leaseAllowsWebView) {
        return;
      }
      _recordSurfaceLifecycle('lease_reattach_reload');
      final source = widget.source;
      _lastRenderedSource = null;
      if (source == null || source.trim().isEmpty) {
        return;
      }
      setState(() {
        _controller = _createController();
      });
    });
  }

  void _releaseStreamingPin() {
    if (_holdsStreamingPin) {
      _holdsStreamingPin = false;
      _leaseHandle?.releasePin();
    }
  }

  void _releaseTakeoverPin() {
    if (_holdsTakeoverPin) {
      _holdsTakeoverPin = false;
      _leaseHandle?.releasePin();
    }
  }

  void _handleWebResourceError(WebResourceError error) {
    if (!mounted) {
      return;
    }
    if (!shouldSurfaceArtifactWebResourceError(
      isForMainFrame: error.isForMainFrame,
    )) {
      _recordSurfaceLifecycle(
        'subresource_error',
        data: <String, dynamic>{
          'errorCode': error.errorCode,
          'errorType': error.errorType?.toString(),
          'description': error.description,
          'url': error.url,
        },
      );
      return;
    }
    setState(() {
      _errorText = error.description;
    });
  }

  void _configureInlineController(WebViewController controller) {
    if (widget.enableInternalScroll) return;
    _addArtifactHeightChannel(controller);
    _addArtifactRenderStateChannel(controller);
    final platform = controller.platform;
    if (platform is AndroidWebViewController) {
      unawaited(_trackInlineTouches(platform.webViewIdentifier));
    }
  }

  Future<void> _trackInlineTouches(int id) async {
    const channel = OptionalMethodChannel('ai_chat/inline_webview');
    try {
      if (await channel.invokeMethod<bool>('trackTouches', id) == true) return;
    } on PlatformException {
      // The engine may be detaching. Leave platform gesture handling intact.
    }
    Logger.temp(
      _artifactPreviewLogTag,
      'inline WebView touch registration unavailable',
      level: LogLevel.warning,
      reason: 'diagnose inline gesture routing',
    );
  }

  void _addArtifactHeightChannel(WebViewController controller) {
    controller.addJavaScriptChannel(
      _artifactHeightChannelName,
      onMessageReceived: (message) {
        final payload = message.message.trim();
        if (!mounted ||
            !identical(controller, _controller) ||
            _pendingFinalController != null) {
          return;
        }
        final parsed = _parseArtifactHeightPayload(payload);
        final measured = resolveArtifactMeasuredHeight(
          reportedHeight: parsed.height,
          artifactRectHeight: parsed.artifactRectHeight,
          bodyScrollHeight: parsed.bodyScrollHeight,
          bodyOffsetHeight: parsed.bodyOffsetHeight,
          rootScrollHeight: parsed.rootScrollHeight,
          rootOffsetHeight: parsed.rootOffsetHeight,
        );
        final value = measured?.height;
        if (value == null || measured == null) {
          Logger.temp(
            _artifactPreviewLogTag,
            'artifact height payload parse failed',
            level: LogLevel.warning,
            reason: 'diagnose inline artifact height sync',
            data: {
              'sourcePath': widget.sourcePath,
              'payload': _truncateForLog(payload),
            },
          );
          return;
        }
        final viewportHeight = _resolveViewportHeight();
        final clampedHeight = clampArtifactPreviewHeight(
          value,
          viewportHeight: viewportHeight,
        );
        final sampleContext = _buildHeightSampleContext(
          controller,
          parsed,
          sampledHeight: value,
          clampedHeight: clampedHeight,
          resolvedHeightBasis: parsed.heightBasis ?? measured.basis.name,
        );
        Logger.temp(
          _artifactPreviewLogTag,
          'artifact height payload received',
          reason: 'diagnose inline artifact height sync',
          data: {
            'sourcePath': widget.sourcePath,
            'reportedHeight': parsed.height,
            'rawHeight': value,
            'clampedHeight': clampedHeight,
            'previousHeight': _previewHeight,
            'viewportHeight': viewportHeight,
            ...sampleContext,
          },
        );

        _sessionRecorder.recordHeightSampled(
          sessionId: _sessionId,
          rawHeight: value,
          clampedHeight: clampedHeight,
          timestamp: DateTime.now(),
          context: sampleContext,
        );
        _heightDebounceTimer?.cancel();
        final nextHeight = resolveNextArtifactPreviewHeight(
          currentAppliedHeight: _previewHeight,
          sampledHeight: clampedHeight,
          isRuntimePreview: widget.isRuntimePreview,
        );
        // Returning to the current height cancels a pending change without
        // starting a no-op timer that could fire after document takeover.
        if ((nextHeight - _previewHeight).abs() < 0.5) return;
        if (shouldApplyArtifactHeightImmediately(
          currentAppliedHeight: _previewHeight,
          nextResolvedHeight: nextHeight,
          isRuntimePreview: widget.isRuntimePreview,
        )) {
          _applyResolvedArtifactHeight(nextHeight);
          return;
        }
        _heightDebounceTimer = Timer(_heightUpdateDebounceDelay, () {
          _applyResolvedArtifactHeight(nextHeight);
        });
      },
    );
  }

  void _applyResolvedArtifactHeight(double nextHeight) {
    if (!mounted || (nextHeight - _previewHeight).abs() < 0.5) {
      return;
    }
    final shouldStartRenderShield = shouldStartArtifactHeightRenderShield(
      currentAppliedHeight: _previewHeight,
      nextResolvedHeight: nextHeight,
      isRuntimePreview: widget.isRuntimePreview,
      enableInternalScroll: widget.enableInternalScroll,
    );
    setState(() {
      _previewHeight = nextHeight;
      if (shouldStartRenderShield) {
        _isWaitingForHeightRenderCatchUp = true;
      }
    });
    _persistPreviewStateToPageStorage(
      previewHeight: nextHeight,
      isPreviewTruncated: false,
    );
    _sessionRecorder.recordHeightApplied(
      sessionId: _sessionId,
      appliedHeight: nextHeight,
      isPreviewTruncated: false,
      timestamp: DateTime.now(),
    );
    if (shouldStartRenderShield) {
      _recordSurfaceLifecycle(
        'height_render_shield_started',
        data: <String, dynamic>{'configuredHeight': nextHeight},
      );
    }
    Logger.temp(
      _artifactPreviewLogTag,
      'artifact height applied',
      reason: 'diagnose inline artifact height sync',
      data: {
        'sourcePath': widget.sourcePath,
        'appliedHeight': nextHeight,
        'isPreviewTruncated': false,
        'startedRenderShield': shouldStartRenderShield,
      },
    );
    _scheduleHeightRenderProbe(configuredHeight: nextHeight);
  }

  void _scheduleHeightRenderProbe({
    required double configuredHeight,
    int frameIndex = 1,
    int? generation,
  }) {
    final probeGeneration = generation ?? ++_heightRenderProbeGeneration;
    if (!kDebugMode && widget.sessionRecorder == null) {
      if (!_isWaitingForHeightRenderCatchUp) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || probeGeneration != _heightRenderProbeGeneration) {
          return;
        }
        if (_isWaitingForHeightRenderCatchUp) {
          setState(() {
            _isWaitingForHeightRenderCatchUp = false;
          });
        }
      });
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || probeGeneration != _heightRenderProbeGeneration) {
        return;
      }
      final sample = _resolveHostViewportProbeSample();
      final renderHeight = sample.renderHeight;
      final renderGapPx =
          renderHeight == null ? null : configuredHeight - renderHeight;
      _recordSurfaceLifecycle(
        'height_apply_render_probe',
        data: <String, dynamic>{
          'probeGeneration': probeGeneration,
          'frameIndex': frameIndex,
          'configuredHeight': configuredHeight,
          'renderHeight': renderHeight,
          'renderGapPx': renderGapPx,
          'probeStatus': sample.status.wireName,
        },
      );
      final remainingFrames = _artifactHeightRenderProbeMaxFrames - frameIndex;
      final shouldContinue = shouldContinueArtifactHeightRenderProbe(
        configuredHeight: configuredHeight,
        renderHeight: renderHeight,
        remainingFrames: remainingFrames,
      );
      if (!shouldContinue &&
          _isWaitingForHeightRenderCatchUp &&
          probeGeneration == _heightRenderProbeGeneration) {
        _recordSurfaceLifecycle(
          'height_render_shield_ended',
          data: <String, dynamic>{
            'probeGeneration': probeGeneration,
            'frameIndex': frameIndex,
            'configuredHeight': configuredHeight,
            'renderHeight': renderHeight,
          },
        );
        setState(() {
          _isWaitingForHeightRenderCatchUp = false;
        });
      }
      if (!shouldContinue) {
        return;
      }
      WidgetsBinding.instance.scheduleFrame();
      _scheduleHeightRenderProbe(
        configuredHeight: configuredHeight,
        frameIndex: frameIndex + 1,
        generation: probeGeneration,
      );
    });
  }

  void _addArtifactRenderStateChannel(WebViewController controller) {
    controller.addJavaScriptChannel(
      _artifactRenderStateChannelName,
      onMessageReceived: (message) {
        if (!mounted) {
          return;
        }
        if (!identical(controller, _controller) &&
            !identical(controller, _pendingFinalController)) {
          return;
        }
        final payload = _parseArtifactRenderStatePayload(message.message);
        if (payload == null) {
          return;
        }
        if (payload.event == 'script_issue') {
          _recordSurfaceLifecycle(payload.event, data: payload.diagnostic);
          return;
        }
        if (payload.event == 'dom_commit' &&
            widget.isRuntimePreview &&
            identical(controller, _controller)) {
          _markVisibleContentReady();
          _sessionRecorder.recordDomCommit(
            sessionId: _sessionId,
            sourceLength: payload.sourceLength ?? _lastObservedSourceLength,
            artifactRectHeight: payload.artifactRectHeight,
            timestamp: DateTime.now(),
          );
        }
      },
    );
  }

  Future<void> _awaitControllerReady() async {
    if (_isControllerReady) {
      return;
    }
    final completer = _controllerReadyCompleter;
    if (completer == null) {
      return;
    }
    // The timeout keeps `_drainPendingSource`'s in-flight flag from getting
    // stuck forever when onPageFinished never arrives; callers re-check the
    // controller generation after this await.
    await completer.future.timeout(
      artifactControllerReadyTimeout,
      onTimeout: () {},
    );
  }

  /// Releases anything awaiting the current ready completer. Callers that
  /// resume will see a bumped generation and abandon their work.
  void _abandonControllerReadyWaiters() {
    final completer = _controllerReadyCompleter;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
  }

  // A delayed measurement belongs to the document that produced it.
  void _invalidateDocument() {
    _controllerGeneration += 1;
    _heightDebounceTimer?.cancel();
    _heightDebounceTimer = null;
  }

  void _beginControllerDocumentLoad() {
    _invalidateDocument();
    _abandonControllerReadyWaiters();
    _injectedRuntimeIcons.clear();
    _isControllerReady = false;
    _controllerReadyCompleter = Completer<void>();
  }

  void _markControllerReady() {
    _isControllerReady = true;
    final completer = _controllerReadyCompleter;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
  }

  void _markVisibleContentReady() {
    if (!mounted || _hasRenderedVisibleContent) {
      return;
    }
    final reveal = _takeFirstContentReveal();
    setState(() {
      _hasRenderedVisibleContent = true;
      _revealingFirstContent = reveal;
    });
    _reportStreamingVisibility();
  }

  bool _takeFirstContentReveal() {
    if (!_canRevealFirstContent) return false;
    _canRevealFirstContent = false;
    // A live preview can be mounted again when the reader returns to its
    // conversation. Tie the entrance to the same call as its measured height.
    final storage = PageStorage.maybeOf(context);
    final key = ('artifact_preview_revealed', _previewStorageId);
    if (storage?.readState(context, identifier: key) == true) return false;
    storage?.writeState(context, true, identifier: key);
    return !_reduceMotion;
  }

  void _reportStreamingVisibility() {
    final turnId = widget.turnId?.trim();
    if (turnId == null || turnId.isEmpty) {
      return;
    }
    try {
      final container = ProviderScope.containerOf(context, listen: false);
      final recorder = container.read(selectedStreamingTraceNotifierProvider);
      _streamingVisibilityReporter.recordArtifactPreviewFirstVisible(
        recorder: recorder,
        turnId: turnId,
        artifactId: widget.artifactId,
        sourcePath: widget.sourcePath,
        isRuntimePreview: widget.isRuntimePreview,
        sourceLength: widget.source?.length ?? _lastObservedSourceLength,
        timestamp: DateTime.now(),
      );
    } catch (_) {
      // Provider scope is optional in focused widget tests and debug surfaces.
    }
  }

  @override
  Widget build(BuildContext context) {
    final source = widget.source;
    if (_errorText != null) {
      return _buildInfoMessage(context, 'Preview unavailable\n$_errorText');
    }
    if (source == null || source.trim().isEmpty) {
      if (widget.isRuntimePreview) {
        return _buildPreviewShell(context, isRunning: true);
      }
      return _buildInfoMessage(
        context,
        'Preview unavailable\n${widget.sourcePath}',
      );
    }
    assert(
      _controller == null || !identical(_controller, _pendingFinalController),
      'The same WebViewController must never be mounted twice.',
    );
    if (!_leaseAllowsWebView) {
      // Lease revoked: same height and chrome as the live preview so the
      // timeline layout does not shift while the webview is unmounted.
      return ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: _buildPreviewShell(
          context,
          isRunning: false,
          shellKey: artifactPreviewLeasePlaceholderKey,
        ),
      );
    }
    if (_controller == null) {
      return _buildPreviewShell(context, isRunning: true);
    }

    final showWaitingShell = !_hasRenderedVisibleContent;
    final pending = _pendingFinalController;
    // Keep the actual platform view mounted behind the initial shell. Waiting
    // for its first commit before mounting gives the DOM a desktop-sized
    // viewport, whose first measurement can pin the preview too tall.
    final viewport = Stack(
      fit: StackFit.expand,
      children: [
        _webViewLayer(_controller!, hidden: false),
        if (pending != null) _webViewLayer(pending, hidden: true),
        if (showWaitingShell)
          _buildPreviewShell(context, isRunning: true)
        // Never sweep or cover an already visible drawing on growth. The
        // header continues to show generation status until takeover.
        else if (_isWaitingForHeightRenderCatchUp)
          const AbsorbPointer(key: Key(_artifactPreviewResizeShieldKey)),
        if (_revealingFirstContent) _buildFirstContentReveal(context),
      ],
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: SizedBox(
        key: _previewViewportKey,
        width: double.infinity,
        height: widget.enableInternalScroll ? null : _previewHeight,
        child: viewport,
      ),
    );
  }

  Widget _buildFirstContentReveal(BuildContext context) {
    final spec =
        Theme.of(context).extension<AppThemeSpec>() ?? AppThemeSpec.light();
    // Keep the WebView's native layer and hit testing independent of the
    // fading cover. The waiting animation and its status are already gone.
    return IgnorePointer(
      child: TweenAnimationBuilder<double>(
        key: const Key('artifact-preview-first-content-reveal'),
        tween: Tween(begin: 1, end: 0),
        duration: spec.core.motion.quick,
        curve: spec.core.motion.easeOut,
        onEnd: () => setState(() => _revealingFirstContent = false),
        builder: (_, opacity, __) =>
            ColoredBox(color: spec.chatBackground.withValues(alpha: opacity)),
      ),
    );
  }

  // Identical structure and identity in preload and active slots let Flutter
  // promote the rendered platform view without tearing it down and rebuilding.
  Widget _webViewLayer(WebViewController controller, {required bool hidden}) {
    // Use the same device threshold as the ancestor drawer gesture. With the
    // generic fallback slop the drawer can win before the slider sees a move.
    final settings = MediaQuery.gestureSettingsOf(context);
    final holdDelay =
        Theme.of(context).extension<AppThemeSpec>()?.core.motion.standard;
    final gestures = <Factory<OneSequenceGestureRecognizer>>{
      if (!widget.enableInternalScroll) ...[
        Factory<HorizontalDragGestureRecognizer>(
          () => HorizontalDragGestureRecognizer()..gestureSettings = settings,
        ),
        // Forward a hold while the finger is still down. Vertical drags
        // continue to belong to the chat.
        Factory<LongPressGestureRecognizer>(
          () => LongPressGestureRecognizer(duration: holdDelay)
            ..gestureSettings = settings,
        ),
      ],
    };
    // A growing inline document can exceed the screen many times over.
    // Resizing a texture stretches its previous frame and moving it during
    // a drag can repaint the entire document. Keep the native view in the
    // Android hierarchy for its entire inline lifetime, including takeover.
    final view = !widget.enableInternalScroll &&
            defaultTargetPlatform == TargetPlatform.android
        ? WebViewWidget.fromPlatformCreationParams(
            params: AndroidWebViewWidgetCreationParams(
              controller: controller.platform,
              gestureRecognizers: gestures,
              displayWithHybridComposition: true,
            ),
          )
        : WebViewWidget(controller: controller, gestureRecognizers: gestures);
    return IgnorePointer(
      key: ObjectKey(controller),
      ignoring: hidden ||
          !_hasRenderedVisibleContent ||
          widget.isRuntimePreview ||
          _isPreviewDocument ||
          _pendingFinalSource != null,
      child: Opacity(
        opacity: hidden ? 0 : 1,
        child: RepaintBoundary(child: view),
      ),
    );
  }

  double _resolveViewportHeight() {
    final mediaQuery = MediaQuery.maybeOf(context);
    final viewportHeight = mediaQuery?.size.height;
    if (viewportHeight == null ||
        !viewportHeight.isFinite ||
        viewportHeight <= 0) {
      return _defaultArtifactPreviewHeight;
    }
    return viewportHeight;
  }

  // A streaming placeholder and the saved document share a call. Separate
  // calls can share the same temporary artifact ID while streaming.
  String get _previewStorageId {
    final call = widget.providerCallId?.trim();
    if (call == null || call.isEmpty) return widget.artifactId;
    return 'call:${widget.turnId ?? ''}:$call';
  }

  void _restorePreviewStateFromPageStorage() {
    final snapshot = readArtifactPreviewPageStorageSnapshot(
      context: context,
      artifactId: _previewStorageId,
    );
    final resolved = resolveArtifactPreviewVisualState(
      cachedSnapshot: snapshot,
      defaultPreviewHeight: widget.waitForInteractiveContent
          ? ArtifactPageLoading.initialHeight
          : _defaultArtifactPreviewHeight,
    );
    if (_previewHeight == resolved.previewHeight) {
      return;
    }
    _previewHeight = resolved.previewHeight;
  }

  void _persistPreviewStateToPageStorage({
    required double previewHeight,
    required bool isPreviewTruncated,
  }) {
    writeArtifactPreviewPageStorageSnapshot(
      context: context,
      artifactId: _previewStorageId,
      snapshot: ArtifactPreviewPageStorageSnapshot(
        previewHeight: previewHeight,
        isPreviewTruncated: isPreviewTruncated,
      ),
    );
  }

  Map<String, String> _resolveHostCssVariables() {
    final spec = Theme.of(context).extension<AppThemeSpec>();
    if (spec == null) {
      return const <String, String>{};
    }
    return ArtifactThemeTokenMapper.fromSpec(spec);
  }

  String _currentThemeSignature() {
    final variables = _resolveHostCssVariables();
    final entries = variables.entries.toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    return entries.map((entry) => '${entry.key}=${entry.value}').join(';');
  }

  Widget _buildSweepOverlay(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context)) {
      return Center(
        child: Text(
          widget.isRuntimePreview ? '正在生成内容' : '正在打开内容',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      );
    }
    final spec = Theme.of(context).extension<AppThemeSpec>();
    final shellSurface = spec?.structuredSurface ??
        Theme.of(context).colorScheme.surfaceContainerHighest;
    final radius = spec?.core.radius.md ?? 10;
    return RunningSweepSurface(
      isRunning: true,
      showBorder: false,
      sweepOpacity: kRunningCardSweepOpacity,
      duration: kRunningCardSweepDuration,
      sweepAngle: kRunningCardSweepAngle,
      travelDirection: AxisDirection.right,
      borderRadius: BorderRadius.circular(radius),
      activeSweepFraction: 1.0,
      usePreciseChildExtent: true,
      widthFactor: kRunningCardSweepWidthFactor,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: shellSurface.withValues(alpha: 0.08),
        ),
        child: const SizedBox.expand(),
      ),
    );
  }

  Widget _buildInfoMessage(BuildContext context, String text) {
    final theme = Theme.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
      child: Text(
        text,
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
          height: 1.45,
        ),
      ),
    );
  }

  Widget _buildPreviewShell(
    BuildContext context, {
    required bool isRunning,
    Key? shellKey,
  }) {
    if (isRunning && widget.waitForInteractiveContent) {
      return TickerMode(
        enabled: widget.loadingAnimationEnabled,
        child: widget.authoringProgress == null
            ? ArtifactPageLoading(
                height: _previewHeight,
                generating: widget.isRuntimePreview,
                lastProgressAt: widget.lastProgressAt)
            : ValueListenableBuilder<DateTime>(
                valueListenable: widget.authoringProgress!,
                builder: (_, progress, __) => ArtifactPageLoading(
                    height: _previewHeight,
                    generating: widget.isRuntimePreview,
                    lastProgressAt: progress)),
      );
    }
    final theme = Theme.of(context);
    final spec = theme.extension<AppThemeSpec>();
    final shellSurface = Color.lerp(
      spec?.structuredSurface ?? theme.colorScheme.surfaceContainerHigh,
      spec?.toolOutcomeSurface ?? theme.colorScheme.surfaceContainerHighest,
      0.28,
    )!
        .withValues(alpha: 0.97);
    final borderColor = spec?.divider ?? theme.colorScheme.outlineVariant;
    return Container(
      key: shellKey ?? const Key(_artifactPreviewSweepShellKey),
      width: double.infinity,
      height: _previewHeight,
      decoration: BoxDecoration(
        color: shellSurface,
        border: Border.all(
          color: borderColor.withValues(alpha: 0.9),
        ),
        borderRadius: BorderRadius.circular(10),
      ),
      child: isRunning ? _buildSweepOverlay(context) : const SizedBox.shrink(),
    );
  }

  String _buildFlowId() {
    final turnId = widget.turnId?.trim();
    final providerCallId = widget.providerCallId?.trim();
    final turnToken = (turnId == null || turnId.isEmpty) ? 'artifact' : turnId;
    final providerToken = (providerCallId == null || providerCallId.isEmpty)
        ? widget.artifactId
        : providerCallId;
    return '$turnToken:${widget.artifactId}:$providerToken';
  }

  String _buildSurfaceSessionId(String flowId) {
    final uniqueSuffix = DateTime.now().microsecondsSinceEpoch.toString();
    return '$flowId:$uniqueSuffix:${shortHash(this)}';
  }

  void _startRenderSession() {
    _sessionRecorder.startSession(
      sessionId: _sessionId,
      flowId: _flowId,
      turnId: widget.turnId?.trim().isNotEmpty == true
          ? widget.turnId!.trim()
          : widget.artifactId,
      artifactId: widget.artifactId,
      providerCallId: widget.providerCallId?.trim(),
      sourcePath: widget.sourcePath,
      phase: widget.isRuntimePreview
          ? ArtifactRenderPhase.runtime
          : ArtifactRenderPhase.finalTakeover,
      isRuntimePreview: widget.isRuntimePreview,
      timestamp: DateTime.now(),
    );
    _recordSourceProgress(widget.source);
  }

  void _recordSurfaceLifecycle(
    String event, {
    Map<String, dynamic> data = const <String, dynamic>{},
  }) {
    _sessionRecorder.recordSurfaceLifecycle(
      sessionId: _sessionId,
      event: event,
      timestamp: DateTime.now(),
      data: <String, dynamic>{
        'flowId': _flowId,
        'artifactId': widget.artifactId,
        'providerCallId': widget.providerCallId?.trim(),
        'sourcePath': widget.sourcePath,
        'isRuntimePreview': widget.isRuntimePreview,
        'sourceLength': widget.source?.length ?? 0,
        'hasRenderedVisibleContent': _hasRenderedVisibleContent,
        ...data,
      },
    );
  }

  void _recordSourceProgress(String? source) {
    final length = source?.length ?? 0;
    if (length <= _lastObservedSourceLength) {
      return;
    }
    final delta = length - _lastObservedSourceLength;
    _lastObservedSourceLength = length;
    _sessionRecorder.recordSourceProgressed(
      sessionId: _sessionId,
      sourceLength: length,
      deltaLength: delta,
      timestamp: DateTime.now(),
    );
  }

  void _finishRenderSession() {
    if (_hasFinishedSession) {
      return;
    }
    _hasFinishedSession = true;
    try {
      _sessionRecorder.finishSession(
        sessionId: _sessionId,
        timestamp: DateTime.now(),
      );
    } catch (_) {
      // Session may remain unused in some test-only empty-source paths.
    }
  }

  void _registerControllerDebugMetadata(
    WebViewController controller, {
    required String origin,
    required String sourcePath,
  }) {
    _controllerOrdinal += 1;
    _controllerDebugIds[controller] = 'wv_${_controllerOrdinal}_$origin';
    _controllerDebugOrigins[controller] = origin;
    _controllerDebugSourcePaths[controller] = sourcePath;
  }

  String? _controllerDebugIdOf(WebViewController? controller) {
    if (controller == null) {
      return null;
    }
    return _controllerDebugIds[controller];
  }

  String? _controllerDebugOriginOf(WebViewController? controller) {
    if (controller == null) {
      return null;
    }
    return _controllerDebugOrigins[controller];
  }

  String? _controllerDebugSourcePathOf(WebViewController? controller) {
    if (controller == null) {
      return null;
    }
    return _controllerDebugSourcePaths[controller];
  }

  String _resolveControllerRole(WebViewController controller) {
    if (identical(controller, _controller)) {
      return 'active';
    }
    if (identical(controller, _pendingFinalController)) {
      return 'pendingFinal';
    }
    return 'detached';
  }

  Map<String, dynamic> _buildHeightSampleContext(
    WebViewController controller,
    _ArtifactHeightPayload payload, {
    required double sampledHeight,
    required double clampedHeight,
    required String resolvedHeightBasis,
  }) {
    final previousAppliedHeight = _previewHeight;
    final controllerSourcePath = _controllerDebugSourcePathOf(controller);
    final pendingFinalController = _pendingFinalController;
    final hostViewportProbe = _resolveHostViewportProbeSample();
    final hostViewportMetrics = resolveArtifactHostViewportMetrics(
      configuredPreviewHeight: _previewHeight,
      hostRenderHeight: hostViewportProbe.renderHeight,
      measuredHeight: sampledHeight,
      clampedHeight: clampedHeight,
    );
    return <String, dynamic>{
      'heightBasis': resolvedHeightBasis,
      'artifactRectHeight': payload.artifactRectHeight,
      'artifactOffsetHeight': payload.artifactOffsetHeight,
      'artifactScrollHeight': payload.artifactScrollHeight,
      'artifactClientHeight': payload.artifactClientHeight,
      'bodyScrollHeight': payload.bodyScrollHeight,
      'bodyOffsetHeight': payload.bodyOffsetHeight,
      'bodyClientHeight': payload.bodyClientHeight,
      'rootScrollHeight': payload.rootScrollHeight,
      'rootOffsetHeight': payload.rootOffsetHeight,
      'rootClientHeight': payload.rootClientHeight,
      'controllerId': _controllerDebugIdOf(controller),
      'controllerRole': _resolveControllerRole(controller),
      'controllerOrigin': _controllerDebugOriginOf(controller),
      'controllerSourcePath': controllerSourcePath,
      'activeControllerId': _controllerDebugIdOf(_controller),
      'activeControllerOrigin': _controllerDebugOriginOf(_controller),
      'activeControllerSourcePath': _controllerDebugSourcePathOf(_controller),
      'pendingFinalControllerId': _controllerDebugIdOf(pendingFinalController),
      'pendingFinalControllerOrigin': _controllerDebugOriginOf(
        pendingFinalController,
      ),
      'pendingFinalSourcePath': _controllerDebugSourcePathOf(
        pendingFinalController,
      ),
      'widgetSourcePath': widget.sourcePath,
      'previousAppliedHeight': previousAppliedHeight,
      'sampleDeltaFromPreviousAppliedPx': sampledHeight - previousAppliedHeight,
      'sampledFromPendingFinalController': identical(
        controller,
        pendingFinalController,
      ),
      'hasPendingFinalController': pendingFinalController != null,
      'hostViewportProbeStatus': hostViewportProbe.status.wireName,
      'hostViewportConfiguredHeight':
          hostViewportMetrics?.configuredPreviewHeight,
      'hostViewportRenderHeight': hostViewportMetrics?.renderHeight,
      'hostViewportOvershootPx': hostViewportMetrics?.overshootPx,
      'hostViewportGapFromMeasuredHeightPx':
          hostViewportMetrics?.gapFromMeasuredHeightPx,
      'hostViewportGapFromClampedHeightPx':
          hostViewportMetrics?.gapFromClampedHeightPx,
      'controllerSourcePathMismatch': controllerSourcePath != null &&
          controllerSourcePath != widget.sourcePath,
      'rootScrollOutlierPx': _resolveRootScrollOutlierPx(payload),
      'artifactRectStretchPx': _resolveArtifactRectStretchPx(payload),
    };
  }

  ArtifactHostViewportProbeSample _resolveHostViewportProbeSample() {
    final context = _previewViewportKey.currentContext;
    final renderObject = context?.findRenderObject();
    final renderBox = renderObject is RenderBox ? renderObject : null;
    final rawHeight =
        renderBox != null && renderBox.hasSize ? renderBox.size.height : null;
    final status = resolveArtifactHostViewportProbeStatus(
      hasContext: context != null,
      hasRenderObject: renderObject != null,
      isRenderBox: renderBox != null,
      hasSize: renderBox?.hasSize ?? false,
      renderHeight: rawHeight,
    );
    return ArtifactHostViewportProbeSample(
      status: status,
      renderHeight: status == ArtifactHostViewportProbeStatus.ok
          ? _normalizePositiveHeight(rawHeight)
          : null,
    );
  }
}

class _ArtifactHeightPayload {
  final double? height;
  final String? heightBasis;
  final double? artifactRectHeight;
  final double? artifactOffsetHeight;
  final double? artifactScrollHeight;
  final double? artifactClientHeight;
  final double? bodyScrollHeight;
  final double? bodyOffsetHeight;
  final double? bodyClientHeight;
  final double? rootScrollHeight;
  final double? rootOffsetHeight;
  final double? rootClientHeight;

  const _ArtifactHeightPayload({
    required this.height,
    this.heightBasis,
    this.artifactRectHeight,
    this.artifactOffsetHeight,
    this.artifactScrollHeight,
    this.artifactClientHeight,
    this.bodyScrollHeight,
    this.bodyOffsetHeight,
    this.bodyClientHeight,
    this.rootScrollHeight,
    this.rootOffsetHeight,
    this.rootClientHeight,
  });
}

_ArtifactHeightPayload _parseArtifactHeightPayload(String rawPayload) {
  final directValue = double.tryParse(rawPayload);
  if (directValue != null) {
    return _ArtifactHeightPayload(height: directValue);
  }

  try {
    final decoded = jsonDecode(rawPayload);
    if (decoded is! Map<String, dynamic>) {
      return const _ArtifactHeightPayload(height: null);
    }
    return _ArtifactHeightPayload(
      height: _toDouble(decoded['height']),
      heightBasis: decoded['heightBasis']?.toString(),
      artifactRectHeight: _toDouble(decoded['artifactRectHeight']),
      artifactOffsetHeight: _toDouble(decoded['artifactOffsetHeight']),
      artifactScrollHeight: _toDouble(decoded['artifactScrollHeight']),
      artifactClientHeight: _toDouble(decoded['artifactClientHeight']),
      bodyScrollHeight: _toDouble(decoded['bodyScrollHeight']),
      bodyOffsetHeight: _toDouble(decoded['bodyOffsetHeight']),
      bodyClientHeight: _toDouble(decoded['bodyClientHeight']),
      rootScrollHeight: _toDouble(decoded['rootScrollHeight']),
      rootOffsetHeight: _toDouble(decoded['rootOffsetHeight']),
      rootClientHeight: _toDouble(decoded['rootClientHeight']),
    );
  } catch (_) {
    return const _ArtifactHeightPayload(height: null);
  }
}

double? _toDouble(Object? value) {
  if (value is num) {
    return value.toDouble();
  }
  if (value is String) {
    return double.tryParse(value);
  }
  return null;
}

double _resolveRootScrollOutlierPx(_ArtifactHeightPayload payload) {
  final rootScrollHeight = payload.rootScrollHeight;
  if (rootScrollHeight == null || !rootScrollHeight.isFinite) {
    return 0;
  }
  final baselines = <double?>[
    payload.artifactRectHeight,
    payload.artifactOffsetHeight,
    payload.artifactScrollHeight,
    payload.artifactClientHeight,
    payload.bodyScrollHeight,
    payload.bodyOffsetHeight,
    payload.bodyClientHeight,
    payload.rootOffsetHeight,
    payload.rootClientHeight,
  ].whereType<double>().where((value) => value.isFinite && value > 0);
  var maxBaseline = 0.0;
  for (final baseline in baselines) {
    if (baseline > maxBaseline) {
      maxBaseline = baseline;
    }
  }
  final outlier = rootScrollHeight - maxBaseline;
  return outlier > 0 ? outlier : 0;
}

double _resolveArtifactRectStretchPx(_ArtifactHeightPayload payload) {
  final artifactRectHeight = payload.artifactRectHeight;
  if (artifactRectHeight == null || !artifactRectHeight.isFinite) {
    return 0;
  }
  final intrinsicHeights = <double?>[
    payload.artifactOffsetHeight,
    payload.artifactScrollHeight,
    payload.artifactClientHeight,
  ].whereType<double>().where((value) => value.isFinite && value > 0);
  var maxIntrinsicHeight = 0.0;
  for (final intrinsicHeight in intrinsicHeights) {
    if (intrinsicHeight > maxIntrinsicHeight) {
      maxIntrinsicHeight = intrinsicHeight;
    }
  }
  final stretch = artifactRectHeight - maxIntrinsicHeight;
  return stretch > 0 ? stretch : 0;
}

String _truncateForLog(String text, {int maxLength = 240}) {
  if (text.length <= maxLength) {
    return text;
  }
  return '${text.substring(0, maxLength)}...';
}

_ArtifactRenderStatePayload? _parseArtifactRenderStatePayload(
    String rawPayload) {
  try {
    final decoded = jsonDecode(rawPayload);
    if (decoded is! Map<String, dynamic>) {
      return null;
    }
    final event = decoded['event'];
    if (event is! String || event.trim().isEmpty) {
      return null;
    }
    // The bridge is visible to authored scripts. Never log arbitrary fields.
    if (event == 'script_issue') {
      final kind = decoded['kind'];
      if (!const {'syntax', 'runtime', 'promise'}.contains(kind)) return null;
      return _ArtifactRenderStatePayload(event: event, diagnostic: {
        'kind': kind,
        for (final key in ['line', 'column'])
          if (decoded[key] is int) key: decoded[key],
      });
    }
    return _ArtifactRenderStatePayload(
      event: event,
      sourceLength: decoded['sourceLength'] is num
          ? (decoded['sourceLength'] as num).toInt()
          : int.tryParse('${decoded['sourceLength']}'),
      artifactRectHeight: _toDouble(decoded['artifactRectHeight']),
    );
  } catch (_) {
    return null;
  }
}

class _ArtifactRenderStatePayload {
  const _ArtifactRenderStatePayload({
    required this.event,
    this.diagnostic = const {},
    this.sourceLength,
    this.artifactRectHeight,
  });

  final String event;
  final Map<String, dynamic> diagnostic;
  final int? sourceLength;
  final double? artifactRectHeight;
}
