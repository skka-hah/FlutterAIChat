import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/widgets/chat_blocks/artifact_preview_surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:webview_flutter/webview_flutter.dart';

import 'fixtures/artifact_mobile_examples.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('host controls and cancellable motion work without a template',
      (tester) async {
    const source = '''
<button data-variant="primary" id="go">Start</button>
<button data-variant="quiet" id="reset">Reset</button>
<div role="radiogroup" id="choices">
  <button role="radio" aria-checked="true">Low</button>
  <button role="radio" aria-checked="false">High</button>
</div>
<script>
  const group = document.getElementById('choices');
  const start = document.getElementById('go');
  const initialWidth = group.clientWidth;
  let cancelled = false, finished = 0, last = -1;
  const stop = window.artifactMotion(400, () => {}, () => cancelled = true);
  stop();
  window.artifactMotion(200, t => last = t, () => finished++);
</script>
''';
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.fromSpec(AppThemeSpec.claude()),
      home: const Scaffold(
        body: SizedBox(
          width: 300,
          child: ArtifactPreviewSurface(
            artifactId: 'actions',
            sourcePath: 'test://actions',
            source: source,
          ),
        ),
      ),
    ));
    final finder = find.byType(WebViewWidget);
    for (var i = 0; i < 100 && finder.evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    final controller =
        tester.widget<WebViewWidget>(finder).platform.params.controller;
    for (var i = 0; i < 100; i++) {
      if (await controller.runJavaScriptReturningResult(
            "typeof finished !== 'undefined' && finished === 1 && !!group.dataset.artifactMarker",
          ) ==
          true) {
        break;
      }
      await tester.pump(const Duration(milliseconds: 100));
    }
    await controller.runJavaScript('''
      group.children[0].setAttribute('aria-checked', 'false');
      group.children[1].setAttribute('aria-checked', 'true');
    ''');
    await tester.pump(const Duration(milliseconds: 500));
    expect(await controller.runJavaScriptReturningResult('''
        (() => {
          const reset = document.getElementById('reset');
          const marker = parseFloat(group.style.getPropertyValue('--choice-x'));
          const steps = [];
          document.documentElement.dataset.artifactReducedMotion = 'true';
          window.artifactMotion(400, t => steps.push(t), () => steps.push('end'));
          return initialWidth > 0 && initialWidth < 320 && finished === 1 &&
            !cancelled && last === 1 && steps.join(',') === '1,end' &&
            marker === group.children[1].offsetLeft &&
            start.offsetHeight >= 44 && reset.offsetHeight >= 44 &&
            getComputedStyle(start).backgroundColor !== getComputedStyle(reset).backgroundColor;
        })()
        '''), true);
  });

  testWidgets(
      'native and styled controls respond repeatedly in a narrow WebView',
      (tester) async {
    expect(artifactMobileExamples, hasLength(3));
    for (final spec in [AppThemeSpec.claude(), AppThemeSpec.olivePaper()]) {
      for (final (index, source) in artifactMobileExamples.indexed) {
        await tester.pumpWidget(MaterialApp(
          key: ValueKey((spec.id, index)),
          theme: AppTheme.fromSpec(spec),
          home: Scaffold(
            body: ListView(children: [
              Center(
                child: SizedBox(
                  width: 300,
                  child: ArtifactPreviewSurface(
                    artifactId: 'example-$index',
                    sourcePath: 'test://example-$index',
                    source: source,
                  ),
                ),
              ),
            ]),
          ),
        ));
        final finder = find.byType(WebViewWidget);
        for (var i = 0; i < 100 && finder.evaluate().isEmpty; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        final controller =
            tester.widget<WebViewWidget>(finder).platform.params.controller;
        for (var i = 0; i < 100; i++) {
          // A new WKWebView may finish loading before its first layout.
          final ready = await controller.runJavaScriptReturningResult(
            "document.readyState === 'complete' && window.innerWidth > 0 && "
            "!!document.querySelector('input[type=range]')",
          );
          if (ready == true) break;
          await tester.pump(const Duration(milliseconds: 100));
        }
        final passed = await controller.runJavaScriptReturningResult('''
        (() => {
          const slider = document.querySelector('input[type=range]');
          const output = document.querySelector('output');
          const buttons = document.querySelectorAll('button');
          const initial = output.value, initialValue = slider.value;
          const bounds = slider.getBoundingClientRect();
          const presets = Array.from(buttons, b => b.getBoundingClientRect());
          const center = bounds.left + bounds.width / 2;
          const press = (type, clientX = center) => slider.dispatchEvent(new PointerEvent(type, {
            bubbles: true, pointerId: 7, pointerType: 'touch', isPrimary: true, clientX
          }));
          for (const end of ['pointercancel', 'pointerup', 'lostpointercapture']) {
            press('pointerdown');
            if (!slider.hasAttribute('data-artifact-drag')) return false;
            press(end, end === 'pointerup' ? center : bounds.right);
            if (slider.hasAttribute('data-artifact-drag') || slider.value !== initialValue) return false;
          }
          // A coalesced native drag may deliver down and up with no final move.
          for (const [edge, value] of [[bounds.left, slider.min], [bounds.right, slider.max]]) {
            press('pointerdown');
            press('pointerup', edge);
            if (slider.value !== value || output.value === initial) return false;
          }
          const fits = () => document.documentElement.scrollWidth <= innerWidth &&
            Math.abs(slider.getBoundingClientRect().top - bounds.top) < 1 &&
            Array.from(buttons).every((button, i) => {
              const rect = button.getBoundingClientRect();
              return Math.abs(rect.top - presets[i].top) < 1 &&
                Math.abs(rect.width - presets[i].width) < 1;
            });
          // Android WebView can report innerWidth as 301 for a 301.33 CSS px
          // viewport. Measure both gutters in the slider's fractional units.
          const viewport = document.documentElement.getBoundingClientRect();
          if (bounds.left - viewport.left < 16 || viewport.right - bounds.right < 16) return false;
          if (!fits() || bounds.height < 44 ||
              Array.from(buttons).some(b => b.offsetHeight < 44 || b.offsetWidth < 44)) return false;
          const change = n => {
            slider.value = n;
            slider.dispatchEvent(new Event('input', {bubbles: true}));
          };
          if (slider.id === 'scale') {
            for (const k of [1, 1.95, 2]) {
              change(k);
              const transform = document.querySelector('#shape').getAttribute('transform');
              if (transform !== 'scale(' + k + ')' || !fits()) return false;
              if (output.value !== '面积 × ' + Number((k*k).toFixed(4))) return false;
            }
          } else if (slider.id === 'tilt') {
            const left = document.querySelector('#fixedMark');
            const right = document.querySelector('#movingMark');
            const frame = document.querySelector('svg').getBoundingClientRect();
            for (const a of [-18, 0, 18]) {
              change(a);
              if (output.value !== a + '°' || !fits()) return false;
              const l = left.getBoundingClientRect(), r = right.getBoundingClientRect();
              if (Math.sign(r.y - l.y) !== Math.sign(a)) return false;
              for (const mark of [l, r]) {
                if (mark.left < frame.left || mark.right > frame.right ||
                    mark.top < frame.top || mark.bottom > frame.bottom) return false;
              }
            }
          } else {
            for (const angle of [0, 45, 270, 360]) {
              change(angle);
              const height = Math.sin(angle * Math.PI / 180);
              if (!output.value.includes(height.toFixed(2).replace('-0.00', '0.00'))) return false;
              if (Math.abs(document.querySelector('#point').cy.baseVal.value - (66 - height * 48)) > .01) return false;
              if (!fits()) return false;
            }
          }
          Array.from(buttons).find(b => b.value === initialValue).click();
          const selected = document.querySelector('button[aria-pressed=true]');
          const other = document.querySelector('button[aria-pressed=false]');
          return fits() && slider.value === initialValue && output.value === initial &&
            selected.value === initialValue && getComputedStyle(selected).backgroundColor
              !== getComputedStyle(other).backgroundColor;
        })()
      ''');
        expect(passed, true, reason: '${spec.id} example $index');
      }
    }
  });
}
