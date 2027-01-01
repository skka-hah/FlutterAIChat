import 'dart:convert';
import 'dart:io';

import 'package:ai_chat/models/artifact/application_display.dart';
import 'package:ai_chat/models/artifact/application_runtime.dart';
import 'package:ai_chat/services/application/application_document.dart';
import 'package:ai_chat/services/application/application_headless_inspector.dart';

import 'node_react_compiler.dart';

/// Structured outcome from executing a generated application inside a real
/// headless Chromium mobile viewport (`scripts/verify_application_browser.py`).
class BrowserVerificationResult {
  const BrowserVerificationResult({
    required this.ok,
    required this.readyReceived,
    required this.threeReady,
    required this.threeFallback,
    required this.runtimeErrors,
    required this.consoleErrors,
    required this.cspViolations,
    required this.nonBlank,
    required this.uniqueColorBuckets,
    required this.lumaRange,
    required this.capsuleOverlaps,
    required this.viewportOverflows,
    required this.inspectReport,
    required this.interactReport,
    required this.storageKeys,
  });

  final bool ok;
  final bool readyReceived;
  final bool threeReady;
  final String? threeFallback;
  final List<String> runtimeErrors;
  final List<String> consoleErrors;
  final List<String> cspViolations;
  final bool nonBlank;
  final int uniqueColorBuckets;
  final int lumaRange;
  final List<Map<String, dynamic>> capsuleOverlaps;
  final List<Map<String, dynamic>> viewportOverflows;
  final Map<String, dynamic>? inspectReport;
  final Map<String, dynamic>? interactReport;
  final List<String> storageKeys;

  factory BrowserVerificationResult.fromJson(Map<String, dynamic> json) {
    final pixelStats = (json['pixelStats'] as Map?)?.cast<String, dynamic>() ??
        const <String, dynamic>{};
    return BrowserVerificationResult(
      ok: json['ok'] == true,
      readyReceived: json['readyReceived'] == true,
      threeReady: json['threeReady'] == true,
      threeFallback: json['threeFallback'] as String?,
      runtimeErrors: List<String>.from(json['runtimeErrors'] as List? ?? const []),
      consoleErrors: List<String>.from(json['consoleErrors'] as List? ?? const []),
      cspViolations: List<String>.from(json['cspViolations'] as List? ?? const []),
      nonBlank: json['nonBlank'] == true,
      uniqueColorBuckets: (pixelStats['uniqueColorBuckets'] as num?)?.toInt() ?? 0,
      lumaRange: (pixelStats['lumaRange'] as num?)?.toInt() ?? 0,
      capsuleOverlaps: ((json['capsuleOverlaps'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => e.cast<String, dynamic>())
          .toList(growable: false),
      viewportOverflows: ((json['viewportOverflows'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => e.cast<String, dynamic>())
          .toList(growable: false),
      inspectReport: (json['inspectReport'] as Map?)?.cast<String, dynamic>(),
      interactReport: (json['interactReport'] as Map?)?.cast<String, dynamic>(),
      storageKeys: List<String>.from(json['storageKeys'] as List? ?? const []),
    );
  }
}

/// Resolves a Python binary on the current host that has `playwright` installed.
String? resolvePlaywrightPython() {
  const candidates = <String>[
    '/Applications/Xcode.app/Contents/Developer/usr/bin/python3',
    'python3',
  ];
  for (final candidate in candidates) {
    try {
      final result = Process.runSync(
        candidate,
        const ['-c', 'import playwright.sync_api'],
      );
      if (result.exitCode == 0) {
        return candidate;
      }
    } on ProcessException {
      continue;
    }
  }
  return null;
}

/// Compiles (when React) and executes an application inside a real headless
/// mobile browser using the exact production `buildApplicationDocument` HTML,
/// bundled React/Three runtimes, CSP, safe-area/capsule CSS vars, and bridge.
Future<BrowserVerificationResult> verifyApplicationInRealBrowser({
  required String source,
  required ApplicationRuntime runtime,
  required ApplicationDisplayMode displayMode,
  Set<String> modules = const {'storage'},
  Map<String, String> companionFiles = const {},
  List<Map<String, dynamic>> interactSteps = const [],
  String viewport = 'portrait',
  String? compiledScript,
  String? screenshotPath,
}) async {
  final python = resolvePlaywrightPython();
  if (python == null) {
    throw StateError('Playwright Python runtime is not available on this host.');
  }

  final usesThree = runtime.usesThree;
  final usesReact = runtime.usesReact;

  String? reactScript = compiledScript;
  if (usesReact && reactScript == null) {
    reactScript = await compileApplicationReactWithNode(
      source,
      allowThree: usesThree,
      files: companionFiles,
    );
  }

  final reactRuntime = usesReact
      ? [
          File('assets/application/react/react.production.min.js')
              .readAsStringSync(),
          File('assets/application/react/react-dom.production.min.js')
              .readAsStringSync(),
        ].join('\n;\n')
      : null;
  final threeRuntime = usesThree
      ? File('assets/application/three/three.production.min.js')
          .readAsStringSync()
      : null;

  const session = 'browser-verify-session';
  final isImmersive = displayMode == ApplicationDisplayMode.immersive;
  final isLandscape = viewport == 'landscape';
  final documentHtml = buildApplicationDocument(
    source: source,
    session: session,
    modules: modules,
    theme: const {
      '--app-artifact-surface': '#FAF9F5',
      '--app-artifact-surface-subtle': '#F2EFE8',
      '--app-artifact-ink': '#1F1E1C',
      '--app-artifact-ink-muted': '#6B675E',
      '--app-artifact-border': '#E4DFD3',
      '--app-artifact-accent': '#C96442',
    },
    reducedMotion: false,
    react: usesReact ? (runtime: reactRuntime!, script: reactScript!) : null,
    three: threeRuntime,
    displayMode: displayMode,
    safeArea: isImmersive
        ? (isLandscape
            ? (top: 12.0, right: 44.0, bottom: 21.0, left: 44.0)
            : (top: 59.0, right: 0.0, bottom: 34.0, left: 0.0))
        : (top: 0.0, right: 0.0, bottom: 34.0, left: 0.0),
    capsuleSize: isImmersive ? (width: 124.0, height: 52.0) : null,
    allowAutomation: true,
  );

  final tempDir = await Directory.systemTemp.createTemp('app_browser_verify_');
  try {
    final htmlFile = File('${tempDir.path}/app.html');
    await htmlFile.writeAsString(documentHtml);
    final spec = <String, dynamic>{
      'htmlPath': htmlFile.path,
      'session': session,
      'displayMode': displayMode.name,
      'viewport': viewport,
      'expectWebgl': usesThree,
      if (interactSteps.isNotEmpty) 'interactSteps': interactSteps,
      if (screenshotPath != null) 'screenshotPath': screenshotPath,
    };

    final process = await Process.start(
      python,
      const ['scripts/verify_application_browser.py', '-'],
    );
    process.stdin.write(jsonEncode(spec));
    await process.stdin.close();
    final stdoutFuture = process.stdout.transform(utf8.decoder).join();
    final stderrFuture = process.stderr.transform(utf8.decoder).join();
    final exitCode = await process.exitCode.timeout(
      const Duration(seconds: 30),
      onTimeout: () {
        process.kill(ProcessSignal.sigkill);
        throw StateError('Browser verifier timed out after 30s.');
      },
    );
    final stdoutText = (await stdoutFuture).trim();
    final stderrText = (await stderrFuture).trim();

    if (stdoutText.isEmpty) {
      throw StateError(
        'Browser verifier produced no output (exit $exitCode).\nSTDERR:\n$stderrText',
      );
    }
    final decoded = jsonDecode(stdoutText) as Map<String, dynamic>;
    return BrowserVerificationResult.fromJson(decoded);
  } finally {
    await tempDir.delete(recursive: true);
  }
}

/// Real Chromium implementation of [ApplicationHeadlessInspector.debugTestRunner]
/// for desktop live tests so `inspect_application` actually mounts, interacts
/// with, and inspects generated apps in a real mobile browser engine.
Future<ApplicationHeadlessInspectionOutcome> runHeadlessInspectionInRealBrowser(
  ApplicationHeadlessInspectionRequest request, {
  bool Function()? isCancelled,
}) async {
  final sw = Stopwatch()..start();
  if (isCancelled?.call() == true) {
    return ApplicationHeadlessInspectionOutcome(
      success: false,
      errorCode: 'cancelled',
      errorMessage: 'Inspection cancelled.',
      elapsedMs: sw.elapsedMilliseconds,
    );
  }
  try {
    final result = await verifyApplicationInRealBrowser(
      source: request.entrySource,
      runtime: request.runtime,
      displayMode: request.displayMode,
      modules: request.uses.toSet(),
      companionFiles: request.companionFiles,
      interactSteps: request.actions,
      viewport: request.viewport,
      compiledScript: request.compiledScript,
    );
    final report = result.interactReport ?? result.inspectReport;
    return ApplicationHeadlessInspectionOutcome(
      success: report != null,
      reportJson: report,
      runtimeErrors: [
        ...result.runtimeErrors,
        ...result.consoleErrors,
        ...result.cspViolations,
      ],
      errorCode: report == null ? 'inspect_timeout' : null,
      errorMessage: report == null ? 'Headless browser returned no report.' : null,
      elapsedMs: sw.elapsedMilliseconds,
    );
  } catch (error) {
    return ApplicationHeadlessInspectionOutcome(
      success: false,
      errorCode: 'inspect_failed',
      errorMessage: error.toString(),
      elapsedMs: sw.elapsedMilliseconds,
    );
  }
}
