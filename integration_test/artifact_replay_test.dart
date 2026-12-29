import 'dart:convert';
import 'dart:io';

import 'package:ai_chat/services/artifact/artifact_host_style_builder.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/widgets/chat_blocks/artifact_preview_surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

/// Manual Android replay. Place an actual saved create_visualization source at
/// files/visual-replay.html in the debug app's private storage before launch.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('replay a saved visual from streaming through interaction',
      (tester) async {
    final directory = await getApplicationSupportDirectory();
    final sample = File('${directory.path}/visual-replay.html');
    if (!await sample.exists()) {
      markTestSkipped('No manual sample at files/visual-replay.html');
      return;
    }
    final source = await sample.readAsString();
    expect(source.trim(), isNotEmpty);
    // Never mount the complete executable document before its inert preview.
    // Splitting by Unicode scalar keeps any emoji intact.
    final runes = source.runes.toList();
    String prefixAt(int step) =>
        String.fromCharCodes(runes, 0, (runes.length * step / 16).ceil());
    final text = ValueNotifier<String?>(prefixAt(1));
    addTearDown(text.dispose);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.fromSpec(AppThemeSpec.claude()),
      home: Scaffold(
        body: ListView(children: [
          Center(
            child: SizedBox(
              width: 320,
              child: ValueListenableBuilder<String?>(
                valueListenable: text,
                builder: (_, prefix, __) => ArtifactPreviewSurface(
                  artifactId: 'visual-replay',
                  sourcePath: 'visual-replay.html',
                  source: prefix ?? source,
                  isRuntimePreview: prefix != null,
                ),
              ),
            ),
          ),
        ]),
      ),
    ));

    // Keep one mounted surface, including the last complete-but-inert source.
    for (var step = 2; step <= 16; step++) {
      await tester.pump(const Duration(milliseconds: 220));
      text.value = prefixAt(step);
      await tester.pump();
    }
    await tester.pump(const Duration(milliseconds: 1200));
    final runtime = tester
        .widget<WebViewWidget>(find.byType(WebViewWidget))
        .platform
        .params
        .controller;
    final trailing = base64Encode(utf8.encode('$source\n '));
    final stable = await runtime.runJavaScriptReturningResult("""
      (() => {
        const root = document.getElementById('artifact-root');
        if (!root || !root.childElementCount || root.querySelector('script')) return false;
        const first = root.firstElementChild;
        const svg = root.querySelector('svg');
        const height = root.getBoundingClientRect().height;
        if (height <= 0) return false;
        // Extra trailing script bytes must not reset the existing scene.
        const outcome = window.__applyArtifactPayload__('$trailing');
        return outcome === 'success' && first === root.firstElementChild &&
          svg === root.querySelector('svg') && height === root.getBoundingClientRect().height;
      })()
    """);
    expect(stable, true, reason: 'The inert drawing was absent or restarted.');
    const measure = "document.getElementById('artifact-root')"
        ".getBoundingClientRect().height";
    final previewHeight =
        await runtime.runJavaScriptReturningResult(measure) as num;
    text.value = null;
    await tester.pump();

    final controller = await _waitForFinal(tester);
    final finalHeight =
        await controller.runJavaScriptReturningResult(measure) as num;
    debugPrint('Replay height in CSS pixels: $previewHeight -> $finalHeight');
    await controller.runJavaScript(_installProbe);
    final count = await controller
        .runJavaScriptReturningResult('window.replay.rangeCount') as int;
    await _check(tester, controller, 'layout');
    await _checkInitialActions(controller);
    expect(finalHeight, closeTo(previewHeight, 2),
        reason: 'Height changed when the final script took over.');
    for (var i = 0; i < count; i++) {
      for (final phase in ['initial', 'min', 'middle', 'max', 'restore']) {
        await controller.runJavaScript("window.replay.set($i, '$phase')");
        await _check(tester, controller, phase, index: i);
      }
    }
    final stages = await controller
        .runJavaScriptReturningResult('window.replay.stageCount') as int;
    debugPrint('Replay checking $count ranges and $stages stage buttons.');
    for (var i = 0; i < stages; i++) {
      await controller.runJavaScript('window.replay.select($i)');
      await _check(tester, controller, 'stage', index: i);
    }
    expect(find.byType(WebViewWidget), findsOneWidget);
  }, skip: !Platform.isAndroid);
}

/// Inspect the settled first state before any synthetic input changes it.
/// Android's evaluateJavascript returns JSON for the object produced here.
Future<void> _checkInitialActions(PlatformWebViewController controller) async {
  final raw = await controller.runJavaScriptReturningResult(r'''
    (() => {
      const visible = el => {
        const rect = el.getBoundingClientRect();
        if (!rect.width || !rect.height || getComputedStyle(el).visibility !== 'visible') return false;
        for (let node = el; node; node = node.parentElement) {
          if (+getComputedStyle(node).opacity === 0) return false;
        }
        return true;
      };
      const enabled = el => !el.matches(':disabled') &&
        !el.closest('[inert],[aria-disabled="true"]') &&
        getComputedStyle(el).pointerEvents !== 'none';
      const actions = 'button,[role="button"],input:is([type="button"],[type="submit"],[type="reset"],[type="image"])';
      // Measure effective text size after all SVG transforms. Small text
      // is a review signal, since decorative type can be intentionally small.
      let smallestLabel = null;
      for (const el of document.querySelectorAll('svg text, svg tspan')) {
        if (el.closest('defs,clipPath,mask,pattern,symbol,marker') || !visible(el)) continue;
        const m = el.getScreenCTM();
        if (!m) continue;
        const size = parseFloat(getComputedStyle(el).fontSize) * Math.hypot(m.c, m.d);
        if (size > 0 && (smallestLabel == null || size < smallestLabel)) smallestLabel = size;
      }
      const groups = new Map();
      let smallestTarget = null;
      for (const el of document.querySelectorAll(actions)) {
        if (!visible(el)) continue;
        const parent = el.parentElement;
        if (!groups.has(parent)) groups.set(parent, {visible: 0, enabled: 0, primary: 0});
        const group = groups.get(parent);
        group.visible++;
        if (enabled(el)) {
          group.enabled++;
          const rect = el.getBoundingClientRect();
          const side = Math.min(rect.width, rect.height);
          if (smallestTarget == null || side < smallestTarget) smallestTarget = side;
        }
        if (el.dataset.variant === 'primary') group.primary++;
      }
      const result = {groups: [...groups.values()], smallestTarget, smallestLabel};
      if (!groups.size || result.groups.some(group => group.enabled)) return result;
      const available = selector => [...document.querySelectorAll(selector)].some(el =>
        !el.closest(actions) && !el.readOnly && visible(el) && enabled(el));
      if (available('input,select,textarea,summary,[contenteditable="true"],[role="slider"],[role="switch"],[role="radio"],[role="checkbox"]')) {
        return result;
      }
      // A listener registered with addEventListener cannot be enumerated here.
      // Never assume the drawing is inert or click arbitrary scene elements.
      result.possibleScene = available('svg,canvas,[draggable="true"],[tabindex],[onclick],[onpointerdown],[ontouchstart],[onmousedown]');
      return result;
    })()
  ''');
  final report = jsonDecode(raw.toString()) as Map<String, dynamic>;
  final smallestLabel = report['smallestLabel'] as num?;
  if (smallestLabel != null &&
      smallestLabel < ArtifactHostStyleBuilder.labelFontSize) {
    debugPrint('Replay warning: smallest SVG text is '
        '${smallestLabel.toStringAsFixed(1)} CSS px after scaling.');
  }
  final groups = report['groups'] as List;
  if (groups.isEmpty) return;
  debugPrint('Replay initial button groups $groups');
  final shortestSide = report['smallestTarget'] as num?;
  if (shortestSide != null) {
    expect(shortestSide,
        greaterThanOrEqualTo(ArtifactHostStyleBuilder.touchTarget),
        reason: 'Visible buttons must meet the minimum touch target size.');
  }
  if (!report.containsKey('possibleScene')) return;
  const issue =
      'All visible buttons start disabled with no other enabled controls.';
  if (report['possibleScene'] == true) {
    debugPrint(
        'Replay warning: $issue Check direct scene interaction manually.');
    return;
  }
  debugPrint('Replay failed (initial actions) $issue');
  fail(issue);
}

Future<PlatformWebViewController> _waitForFinal(WidgetTester tester) async {
  final views = find.byType(WebViewWidget);
  for (var i = 0; i < 150; i++) {
    await tester.pump(const Duration(milliseconds: 100));
    if (views.evaluate().length != 1) continue;
    final controller =
        tester.widget<WebViewWidget>(views).platform.params.controller;
    final ready = await controller.runJavaScriptReturningResult('''
      document.readyState === 'complete' && document.body.childElementCount > 0 &&
      typeof window.__artifactHeight__ === 'function' &&
      typeof window.__applyArtifactSource__ === 'undefined'
    ''');
    if (ready == true) return controller;
  }
  fail(
      'Final document never took over. Mounted WebViews: ${views.evaluate().length}.');
}

Future<void> _check(
    WidgetTester tester, PlatformWebViewController controller, String phase,
    {int index = -1}) async {
  // Keep DOM snapshots in the WebView. Return only a diagnostic, never source.
  for (var poll = 0; poll < 16; poll++) {
    await tester.pump(Duration(milliseconds: poll == 0 ? 320 : 100));
    final raw = await controller.runJavaScriptReturningResult(
        "window.replay.check($index, '$phase', ${ArtifactHostStyleBuilder.touchTarget})");
    final result = jsonDecode(raw.toString());
    if (result == 'settling') continue;
    if (result != 'ok') {
      // A standalone Android debug run can omit the test runner's stack trace.
      final where = index < 0 ? phase : '$phase, control $index';
      debugPrint('Replay failed ($where) $result');
      fail('Replay failed ($where) $result');
    }
    return;
  }
  fail('The drawing did not settle for control $index during $phase.');
}

// Installed only on the final document. Observe errors during interaction and
// compare the actual visible content, not the range value or serialized HTML.
const _installProbe = r'''
(() => {
  const ranges = [...document.querySelectorAll('input[type="range"]:enabled')]
      .filter(s => s.getClientRects().length);
  // Only an explicit radio group promises mutually exclusive selection.
  // Independent toggles and actions need their own interaction tests.
  const stages = [];
  for (const group of document.querySelectorAll('[role=radiogroup]')) {
    const buttons = [...group.querySelectorAll('button[role=radio]:enabled')]
        .filter(b => b.closest('[role=radiogroup]') === group && b.getClientRects().length);
    const active = buttons.find(b => b.getAttribute('aria-checked') === 'true');
    if (!active) continue;
    // Restore the original selection after exercising each option.
    stages.push(...buttons.filter(b => b !== active), active);
  }
  let initial, minimum, last;
  const rounded = n => Math.round(n * 100) / 100;
  const geometry = value => value?.replace(
    /-?(?:\d*\.)?\d+(?:e[+-]?\d+)?/gi, n => rounded(Number(n)));
  // Arbitrary art can deliberately bleed beyond the viewport. Check
  // syntactic validity and readability without inferring a shape's role.
  function drawingIssue() {
    // Invalid arc data can leave an empty path without throwing a JS error.
    if (CSS.supports('d', 'path("M0 0L1 1")')) {
      for (const path of document.querySelectorAll('svg path[d]')) {
        const d = path.getAttribute('d').trim().replace(/\s+/g, ' ');
        if (d && !CSS.supports('d', 'path(' + JSON.stringify(d) + ')')) {
          return 'Invalid SVG path data at path ' + (path.id || 'without id');
        }
      }
    }
    for (const el of document.querySelectorAll('svg text')) {
      if (el.closest('defs,clipPath,mask,symbol,marker,pattern,[clip-path],[mask]') ||
          el.closest('[data-label-layout="fixed"]') || el.querySelector('textPath') ||
          el.checkVisibility?.({checkOpacity:true,checkVisibilityCSS:true}) === false) continue;
      const svg = el.ownerSVGElement;
      if (!svg) continue;
      const frame = getComputedStyle(svg);
      if (frame.overflow === 'visible') continue;
      const style = getComputedStyle(el);
      if (style.visibility !== 'visible' || +style.opacity === 0) continue;
      const b = el.getBoundingClientRect();
      if (!b.width || !b.height) continue;
      const v = svg.getBoundingClientRect();
      const margin = frame.overflow === 'clip' ? parseFloat(frame.overflowClipMargin) || 0 : 0;
      const overflow = Math.max(v.left-b.left, b.right-v.right, v.top-b.top, b.bottom-v.bottom);
      if (overflow > margin + 1) {
        return 'Text clipped by SVG at ' + Math.round(b.x-v.x) + ',' + Math.round(b.y-v.y);
      }
    }
    return null;
  }
  function drawing() {
    const marks = [...document.querySelectorAll(
      'svg :is(path,circle,line,rect,ellipse,polyline,polygon,text,image,use)'
    )].filter(el => !el.closest('defs,clipPath,mask,symbol')).map(el => {
      const style = getComputedStyle(el);
      if (style.display === 'none' || style.visibility === 'hidden') return null;
      const rect = el.getBoundingClientRect();
      return [rounded(rect.x), rounded(rect.y), rounded(rect.width),
        rounded(rect.height), style.fill, style.stroke, style.opacity,
        geometry(el.getAttribute('d')), geometry(el.getAttribute('points')),
        el.textContent];
    });
    return JSON.stringify([document.body.innerText, marks]);
  }
  window.replay = {
    rangeCount: ranges.length,
    stageCount: stages.length,
    select(i) {
      last = null;
      stages[i].click();
    },
    set(i, phase) {
      last = null;
      const s = ranges[i];
      if (phase === 'initial') {
        initial = {value: s.value, top: s.getBoundingClientRect().top};
        return;
      }
      s.value = phase === 'min' ? (s.min || '0') :
                phase === 'middle' ? String((+(s.min || 0) + +(s.max || 100)) / 2) :
                phase === 'max' ? (s.max || '100') : initial.value;
      s.dispatchEvent(new Event('input', {bubbles: true}));
    },
    check(i, phase, minTarget) {
      const error = window.__artifactScriptIssue__;
      if (error) return 'JavaScript ' + error.kind + ' at ' + error.line + ':' + error.column;
      const overflow = document.documentElement.scrollWidth - innerWidth;
      if (overflow > 1) return 'Horizontal overflow in CSS px: ' + overflow;
      const issue = drawingIssue();
      if (issue) return issue;
      if (phase === 'layout') return 'ok';
      const current = drawing();
      if (last !== current) { last = current; return 'settling'; }
      if (phase === 'stage') {
        const button = stages[i];
        if (!button.isConnected) return 'Stage button was removed during an update';
        if (button.getAttribute('aria-checked') !== 'true')
          return 'Tapped stage did not become selected';
        const rect = button.getBoundingClientRect();
        if (rect.width < minTarget || rect.height < minTarget)
          return 'Stage button is smaller than ' + minTarget + ' CSS pixels';
        return 'ok';
      }
      const s = ranges[i];
      if (!s.isConnected) return 'Range was removed during an update';
      const shift = s.getBoundingClientRect().top - initial.top;
      if (Math.abs(shift) > 2) return 'Vertical range shift in CSS px: ' + shift;
      if (phase === 'initial') initial.drawing = current;
      if (phase === 'min') minimum = current;
      if (phase === 'max' && current === minimum)
        return 'Neither visible text nor SVG changed between the endpoints';
      if (phase === 'restore' && (s.value !== initial.value || current !== initial.drawing))
        return 'The initial value did not restore the drawing and text';
      return 'ok';
    }
  };
})()
''';
