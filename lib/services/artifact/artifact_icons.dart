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
:where(i[data-artifact-label]:empty)::before {
  content: attr(data-artifact-label);
  font-style: normal;
}
</style>
''';

  /// Only the static catalog can supply SVG tags and attributes. The marker
  /// stays in place so updates keep its classes, listeners and button focus.
  /// A streaming host can also render an inert fragment before diffing it.
  static const script = '''
/*! lucide-static $lucideVersion
$lucideLicense*/
(() => {
  // Plain charts never allocate the icon tables. Keep loading synchronous
  // so authors can measure an icon in the same frame as createIcons().
  let icons, aliases;
  function loadCatalog() {
    icons = new Map(Object.entries($lucideGeometry));
    aliases = new Map(Object.entries($lucideAliases));
  }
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
    if (!icons) loadCatalog();
    const key = el.getAttribute('data-lucide')?.trim().toLowerCase();
    const name = aliases.get(key) || key;
    const old = mounted.get(el);
    if (old) {
      if (old.svg.parentNode === el) {
        if (old.name === name) return;
        el.replaceChild(old.fallback, old.svg);
      }
      el.removeAttribute('data-artifact-icon');
      mounted.delete(el);
    }
    el.removeAttribute('data-artifact-label');
    if (el.firstElementChild) return;
    if (!icons.has(name)) {
      // Keep authored fallback text. An otherwise blank labelled control can
      // display its own name instead of an unrelated or broken glyph.
      const control = el.closest('button[aria-label], a[aria-label]');
      if (key && control && !control.textContent.trim()) {
        el.setAttribute('data-artifact-label', control.getAttribute('aria-label'));
      }
      return;
    }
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
  const reactIcons = new Map();
  function toKebab(raw) {
    return raw
      .replace(/([a-z0-9])([A-Z])/g, '\$1-\$2')
      .replace(/([A-Z])([A-Z][a-z])/g, '\$1-\$2')
      .replace(/([a-zA-Z])(\\d)/g, (m, a, b, off, str) =>
        (a === 'x' || a === 'X') && off > 0 && /\\d/.test(str[off - 1])
          ? a + b
          : a + '-' + b)
      .replace(/(\\d)([A-Z])/g, '\$1-\$2')
      .toLowerCase();
  }
  function resolveReactIconName(raw) {
    if (typeof raw !== 'string' || !raw.trim()) return null;
    if (!icons) loadCatalog();
    const trimmed = raw.trim();
    const base = toKebab(trimmed);
    const candidates = [base];
    if (/\\d\\d/.test(base)) {
      candidates.push(base.replace(/(\\d)(?=\\d)/g, '\$1-'));
    }
    if (trimmed.length > 4 && trimmed.endsWith('Icon')) {
      candidates.push(toKebab(trimmed.slice(0, -4)));
    }
    if (trimmed.length > 6 && trimmed.startsWith('Lucide')) {
      candidates.push(toKebab(trimmed.slice(6)));
    }
    for (const key of candidates) {
      const resolved = aliases.get(key) || key;
      if (icons.has(resolved)) return resolved;
    }
    return null;
  }
  function getReactIcon(name) {
    const cacheKey = typeof name === 'string' ? name.trim() : '';
    if (reactIcons.has(cacheKey)) return reactIcons.get(cacheKey);
    const resolved = resolveReactIconName(cacheKey);
    const shapes = resolved ? icons.get(resolved) : null;
    function LucideIcon({
      size = 24,
      color = 'currentColor',
      strokeWidth = 2,
      className,
      style,
      ...rest
    } = {}) {
      const React = globalThis.React;
      if (!React || typeof React.createElement !== 'function') return null;
      const children = shapes
        ? shapes.map(([tag, attrs], idx) =>
            React.createElement(tag, { ...attrs, key: idx }))
        : [];
      return React.createElement(
        'svg',
        {
          viewBox: '0 0 24 24',
          width: size,
          height: size,
          fill: 'none',
          stroke: color,
          strokeWidth,
          strokeLinecap: 'round',
          strokeLinejoin: 'round',
          'aria-hidden': rest['aria-label'] ? undefined : true,
          className,
          style,
          ...rest,
        },
        ...children
      );
    }
    LucideIcon.displayName = cacheKey || 'LucideIcon';
    reactIcons.set(cacheKey, LucideIcon);
    return LucideIcon;
  }
  window.__artifactLucideReact = Object.freeze({ get: getReactIcon });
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

  /// Search terms and geometry stay local even for a full-library install.
  static const guide =
      'Use offline Lucide $lucideVersion icons sparingly: <i data-lucide="camera">Camera</i> '
      '(1em, currentColor, automatic updates). Use known kebab-case names directly. '
      'If unsure, pass icon_queries to this guide for exact names. Give icon-only '
      'buttons an aria-label and short fallback text inside i. Prefer text over '
      'a guessed icon. Avoid emoji for controls, status and decoration, including '
      'those made in JS. Preserve emoji in actual content. Scope SVG styles to your drawings.';
}
