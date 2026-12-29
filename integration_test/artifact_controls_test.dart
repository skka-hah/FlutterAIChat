import 'package:ai_chat/services/artifact/artifact_host_style_builder.dart';
import 'package:ai_chat/services/artifact/artifact_theme_token_mapper.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/widgets/chat_blocks/artifact_preview_surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:webview_flutter/webview_flutter.dart';

// A target owns interaction. Its content can be any size or shape.
const _source = r'''
<style>
  .actions {display:flex; flex-wrap:wrap; gap:6px}
  .sample {display:block; margin:auto; width:13px; height:8px; background:var(--app-artifact-chart-2)}
  .custom {width:68px; height:52px; background:var(--app-artifact-chart-1)}
  .form-fields {display:grid; gap:6px}
</style>
<div class="actions">
  <button id="target" aria-label="Sample" data-variant="quiet"><span class="sample"></span></button>
  <button id="custom" class="custom">A</button>
  <button id="default">B</button>
</div>
<button id="long">A very long action label that needs multiple lines in a narrow space and should remain fully visible</button>
<div class="viz-controls" style="display:grid;grid-template-columns:1fr 1fr">
  <button aria-pressed="true">Toggle</button><button>Action</button>
</div>
<div role="radiogroup" style="display:grid;grid-template-columns:1fr 1fr">
  <button role="radio" aria-checked="true">First</button>
  <button role="radio" aria-checked="false">Second</button>
</div>
<div class="viz"><output class="viz-readout">&amp;lt;</output></div>
<div class="form-fields">
  <label for="count">Count</label><input id="count" type="number" value="12">
  <label for="unit">Unit</label><select id="unit"><option>minutes</option></select>
  <label for="notes">Notes</label><textarea id="notes" rows="2">A short note</textarea>
</div>
<label for="level">Level</label><input id="level" type="range" min="0" max="10" value="3">
''';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('control geometry is shared by streaming and interactive HTML',
      (tester) async {
    final controller = WebViewController();
    await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
    await tester.pumpWidget(MaterialApp(
      home: Center(
        child:
            SizedBox(width: 300, child: WebViewWidget(controller: controller)),
      ),
    ));
    final variables = ArtifactThemeTokenMapper.fromSpec(AppThemeSpec.claude());
    for (final preview in [true, false]) {
      await controller.loadHtmlString(preview
          ? buildArtifactPreviewDocument(
              initialMarkup: _source,
              hostCssVariables: variables,
            )
          : buildFinalArtifactPreviewDocument(
              _source,
              hostCssVariables: variables,
            ));
      final ready = """
        document.readyState === 'complete' && !!document.getElementById('target') &&
        !!window.__applyArtifactSource__ === $preview
      """;
      for (var i = 0; i < 100; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        if (await controller.runJavaScriptReturningResult(ready) == true) break;
      }
      expect(await controller.runJavaScriptReturningResult(ready), true);
      expect(await controller.runJavaScriptReturningResult('''
        (() => {
          const target = document.getElementById('target');
          const sample = target.firstElementChild;
          const custom = document.getElementById('custom');
          const ordinary = document.getElementById('default');
          const long = document.getElementById('long');
          const mixed = document.querySelector('.viz-controls');
          const choice = document.querySelector('[role=radiogroup]');
          const count = document.getElementById('count');
          const unit = document.getElementById('unit');
          const notes = document.getElementById('notes');
          const level = document.getElementById('level');
          const rangeBounds = level.getBoundingClientRect();
          const rootBounds = document.getElementById('artifact-root').getBoundingClientRect();
          const min = ${ArtifactHostStyleBuilder.touchTarget};
          const fits = b => b.offsetWidth >= min && b.offsetHeight >= min;
          const rect = target.getBoundingClientRect();
          const hit = document.elementFromPoint(rect.left + 3, rect.top + 12);
          return fits(target) && fits(ordinary) && fits(long) &&
            [count, unit, notes, level].every(fits) &&
            count.value === '12' && unit.value === 'minutes' &&
            notes.value === 'A short note' && level.value === '3' &&
            rangeBounds.left > rootBounds.left && rangeBounds.right < rootBounds.right &&
            getComputedStyle(level).touchAction === 'pan-y' &&
            getComputedStyle(mixed).display === 'grid' &&
            getComputedStyle(choice).display === 'grid' &&
            !choice.hasAttribute('data-artifact-marker') &&
            document.querySelector('output').value === '&lt;' &&
            hit === target && sample.offsetWidth === 13 && sample.offsetHeight === 8 &&
            custom.offsetWidth === 68 && custom.offsetHeight === 52 &&
            long.scrollWidth <= long.clientWidth + 1 &&
            long.scrollHeight <= long.clientHeight + 1 &&
            document.documentElement.scrollWidth <= innerWidth + 1;
        })()
      '''), true, reason: 'streaming preview = $preview');
    }
    expect(await controller.runJavaScriptReturningResult(r'''
      (() => {
        const target = document.getElementById('target');
        let clicks = 0;
        target.onclick = () => clicks++;
        target.firstElementChild.style.width = '20px';
        target.firstElementChild.click();
        return clicks === 1 && target.firstElementChild.offsetWidth === 20 &&
          target.offsetWidth === document.getElementById('default').offsetWidth;
      })()
    '''), true);
  });

  testWidgets('WebView captures script errors before document ready',
      (tester) async {
    final controller = WebViewController();
    await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
    await tester.pumpWidget(MaterialApp(
      home: WebViewWidget(controller: controller),
    ));
    final events = <String>[];
    await controller.addJavaScriptChannel('ArtifactRenderState',
        onMessageReceived: (message) => events.add(message.message));
    await controller.loadHtmlString(buildFinalArtifactPreviewDocument(
        '<p>Example</p><script>const invalid = ;</script>'));
    const captured = '''
      document.readyState === 'complete' &&
      window.__artifactScriptIssue__?.kind === 'syntax' &&
      window.__artifactScriptIssue__.line > 0 &&
      Object.keys(window.__artifactScriptIssue__).sort().join() === 'column,kind,line'
    ''';
    for (var i = 0; i < 100; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      if (await controller.runJavaScriptReturningResult(captured) == true &&
          events.isNotEmpty) {
        expect(events.single, contains('"event":"script_issue"'));
        expect(events.single, contains('"kind":"syntax"'));
        expect(events.single, isNot(contains('invalid')));
        return;
      }
    }
    fail('Expected a syntax diagnostic with only category and position');
  });

  testWidgets('diagnosing an inline runtime error never replays the script',
      (tester) async {
    final controller = WebViewController();
    await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
    await tester.pumpWidget(MaterialApp(
      home: WebViewWidget(controller: controller),
    ));
    await controller.loadHtmlString(buildFinalArtifactPreviewDocument('''
      <script>
        window.runs = (window.runs || 0) + 1;
        throw new Error('private');
      </script>
    '''));
    for (var i = 0; i < 100; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      if (await controller.runJavaScriptReturningResult(
              "document.readyState === 'complete' && !!window.__artifactScriptIssue__") ==
          true) {
        break;
      }
    }
    expect(await controller.runJavaScriptReturningResult('window.runs'), 1);
    expect(
        await controller.runJavaScriptReturningResult(
            "window.__artifactScriptIssue__.kind === 'runtime' && "
            "!JSON.stringify(window.__artifactScriptIssue__).includes('private')"),
        true);
  });
}
