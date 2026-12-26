import 'dart:convert';

import 'package:ai_chat/widgets/chat_blocks/artifact_preview_surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:webview_flutter/webview_flutter.dart';

const _drawing = '''
<svg viewBox="0 0 320 200" width="100%" font-size="14">
  <g transform="translate(70 20) scale(.8)">
    <text id="edge" style="font-weight:500;" x="300" y="24" transform="rotate(-5 300 24)">Right edge</text>
  </g>
  <text x="-10" y="3">Left edge</text>
  <text x="160" y="201">Bottom</text>
  <text x="110" y="100">First</text>
  <text id="moving" x="110" y="100">Second</text>
  <text data-label-layout="fixed" x="-8" y="55">Fixed</text>
  <text style="translate: 5px" x="-20" y="75">Custom</text>
</svg>''';

// Test the painted positions in the platform WebView, including the native
// font and the matrix of the scaled parent. Anchor attributes stay untouched.
const _fits = r'''
  (() => {
    const svg = document.querySelector('svg');
    const edge = document.getElementById('edge');
    if (!edge || edge.getAttribute('x') !== '300' ||
        edge.getAttribute('transform') !== 'rotate(-5 300 24)' ||
        svg.querySelector('[data-label-layout]').style.translate ||
        svg.lastElementChild.style.translate !== '5px') return false;
    const frame = svg.getBoundingClientRect(), seen = [];
    for (const el of svg.querySelectorAll('text')) {
      if (el.hasAttribute('data-label-layout') || el === svg.lastElementChild) continue;
      const b = el.getBoundingClientRect();
      if (!b.width || !b.height || b.left < frame.left || b.right > frame.right ||
          b.top < frame.top || b.bottom > frame.bottom) return false;
      if (seen.some(a => a.right > b.left && b.right > a.left &&
          a.bottom > b.top && b.bottom > a.top)) return false;
      seen.push(b);
    }
    return seen.length === 5;
  })()
''';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('SVG labels fit streamed and interactive drawings without drift',
      (tester) async {
    final controller = WebViewController();
    await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
    await tester.pumpWidget(MaterialApp(
      home: SizedBox(width: 320, child: WebViewWidget(controller: controller)),
    ));

    Future<void> waitFor(String condition) async {
      for (var i = 0; i < 100; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        if (await controller.runJavaScriptReturningResult(condition) == true) {
          return;
        }
      }
      final boxes = await controller.runJavaScriptReturningResult(r'''
        [...document.querySelectorAll('svg > text')].map(el => {
          const {x,y,width,height} = el.getBoundingClientRect();
          return [el.id,el.style.translate,x,y,width,height];
        })
      ''');
      fail('WebView did not reach expected state $condition. Boxes $boxes');
    }

    await controller.loadHtmlString(
      buildArtifactPreviewDocument(initialMarkup: _drawing),
    );
    await waitFor(
        "document.readyState === 'complete' && !!document.querySelector('#edge')");
    expect(await controller.runJavaScriptReturningResult(_fits), true);
    await controller.runJavaScript('''
      window.previousEdge = document.getElementById('edge');
      window.__applyArtifactSource__(${jsonEncode('$_drawing<p>More</p>')});
    ''');
    expect(
        await controller.runJavaScriptReturningResult(
          "window.previousEdge === document.getElementById('edge') && !!document.querySelector('p')",
        ),
        true);
    expect(await controller.runJavaScriptReturningResult(_fits), true);

    await controller
        .loadHtmlString(buildFinalArtifactPreviewDocument(_drawing));
    await waitFor(
        "document.readyState === 'complete' && !window.__applyArtifactSource__ && !!document.querySelector('#edge')");
    expect(await controller.runJavaScriptReturningResult(_fits), true);
    await tester.pump(const Duration(milliseconds: 200));
    await controller.runJavaScript('''
      window.label = document.getElementById('moving');
      window.initialBox = window.label.getBoundingClientRect();
      window.label.setAttribute('x', '220');
    ''');
    await waitFor("window.label.style.translate === ''");
    await controller.runJavaScript("window.label.setAttribute('x', '110')");
    await waitFor("window.label.style.translate !== ''");
    // Compare pixels instead of CSS serialization, which can change with
    // sub-pixel rounding when the platform WebView finishes its layout.
    final drift = await controller.runJavaScriptReturningResult(r'''
      (() => {
        const box = window.label.getBoundingClientRect();
        return Math.hypot(box.x - window.initialBox.x, box.y - window.initialBox.y);
      })()
    ''');
    expect(drift, lessThan(.5));
    expect(await controller.runJavaScriptReturningResult(_fits), true);

    // A later fixed label reserves its own box. Invisible elements do not
    // consume the layout budget. Two paint passes must remain superimposed.
    await controller.runJavaScript(r'''
      document.querySelector('svg').innerHTML =
        '<g display="none">' + '<text x="8" y="12">Hidden</text>'.repeat(150) + '</g>' +
        '<text id="auto" x="120" y="80">Auto</text>' +
        '<text data-label-layout="fixed" x="120" y="80">Keep</text>' +
        '<text x="305" y="122" stroke="black">Layer</text>' +
        '<text x="305" y="122" fill="white">Layer</text>' +
        '<text id="resize" x="265" y="175" style="font-size:10px">Size</text>';
    ''');
    await waitFor(r'''
      (() => {
        const [auto,fixed,a,b,resize] = document.querySelectorAll('svg > text');
        const rect = el => el.getBoundingClientRect();
        return !!auto.style.translate && !fixed.style.translate &&
          !!a.style.translate && Math.abs(rect(a).x-rect(b).x) < .5 &&
          Math.abs(rect(a).y-rect(b).y) < .5 && !resize.style.translate;
      })()
    ''');
    await controller.runJavaScript(
        "document.getElementById('resize').style.fontSize = '38px'");
    await waitFor(r'''
      (() => {
        const el = document.getElementById('resize');
        return !!el.style.translate && el.getBoundingClientRect().right <=
          el.ownerSVGElement.getBoundingClientRect().right;
      })()
    ''');
  });
}
