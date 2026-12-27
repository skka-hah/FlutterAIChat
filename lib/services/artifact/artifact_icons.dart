import 'dart:convert';

import 'artifact_icon_data.dart';

/// Shared, offline action icons for visualizations and standalone applications.
abstract final class ArtifactIcons {
  /// Zero specificity lets authors size and align icons to their own controls.
  static const style = '''
<style>
:where(i[data-artifact-icon]:not([hidden])) {
  display: inline-flex;
  vertical-align: -.125em;
  width: 1em;
  height: 1em;
  flex-shrink: 0;
}
:where(i[data-artifact-icon] > svg) { pointer-events: none; }
:where(button, a[href]) :where(i[data-artifact-icon]) { pointer-events: none; }
</style>
''';

  /// Only the static catalog can supply SVG tags and attributes. The marker
  /// stays in place so updates keep its classes, listeners and button focus.
  /// A streaming host can also render an inert fragment before diffing it.
  static const script = '''
/*! lucide-static 0.577.0
$lucideLicense*/
(() => {
  const icons = new Map(Object.entries($lucideGeometry));
  const selector = 'i[data-lucide]';
  const templates = new Map();
  const mounted = new WeakMap();
  function shape(tag, attrs) {
    const node = document.createElementNS('http://www.w3.org/2000/svg', tag);
    for (const [key, value] of Object.entries(attrs)) node.setAttribute(key, value);
    return node;
  }
  function render(el) {
    if (el.namespaceURI !== 'http://www.w3.org/1999/xhtml') return;
    const name = el.getAttribute('data-lucide');
    const old = mounted.get(el);
    if (old) {
      if (old.svg.parentNode === el) {
        if (old.name === name) return;
        el.replaceChild(old.fallback, old.svg);
      }
      el.removeAttribute('data-artifact-icon');
      mounted.delete(el);
    }
    if (!icons.has(name) || el.firstElementChild) return;
    if (!templates.has(name)) {
      const svg = shape('svg', {
        viewBox:'0 0 24 24', width:'100%', height:'100%', fill:'none',
        stroke:'currentColor', 'stroke-width':2, 'stroke-linecap':'round',
        'stroke-linejoin':'round', 'aria-hidden':true, focusable:false
      });
      for (const [tag, attrs] of icons.get(name)) svg.appendChild(shape(tag, attrs));
      templates.set(name, svg);
    }
    const svg = templates.get(name).cloneNode(true);
    const fallback = document.createDocumentFragment();
    while (el.firstChild) fallback.appendChild(el.firstChild);
    mounted.set(el, {name, svg, fallback});
    el.setAttribute('data-artifact-icon', '');
    el.appendChild(svg);
  }
  function createIcons({root = document} = {}) {
    if (root.matches?.(selector)) render(root);
    root.querySelectorAll(selector).forEach(render);
  }
  // Authored scripts can refresh a subtree synchronously before measuring it.
  window.lucide = {createIcons};
  function start() {
    createIcons();
    new MutationObserver(records => {
      for (const change of records) {
        if (change.type === 'attributes') {
          if (change.target.localName === 'i') render(change.target);
          continue;
        }
        for (const node of change.addedNodes) {
          if (node.nodeType === 1 && !(node instanceof SVGElement)) createIcons({root: node});
        }
      }
    }).observe(document, {
      childList:true, subtree:true, attributeFilter:['data-lucide']
    });
  }
  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', start, {once:true});
  } else start();
})();
''';

  /// The authoring index and host renderer always use the same names.
  static final String guide =
      'Use icons sparingly. Use only listed Lucide names in plain HTML like '
      '<i data-lucide="camera">Camera</i> (optional short text fallback for '
      'unknown names, 1em, currentColor, automatic updates, no script needed). '
      'Keep icons consistent in size. Label icon-only buttons with aria-label. '
      'If no icon fits, use a short text label. Avoid emoji as interface icons '
      'or decoration. Preserve symbols and emoji that are actual content. '
      'Scope drawing styles and selectors to your own SVG. '
      'Exact names: ${(jsonDecode(lucideGeometry) as Map).keys.join(', ')}.';
}
