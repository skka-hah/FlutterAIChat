import 'dart:io';

import 'package:ai_chat/models/artifact/application_display.dart';
import 'package:ai_chat/models/artifact/application_runtime.dart';
import 'package:ai_chat/services/application/application_headless_inspector.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../integration_test/fixtures/complex_applications/complex_application_fixture.dart';
import '../../testing/browser_application_verifier.dart';

bool _canRunRealBrowserTests() {
  try {
    if (Process.runSync('node', const ['--version']).exitCode != 0) {
      return false;
    }
  } on ProcessException {
    return false;
  }
  return resolvePlaywrightPython() != null;
}

ApplicationRuntime _parseRuntime(String wire) => switch (wire) {
      'html' => ApplicationRuntime.html,
      'react' || 'react-18.3.1' => ApplicationRuntime.react18,
      'three' || 'three-0.180.0' => ApplicationRuntime.three180,
      'react-three' || 'react-18.3.1+three-0.180.0' =>
        ApplicationRuntime.reactThree180,
      _ => throw ArgumentError('Unknown fixture runtime: $wire'),
    };

ApplicationDisplayMode _parseDisplay(String wire) => wire == 'immersive'
    ? ApplicationDisplayMode.immersive
    : ApplicationDisplayMode.utility;

void main() {
  final canRun = _canRunRealBrowserTests();

  group('Real headless Chromium mobile browser execution', () {
    for (final fixture in allComplexApplicationFixtures) {
      test(
        '${fixture.id} renders without errors, CSP violations, blank screen, or capsule collisions',
        () async {
          final runtime = _parseRuntime(fixture.runtime);
          final displayMode = _parseDisplay(fixture.display);
          final result = await verifyApplicationInRealBrowser(
            source: fixture.entrySource,
            runtime: runtime,
            displayMode: displayMode,
            modules: fixture.uses.toSet(),
            companionFiles: fixture.files,
          );

          expect(result.readyReceived, isTrue,
              reason: '${fixture.id} never sent ready event');
          if (runtime.usesThree) {
            expect(result.threeReady, isTrue,
                reason: 'Three.js game never signaled threeReady '
                    '(fallback=${result.threeFallback})');
            expect(result.threeFallback, isNull);
          }
          expect(result.runtimeErrors, isEmpty,
              reason: 'Runtime errors: ${result.runtimeErrors}');
          expect(result.consoleErrors, isEmpty,
              reason: 'Console errors: ${result.consoleErrors}');
          expect(result.cspViolations, isEmpty,
              reason: 'CSP violations: ${result.cspViolations}');
          expect(result.nonBlank, isTrue,
              reason: 'Rendered viewport appears blank '
                  '(buckets=${result.uniqueColorBuckets}, lumaRange=${result.lumaRange})');
          expect(result.inspectReport, isNotNull);
          expect(result.capsuleOverlaps, isEmpty,
              reason: 'Immersive capsule overlaps UI: ${result.capsuleOverlaps}');
        },
        skip: !canRun,
        timeout: const Timeout(Duration(seconds: 45)),
      );
    }

    test(
      'expense workbench supports real DOM interaction via __interactArtifact',
      () async {
        final fixture = allComplexApplicationFixtures
            .firstWhere((f) => f.id.contains('expense'));
        final result = await verifyApplicationInRealBrowser(
          source: fixture.entrySource,
          runtime: _parseRuntime(fixture.runtime),
          displayMode: _parseDisplay(fixture.display),
          modules: fixture.uses.toSet(),
          companionFiles: fixture.files,
          interactSteps: const [
            {'action': 'wait', 'ms': 100},
          ],
        );

        expect(result.ok, isTrue,
            reason: 'errors=${result.runtimeErrors} console=${result.consoleErrors}');
        expect(result.interactReport, isNotNull);
      },
      skip: !canRun,
      timeout: const Timeout(Duration(seconds: 45)),
    );

    test(
      'runHeadlessInspectionInRealBrowser handles storage RPC, real tap actions, and detects capsule overlaps without deadlock',
      () async {
        const overlappingSource = '''
import React, { useEffect, useState } from 'react';
import { createRoot } from 'react-dom/client';
import './style.css';

function App() {
  const [count, setCount] = useState(0);
  useEffect(() => {
    window.artifact.storage.get('saved-count').then((v) => {
      if (v && typeof v.n === 'number') setCount(v.n);
    });
  }, []);
  const inc = async () => {
    const next = count + 1;
    setCount(next);
    await window.artifact.storage.set('saved-count', { n: next });
  };
  return (
    <div className="stage">
      <button type="button" className="bad-top-right" onClick={inc}>
        点击计数 {count}
      </button>
    </div>
  );
}
createRoot(document.getElementById('artifact-root')).render(<App />);
''';
        final outcome = await runHeadlessInspectionInRealBrowser(
          const ApplicationHeadlessInspectionRequest(
            sourcePath: '/workspaces/.default/artifacts/demo.abc.app.jsx',
            entrySource: overlappingSource,
            companionFiles: {
              'style.css':
                  '.stage{position:relative;width:100vw;height:100dvh;background:#111;color:#fff;}'
                  '.bad-top-right{position:fixed;top:68px;right:16px;padding:12px 16px;background:#0ea5e9;color:#fff;border:0;border-radius:10px;}',
            },
            runtime: ApplicationRuntime.react18,
            displayMode: ApplicationDisplayMode.immersive,
            uses: ['storage'],
            viewport: 'portrait',
            actions: [
              {'type': 'wait', 'ms': 100},
              {'type': 'tap', 'target': '点击计数'},
              {'type': 'wait', 'ms': 100},
            ],
          ),
        );

        expect(outcome.success, isTrue,
            reason: 'error=${outcome.errorCode}: ${outcome.errorMessage}');
        expect(outcome.runtimeErrors, isEmpty);
        expect(outcome.reportJson, isNotNull);
        final report = outcome.reportJson!;
        expect(report['textExcerpt'], contains('点击计数 1'),
            reason: 'Expected real tap action to increment counter: $report');
        final issues = (report['issues'] as List?) ?? const [];
        expect(
          issues.any((i) => i is Map && i['kind'] == 'capsule_overlap'),
          isTrue,
          reason:
              'Expected real Chrome inspection to flag capsule_overlap.\n'
              'report=$report',
        );
      },
      skip: !canRun,
      timeout: const Timeout(Duration(seconds: 45)),
    );
  });
}
