import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../models/artifact/application_display.dart';
import '../../models/artifact/application_runtime.dart';
import 'application_document.dart';
import 'capabilities.dart';

typedef ApplicationInspectionDocumentBuilder = String Function({
  required String source,
  required String session,
  required Set<String> modules,
  required Map<String, String> theme,
  required bool reducedMotion,
  ({String runtime, String script})? react,
  String? three,
  required ApplicationDisplayMode displayMode,
  required ({double top, double right, double bottom, double left}) safeArea,
  required bool allowAutomation,
});

/// Input describing a standalone application to mount and inspect headlessly.
class ApplicationHeadlessInspectionRequest {
  const ApplicationHeadlessInspectionRequest({
    required this.sourcePath,
    required this.entrySource,
    this.companionFiles = const <String, String>{},
    required this.runtime,
    this.displayMode = ApplicationDisplayMode.utility,
    this.orientation = ApplicationOrientation.auto,
    this.uses = const <String>[],
    this.actions = const <Map<String, dynamic>>[],
    this.viewport = 'portrait',
    this.compiledScript,
  });

  final String sourcePath;
  final String entrySource;
  final Map<String, String> companionFiles;
  final ApplicationRuntime runtime;
  final ApplicationDisplayMode displayMode;
  final ApplicationOrientation orientation;
  final List<String> uses;
  final List<Map<String, dynamic>> actions;

  /// `'portrait'` or `'landscape'`.
  final String viewport;

  /// Pre-compiled bundle script required when [runtime.usesReact] is true.
  final String? compiledScript;
}

/// Bounded structured outcome returned from headless inspection.
class ApplicationHeadlessInspectionOutcome {
  const ApplicationHeadlessInspectionOutcome({
    required this.success,
    this.reportJson,
    this.runtimeErrors = const <String>[],
    this.errorCode,
    this.errorMessage,
    required this.elapsedMs,
  });

  final bool success;
  final Map<String, dynamic>? reportJson;
  final List<String> runtimeErrors;
  final String? errorCode;
  final String? errorMessage;
  final int elapsedMs;
}

bool _inspecting = false;

/// Runs a standalone application in an isolated, short-lived headless WebView
/// to collect DOM/layout/runtime diagnostics without touching persisted storage
/// or device hardware.
class ApplicationHeadlessInspector {
  ApplicationHeadlessInspector({
    ApplicationInspectionDocumentBuilder? documentBuilder,
    Future<String> Function()? loadReactRuntime,
    Future<String> Function()? loadThreeRuntime,
    Duration deadline = maxDeadline,
  })  : _documentBuilder = documentBuilder ?? _defaultBuildDocument,
        _loadReactRuntime = loadReactRuntime ?? loadApplicationReactRuntime,
        _loadThreeRuntime = loadThreeRuntime ?? loadApplicationThreeRuntime,
        _deadline = deadline > maxDeadline ? maxDeadline : deadline;

  static OverlayState? Function()? _hostOverlayResolver;

  /// Optionally registers the app's root overlay so headless inspection mounts
  /// its temporary WebView at a realistic bounded mobile viewport (`390x844` /
  /// `844x390`) with 0.001 opacity and pointer events ignored.
  static void registerHostOverlay(OverlayState? Function()? resolver) {
    _hostOverlayResolver = resolver;
  }

  /// Optional test-only hook allowing desktop headless suites to back
  /// `inspect_application` with a real headless browser engine.
  @visibleForTesting
  static Future<ApplicationHeadlessInspectionOutcome> Function(
    ApplicationHeadlessInspectionRequest request, {
    bool Function()? isCancelled,
  })? debugTestRunner;
  static const Duration maxDeadline = Duration(seconds: 10);
  static const Duration _readyWaitCap = Duration(milliseconds: 3500);
  static const Duration _bridgeReplyCap = Duration(milliseconds: 2500);
  static const int _maxRuntimeErrors = 20;
  static const int _maxMemoryStorageBytes = 1024 * 1024;
  static const int _maxBridgeEnvelopeChars = 4500000;

  final ApplicationInspectionDocumentBuilder _documentBuilder;
  final Future<String> Function() _loadReactRuntime;
  final Future<String> Function() _loadThreeRuntime;
  final Duration _deadline;

  static bool get _platformSupported =>
      !kIsWeb &&
      const {TargetPlatform.android, TargetPlatform.iOS}
          .contains(defaultTargetPlatform);

  Future<ApplicationHeadlessInspectionOutcome> inspect(
    ApplicationHeadlessInspectionRequest request, {
    bool Function()? isCancelled,
  }) async {
    final override = debugTestRunner;
    if (override != null) {
      return override(request, isCancelled: isCancelled);
    }
    final stopwatch = Stopwatch()..start();

    ApplicationHeadlessInspectionOutcome fail(
      String code,
      String message, {
      List<String> runtimeErrors = const <String>[],
      Map<String, dynamic>? reportJson,
    }) =>
        ApplicationHeadlessInspectionOutcome(
          success: false,
          reportJson: reportJson,
          runtimeErrors: List<String>.unmodifiable(runtimeErrors),
          errorCode: code,
          errorMessage: message,
          elapsedMs: stopwatch.elapsedMilliseconds,
        );

    if (isCancelled?.call() == true) {
      return fail('cancelled', 'Inspection cancelled.');
    }
    if (!_platformSupported) {
      return fail(
        'inspector_unavailable',
        'Headless application inspection requires Android or iOS.',
      );
    }
    if (request.runtime.usesReact &&
        (request.compiledScript == null ||
            request.compiledScript!.trim().isEmpty)) {
      return fail(
        'missing_compiled_build',
        'React application has no compiled bundle available for inspection.',
      );
    }
    if (_inspecting) {
      return fail(
        'inspector_busy',
        'Another application inspection is already running. Try again.',
      );
    }

    _inspecting = true;
    var active = true;
    WebViewController? controller;
    OverlayEntry? offscreenEntry;
    final session = _EphemeralInspectionSession(
      modules: ApplicationCapabilities.declared(request.uses),
      active: () => active && isCancelled?.call() != true,
    );

    try {
      final three =
          request.runtime.usesThree ? await _loadThreeRuntime() : null;
      if (isCancelled?.call() == true) {
        return fail('cancelled', 'Inspection cancelled.');
      }
      ({String runtime, String script})? react;
      if (request.runtime.usesReact) {
        react = (
          runtime: await _loadReactRuntime(),
          script: request.compiledScript!,
        );
      }
      if (isCancelled?.call() == true) {
        return fail('cancelled', 'Inspection cancelled.');
      }

      final safeArea = _safeAreaFor(
        displayMode: request.displayMode,
        viewport: request.viewport,
      );
      final document = _documentBuilder(
        source: request.entrySource,
        session: session.token,
        modules: session.modules,
        theme: _defaultInspectionTheme,
        reducedMotion: true,
        react: react,
        three: three,
        displayMode: request.displayMode,
        safeArea: safeArea,
        allowAutomation: true,
      );

      controller = WebViewController(
        onPermissionRequest: (permissionRequest) =>
            unawaited(permissionRequest.deny()),
      );
      offscreenEntry = _mountOffscreenSurface(controller, request.viewport);

      final outcome = await _runInWebView(
        controller: controller,
        session: session,
        document: document,
        request: request,
        stopwatch: stopwatch,
        active: () => active && isCancelled?.call() != true,
      ).timeout(_deadline);

      return outcome;
    } on TimeoutException {
      return fail(
        'inspect_timeout',
        'Application inspection timed out after ${_deadline.inSeconds} seconds.',
        runtimeErrors: session.runtimeErrors,
        reportJson: session.partialReport(request),
      );
    } on FormatException catch (error) {
      return fail(
        'invalid_application_document',
        ApplicationRuntimeError.sanitizeMessage(error.message),
        runtimeErrors: session.runtimeErrors,
      );
    } catch (_) {
      return fail(
        'inspect_failed',
        'Headless application inspection failed.',
        runtimeErrors: session.runtimeErrors,
      );
    } finally {
      active = false;
      session.dispose();
      if (controller != null) {
        try {
          await _teardownController(
            controller,
            sessionToken: session.token,
            usesThree: request.runtime.usesThree,
          ).timeout(const Duration(milliseconds: 500), onTimeout: () {});
        } catch (_) {
          // Best-effort bounded teardown before releasing the global lock.
        }
      }
      try {
        offscreenEntry?.remove();
      } catch (_) {
        // Overlay may already be unmounted.
      }
      _inspecting = false;
    }
  }

  static OverlayEntry? _mountOffscreenSurface(
    WebViewController controller,
    String viewport,
  ) {
    final overlay = _hostOverlayResolver?.call();
    if (overlay == null || !overlay.mounted) return null;
    final width = viewport == 'landscape' ? 844.0 : 390.0;
    final height = viewport == 'landscape' ? 390.0 : 844.0;
    final entry = OverlayEntry(
      builder: (_) => Positioned(
        left: -10000,
        top: -10000,
        width: width,
        height: height,
        child: IgnorePointer(
          child: ExcludeSemantics(
            child: Opacity(
              opacity: 0.001,
              child: WebViewWidget(controller: controller),
            ),
          ),
        ),
      ),
    );
    try {
      overlay.insert(entry);
      return entry;
    } catch (_) {
      return null;
    }
  }

  Future<ApplicationHeadlessInspectionOutcome> _runInWebView({
    required WebViewController controller,
    required _EphemeralInspectionSession session,
    required String document,
    required ApplicationHeadlessInspectionRequest request,
    required Stopwatch stopwatch,
    required bool Function() active,
  }) async {
    final pageFinished = Completer<void>();

    await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
    if (!active()) {
      return ApplicationHeadlessInspectionOutcome(
        success: false,
        runtimeErrors: session.runtimeErrors,
        errorCode: 'cancelled',
        errorMessage: 'Inspection cancelled.',
        elapsedMs: stopwatch.elapsedMilliseconds,
      );
    }
    await controller.setNavigationDelegate(NavigationDelegate(
      onNavigationRequest: (navigation) =>
          const {'about:blank', 'about:srcdoc'}.contains(navigation.url)
              ? NavigationDecision.navigate
              : NavigationDecision.prevent,
      onPageFinished: (_) {
        if (!pageFinished.isCompleted) pageFinished.complete();
      },
      onWebResourceError: (error) {
        if (!pageFinished.isCompleted && error.isForMainFrame != false) {
          pageFinished.complete();
        }
      },
    ));
    await controller.addJavaScriptChannel(
      'ApplicationBridge',
      onMessageReceived: (message) => unawaited(
        _handleBridgeMessage(
          controller: controller,
          session: session,
          raw: message.message,
          active: active,
        ),
      ),
    );
    if (!active()) {
      return ApplicationHeadlessInspectionOutcome(
        success: false,
        runtimeErrors: session.runtimeErrors,
        errorCode: 'cancelled',
        errorMessage: 'Inspection cancelled.',
        elapsedMs: stopwatch.elapsedMilliseconds,
      );
    }

    await controller.loadHtmlString(document);
    await pageFinished.future
        .timeout(_readyWaitCap, onTimeout: () {});
    if (!active()) {
      return ApplicationHeadlessInspectionOutcome(
        success: false,
        runtimeErrors: session.runtimeErrors,
        errorCode: 'cancelled',
        errorMessage: 'Inspection cancelled.',
        elapsedMs: stopwatch.elapsedMilliseconds,
      );
    }

    // Wait briefly for the sandbox to emit ready / threeReady / threeFallback.
    final remainingForReady = _remainingBudget(stopwatch, _readyWaitCap);
    if (remainingForReady > Duration.zero && !session.readyCompleter.isCompleted) {
      await session.readyCompleter.future
          .timeout(remainingForReady, onTimeout: () {});
    }
    if (!active()) {
      return ApplicationHeadlessInspectionOutcome(
        success: false,
        runtimeErrors: session.runtimeErrors,
        errorCode: 'cancelled',
        errorMessage: 'Inspection cancelled.',
        elapsedMs: stopwatch.elapsedMilliseconds,
      );
    }

    Map<String, dynamic>? interactionReport;
    if (request.actions.isNotEmpty) {
      interactionReport = await _runInteractionSteps(
        controller: controller,
        session: session,
        request: request,
        stopwatch: stopwatch,
        active: active,
      );
      if (!active()) {
        return ApplicationHeadlessInspectionOutcome(
          success: false,
          runtimeErrors: session.runtimeErrors,
          errorCode: 'cancelled',
          errorMessage: 'Inspection cancelled.',
          elapsedMs: stopwatch.elapsedMilliseconds,
        );
      }
    }

    final inspectionReport = await _runInspectProbe(
      controller: controller,
      session: session,
      request: request,
      stopwatch: stopwatch,
      active: active,
    );
    if (!active()) {
      return ApplicationHeadlessInspectionOutcome(
        success: false,
        runtimeErrors: session.runtimeErrors,
        errorCode: 'cancelled',
        errorMessage: 'Inspection cancelled.',
        elapsedMs: stopwatch.elapsedMilliseconds,
      );
    }

    final combined = <String, dynamic>{
      'ready': session.ready,
      'runtime': request.runtime.wireValue,
      'display': request.displayMode.wireValue,
      'viewport': request.viewport,
      if (session.threeStatus != null) 'threeStatus': session.threeStatus,
      if (inspectionReport != null) ...inspectionReport,
      if (interactionReport != null) 'interaction': interactionReport,
      if (interactionReport?['actionResults'] case final List results)
        'actionResults': results,
    };

    return ApplicationHeadlessInspectionOutcome(
      success: true,
      reportJson: sanitizeInspectionMap(combined),
      runtimeErrors: List<String>.unmodifiable(session.runtimeErrors),
      elapsedMs: stopwatch.elapsedMilliseconds,
    );
  }

  Future<Map<String, dynamic>?> _runInteractionSteps({
    required WebViewController controller,
    required _EphemeralInspectionSession session,
    required ApplicationHeadlessInspectionRequest request,
    required Stopwatch stopwatch,
    required bool Function() active,
  }) async {
    final (:requestId, :completer) = session.armInteractResult();
    final tokenArg = _encodeJsArgument(session.token);
    final reqIdArg = _encodeJsArgument(requestId);
    final normalizedSteps = request.actions
        .map((step) => <String, Object?>{
              'type': step['type'],
              if (step['target'] != null) 'target': step['target'],
              if (step['value'] != null) 'value': step['value'],
              if (step['from_x'] != null || step['fromX'] != null)
                'fromX': step['from_x'] ?? step['fromX'],
              if (step['from_y'] != null || step['fromY'] != null)
                'fromY': step['from_y'] ?? step['fromY'],
              if (step['to_x'] != null || step['toX'] != null)
                'toX': step['to_x'] ?? step['toX'],
              if (step['to_y'] != null || step['toY'] != null)
                'toY': step['to_y'] ?? step['toY'],
              if (step['ms'] != null) 'ms': step['ms'],
            })
        .toList(growable: false);
    final actionsArg = _encodeJsArgument(normalizedSteps);
    final capsuleArg = _encodeJsArgument(_capsuleRectFor(request));
    final dispatched = await _evaluateStatus(
      controller,
      '(() => {'
      '  if (typeof window.__interactArtifact !== "function") return "unsupported";'
      '  window.__interactArtifact($tokenArg, $reqIdArg, $actionsArg, $capsuleArg);'
      '  return "dispatched";'
      '})()',
    );
    if (!active() || dispatched != 'dispatched') {
      return dispatched == 'unsupported'
          ? {'supported': false, 'executed': 0}
          : null;
    }
    var requestedWaitMs = 0;
    for (final step in request.actions) {
      if (step['type'] == 'wait' && step['ms'] is num) {
        requestedWaitMs += (step['ms'] as num).round().clamp(50, 1500);
      }
    }
    final stepBudget = Duration(
      milliseconds: (_bridgeReplyCap.inMilliseconds + requestedWaitMs)
          .clamp(_bridgeReplyCap.inMilliseconds, 6000),
    );
    final waitDuration = _remainingBudget(stopwatch, stepBudget);
    if (waitDuration <= Duration.zero) return null;
    return completer.future.timeout(waitDuration, onTimeout: () => null);
  }

  Future<Map<String, dynamic>?> _runInspectProbe({
    required WebViewController controller,
    required _EphemeralInspectionSession session,
    required ApplicationHeadlessInspectionRequest request,
    required Stopwatch stopwatch,
    required bool Function() active,
  }) async {
    final (:requestId, :completer) = session.armInspectResult();
    final tokenArg = _encodeJsArgument(session.token);
    final reqIdArg = _encodeJsArgument(requestId);
    final capsuleArg = _encodeJsArgument(_capsuleRectFor(request));
    final dispatched = await _evaluateStatus(
      controller,
      '(() => {'
      '  if (typeof window.__inspectArtifact !== "function") return "unsupported";'
      '  window.__inspectArtifact($tokenArg, $reqIdArg, $capsuleArg);'
      '  return "dispatched";'
      '})()',
    );
    if (!active() || dispatched != 'dispatched') {
      return dispatched == 'unsupported'
          ? {'automationBridgeAvailable': false}
          : null;
    }
    var requestedWaitMs = 0;
    for (final step in request.actions) {
      if (step['type'] == 'wait' && step['ms'] is num) {
        requestedWaitMs += (step['ms'] as num).round().clamp(50, 1500);
      }
    }
    final stepBudget = Duration(
      milliseconds: (_bridgeReplyCap.inMilliseconds + requestedWaitMs)
          .clamp(_bridgeReplyCap.inMilliseconds, 6000),
    );
    final waitDuration = _remainingBudget(stopwatch, stepBudget);
    if (waitDuration <= Duration.zero) return null;
    return completer.future.timeout(waitDuration, onTimeout: () => null);
  }

  static Map<String, double>? _capsuleRectFor(
    ApplicationHeadlessInspectionRequest request,
  ) {
    if (request.displayMode != ApplicationDisplayMode.immersive) return null;
    final width = request.viewport == 'landscape' ? 844.0 : 390.0;
    final safeTop = request.viewport == 'landscape' ? 8.0 : 48.0;
    final safeRight = request.viewport == 'landscape' ? 52.0 : 12.0;
    return <String, double>{
      'x': width - safeRight - 108.0,
      'y': safeTop,
      'w': 108.0,
      'h': 48.0,
    };
  }

  Future<String?> _evaluateStatus(
    WebViewController controller,
    String script,
  ) async {
    try {
      final raw = await controller.runJavaScriptReturningResult(script);
      if (raw is! String) return null;
      final trimmed = raw.trim();
      if (trimmed.startsWith('"') && trimmed.endsWith('"')) {
        final decoded = jsonDecode(trimmed);
        return decoded is String ? decoded : null;
      }
      return trimmed;
    } catch (_) {
      return null;
    }
  }

  Future<void> _handleBridgeMessage({
    required WebViewController controller,
    required _EphemeralInspectionSession session,
    required String raw,
    required bool Function() active,
  }) async {
    final reply = session.receive(raw);
    if (!active() || reply == null) return;
    try {
      await controller.runJavaScript(
        'window.__deliver?.(${jsonEncode(session.token)},${jsonEncode(jsonEncode(reply))});',
      );
    } catch (_) {
      // Controller may already be tearing down on timeout or cancellation.
    }
  }

  Duration _remainingBudget(Stopwatch stopwatch, Duration cap) {
    final remaining = _deadline - stopwatch.elapsed;
    if (remaining <= Duration.zero) return Duration.zero;
    return remaining < cap ? remaining : cap;
  }

  static ({double top, double right, double bottom, double left}) _safeAreaFor({
    required ApplicationDisplayMode displayMode,
    required String viewport,
  }) {
    if (displayMode != ApplicationDisplayMode.immersive) {
      return (top: 0, right: 0, bottom: 0, left: 0);
    }
    if (viewport == 'landscape') {
      return (top: 0, right: 44, bottom: 21, left: 44);
    }
    return (top: 44, right: 0, bottom: 34, left: 0);
  }

  static String _defaultBuildDocument({
    required String source,
    required String session,
    required Set<String> modules,
    required Map<String, String> theme,
    required bool reducedMotion,
    ({String runtime, String script})? react,
    String? three,
    required ApplicationDisplayMode displayMode,
    required ({double top, double right, double bottom, double left}) safeArea,
    required bool allowAutomation,
  }) {
    return buildApplicationDocument(
      source: source,
      session: session,
      modules: modules,
      theme: theme,
      reducedMotion: reducedMotion,
      react: react,
      three: three,
      displayMode: displayMode,
      safeArea: safeArea,
      allowAutomation: allowAutomation,
    );
  }

  static Future<void> _teardownController(
    WebViewController controller, {
    required String sessionToken,
    required bool usesThree,
  }) async {
    if (usesThree) {
      try {
        await controller.runJavaScript(
          'window.__setArtifactVisibility?.(${jsonEncode(sessionToken)}, "close");',
        );
        // Yield briefly so the iframe message handler runs WEBGL_lose_context.
        await Future<void>.delayed(const Duration(milliseconds: 50));
      } catch (_) {
        // Ignore if page is not ready or controller is already detached.
      }
    }
    try {
      await controller.removeJavaScriptChannel('ApplicationBridge');
    } catch (_) {
      // Ignore teardown errors when platform view is already disposed.
    }
    try {
      await controller.loadRequest(Uri.parse('about:blank'));
    } catch (_) {
      // Dropping the controller also releases the platform view on disposal.
    }
  }

  static String _encodeJsArgument(Object? value) => jsonEncode(value)
      .replaceAll('\u2028', r'\u2028')
      .replaceAll('\u2029', r'\u2029');

  /// Recursively sanitizes inspection report payloads so neither host paths
  /// nor raw source blobs can leak into tool results.
  static Map<String, dynamic> sanitizeInspectionMap(
    Map<Object?, Object?> input, {
    int depth = 0,
  }) {
    if (depth > 6) return const <String, dynamic>{};
    final out = <String, dynamic>{};
    for (final entry in input.entries) {
      final key = entry.key;
      if (key is! String || key.isEmpty) continue;
      final lower = key.toLowerCase();
      if (lower == 'source' ||
          lower == 'html' ||
          lower == 'outerhtml' ||
          lower == 'innerhtml' ||
          lower == 'script') {
        continue;
      }
      final sanitized = _sanitizeValue(entry.value, depth: depth + 1);
      if (sanitized != null || entry.value == null) {
        out[key] = sanitized;
      }
    }
    return out;
  }

  static Object? _sanitizeValue(Object? value, {required int depth}) {
    if (value == null || value is bool || value is num) return value;
    if (value is String) {
      return _sanitizeString(value);
    }
    if (value is List) {
      if (depth > 6) return const <Object?>[];
      return value
          .take(50)
          .map((item) => _sanitizeValue(item, depth: depth + 1))
          .toList(growable: false);
    }
    if (value is Map) {
      return sanitizeInspectionMap(value, depth: depth);
    }
    return _sanitizeString(value.toString());
  }

  static String _sanitizeString(String raw) {
    var text = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
    text = text.replaceAll(RegExp(r'(?:file|content)://[^\s)]+'), '<sandbox>');
    text = text.replaceAll(
      RegExp(
          r'/(?:private/)?(?:Users|var|data|storage|home|sdcard|mnt|android_asset)/[^\s:)]+'),
      '<sandbox>',
    );
    const maxLen = 400;
    final runes = text.runes;
    if (runes.length > maxLen) {
      text = '${String.fromCharCodes(runes.take(maxLen - 1))}…';
    }
    return text;
  }
}

/// Throwaway in-memory session for headless inspection.
/// Never touches [ApplicationStore] on disk or device hardware.
class _EphemeralInspectionSession {
  _EphemeralInspectionSession({
    required this.modules,
    required this.active,
  });

  final Set<String> modules;
  final bool Function() active;
  final String token = base64Url.encode(_randomBytes());
  final Map<String, Object?> _memoryStorage = <String, Object?>{};
  final List<String> runtimeErrors = <String>[];
  final Completer<void> readyCompleter = Completer<void>();

  bool ready = false;
  String? threeStatus;
  int _lastId = 0;
  bool _disposed = false;
  String? _pendingInspectId;
  String? _pendingInteractId;
  Completer<Map<String, dynamic>?>? _inspectResultWaiter;
  Completer<Map<String, dynamic>?>? _interactResultWaiter;
  Map<String, dynamic>? _lastInspectResult;
  Map<String, dynamic>? _lastInteractResult;

  static List<int> _randomBytes([int count = 24]) {
    final random = Random.secure();
    return List.generate(count, (_) => random.nextInt(256));
  }

  ({String requestId, Completer<Map<String, dynamic>?> completer})
      armInspectResult() {
    final requestId = base64Url.encode(_randomBytes(16));
    final completer = Completer<Map<String, dynamic>?>();
    _pendingInspectId = requestId;
    _inspectResultWaiter = completer;
    return (requestId: requestId, completer: completer);
  }

  ({String requestId, Completer<Map<String, dynamic>?> completer})
      armInteractResult() {
    final requestId = base64Url.encode(_randomBytes(16));
    final completer = Completer<Map<String, dynamic>?>();
    _pendingInteractId = requestId;
    _interactResultWaiter = completer;
    return (requestId: requestId, completer: completer);
  }

  Map<String, dynamic>? partialReport(
    ApplicationHeadlessInspectionRequest request,
  ) {
    if (!ready &&
        threeStatus == null &&
        _lastInspectResult == null &&
        _lastInteractResult == null) {
      return null;
    }
    return ApplicationHeadlessInspector.sanitizeInspectionMap({
      'ready': ready,
      'runtime': request.runtime.wireValue,
      'display': request.displayMode.wireValue,
      'viewport': request.viewport,
      if (threeStatus != null) 'threeStatus': threeStatus,
      if (_lastInspectResult != null) ..._lastInspectResult!,
      if (_lastInteractResult != null) 'interaction': _lastInteractResult!,
    });
  }

  void dispose() {
    _disposed = true;
    _memoryStorage.clear();
    if (!readyCompleter.isCompleted) readyCompleter.complete();
    if (_inspectResultWaiter?.isCompleted == false) {
      _inspectResultWaiter!.complete(null);
    }
    if (_interactResultWaiter?.isCompleted == false) {
      _interactResultWaiter!.complete(null);
    }
  }

  Map<String, Object?>? receive(String raw) {
    if (_disposed ||
        raw.length > ApplicationHeadlessInspector._maxBridgeEnvelopeChars) {
      return null;
    }
    final Object? envelope;
    try {
      envelope = jsonDecode(raw);
    } on FormatException {
      return null;
    }
    if (envelope is! Map || envelope['session'] != token) return null;
    final request = envelope['request'];
    if (request is! Map<Object?, Object?>) return null;

    final event = request['event'];
    if (event is String) {
      _handleEvent(event, request, rawLength: raw.length);
      return null;
    }

    final id = request['id'];
    final method = request['method'];
    final args = request['args'];
    if (id is! int || id <= _lastId || method is! String || args is! List) {
      return null;
    }
    _lastId = id;
    if (!active()) return {'id': id, 'error': 'unavailable'};

    if (method.startsWith('storage.')) {
      return _handleMemoryStorage(id, method, args);
    }
    if (method.startsWith('haptics.')) {
      return {'id': id, 'result': null};
    }
    // Stub all device/hardware/UI actions without touching platform APIs.
    return {'id': id, 'error': 'unavailable'};
  }

  void _handleEvent(
    String event,
    Map<Object?, Object?> request, {
    required int rawLength,
  }) {
    switch (event) {
      case 'ready':
        ready = true;
        if (!readyCompleter.isCompleted) readyCompleter.complete();
      case 'threeReady':
      case 'threeFallback':
        ready = true;
        threeStatus = event;
        if (!readyCompleter.isCompleted) readyCompleter.complete();
      case 'error':
        if (rawLength > 2048) return;
        if (runtimeErrors.length <
            ApplicationHeadlessInspector._maxRuntimeErrors) {
          final parsed = ApplicationRuntimeError.fromWire(request);
          runtimeErrors.add(parsed.formatForUser());
        }
      case 'inspectResult':
        if (rawLength > 65536) return;
        final requestId = request['requestId'];
        if (requestId is! String || requestId != _pendingInspectId) return;
        _pendingInspectId = null;
        final payload = _extractReportPayload(request);
        _lastInspectResult = payload;
        final waiter = _inspectResultWaiter;
        _inspectResultWaiter = null;
        if (waiter != null && !waiter.isCompleted) {
          waiter.complete(payload);
        }
      case 'interactResult':
        if (rawLength > 65536) return;
        final requestId = request['requestId'];
        if (requestId is! String || requestId != _pendingInteractId) return;
        _pendingInteractId = null;
        final payload = _extractReportPayload(request);
        _lastInteractResult = payload;
        final waiter = _interactResultWaiter;
        _interactResultWaiter = null;
        if (waiter != null && !waiter.isCompleted) {
          waiter.complete(payload);
        }
    }
  }

  Map<String, dynamic>? _extractReportPayload(Map<Object?, Object?> request) {
    final nested = request['report'] ?? request['result'] ?? request['data'];
    if (nested is Map) {
      return ApplicationHeadlessInspector.sanitizeInspectionMap(nested);
    }
    final filtered = <Object?, Object?>{};
    for (final entry in request.entries) {
      if (entry.key == 'event') continue;
      filtered[entry.key] = entry.value;
    }
    if (filtered.isEmpty) return null;
    return ApplicationHeadlessInspector.sanitizeInspectionMap(filtered);
  }

  Map<String, Object?> _handleMemoryStorage(
    int id,
    String method,
    List<dynamic> args,
  ) {
    if (args.isEmpty || args.first is! String) {
      return {'id': id, 'error': 'invalid_argument'};
    }
    final key = args.first as String;
    if (key.isEmpty || key.length > 128) {
      return {'id': id, 'error': 'invalid_argument'};
    }
    switch (method) {
      case 'storage.get':
        if (args.length != 1) return {'id': id, 'error': 'invalid_argument'};
        return {'id': id, 'result': _memoryStorage[key]};
      case 'storage.remove':
        if (args.length != 1) return {'id': id, 'error': 'invalid_argument'};
        _memoryStorage.remove(key);
        return {'id': id, 'result': null};
      case 'storage.set':
        if (args.length != 2) return {'id': id, 'error': 'invalid_argument'};
        final candidate = Map<String, Object?>.from(_memoryStorage)
          ..[key] = args[1];
        try {
          final bytes = utf8.encode(jsonEncode(candidate)).length;
          if (bytes > ApplicationHeadlessInspector._maxMemoryStorageBytes) {
            return {'id': id, 'error': 'quota_exceeded'};
          }
        } catch (_) {
          return {'id': id, 'error': 'invalid_argument'};
        }
        _memoryStorage[key] = args[1];
        return {'id': id, 'result': null};
      default:
        return {'id': id, 'error': 'unavailable'};
    }
  }
}

/// Neutral light theme tokens matching [ArtifactThemeTokenMapper] so headless
/// inspection requires no Flutter [BuildContext].
const Map<String, String> _defaultInspectionTheme = <String, String>{
  '--app-artifact-page-bg': '#f8f9fa',
  '--app-artifact-panel': '#ffffff',
  '--app-artifact-control': '#f1f3f5',
  '--app-artifact-action': '#111827',
  '--app-artifact-on-action': '#ffffff',
  '--app-artifact-disabled': 'rgba(17, 24, 39, 0.380)',
  '--app-artifact-surface': '#ffffff',
  '--app-artifact-surface-muted': '#f3f4f6',
  '--app-artifact-text-primary': '#111827',
  '--app-artifact-text-secondary': '#4b5563',
  '--app-artifact-text-tertiary': '#6b7280',
  '--app-artifact-border-subtle': '#e5e7eb',
  '--app-artifact-border-strong': '#d1d5db',
  '--app-artifact-accent': '#2563eb',
  '--app-artifact-accent-ink': '#1d4ed8',
  '--app-artifact-accent-halo': 'rgba(37, 99, 235, 0.180)',
  '--app-artifact-press': '90ms',
  '--app-artifact-quick': '160ms',
  '--app-artifact-standard': '240ms',
  '--app-artifact-emphasized': '340ms',
  '--app-artifact-ease-out': 'cubic-bezier(0.0, 0.0, 0.2, 1.0)',
  '--app-artifact-ease-in-out': 'cubic-bezier(0.4, 0.0, 0.2, 1.0)',
  '--app-artifact-focus-width': '2px',
  '--app-artifact-success': '#15803d',
  '--app-artifact-warning': '#b45309',
  '--app-artifact-error': '#b91c1c',
  '--app-artifact-info': '#1d4ed8',
  '--app-artifact-chart-1': '#2563eb',
  '--app-artifact-chart-2': '#0891b2',
  '--app-artifact-chart-3': '#16a34a',
  '--app-artifact-chart-4': '#d97706',
  '--app-artifact-chart-5': '#9333ea',
  '--app-artifact-chart-grid': '#e5e7eb',
  '--app-artifact-chart-axis': '#6b7280',
  '--app-artifact-chart-highlight': '#1d4ed8',
  '--app-artifact-space-1': '4px',
  '--app-artifact-space-2': '8px',
  '--app-artifact-space-3': '12px',
  '--app-artifact-space-4': '16px',
  '--app-artifact-space-5': '20px',
  '--app-artifact-space-6': '24px',
  '--app-artifact-radius-sm': '6px',
  '--app-artifact-radius-md': '10px',
  '--app-artifact-radius-lg': '14px',
  '--app-artifact-font-ui': 'system-ui, -apple-system, sans-serif',
  '--app-artifact-font-code': 'ui-monospace, monospace',
  '--app-artifact-shadow-soft': '0 1px 3px rgba(0, 0, 0, 0.080)',
};
