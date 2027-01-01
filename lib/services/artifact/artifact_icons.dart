import 'dart:convert';

import 'artifact_icon_data.dart';

/// Shared, offline action icons for visualizations and standalone applications.
abstract final class ArtifactIcons {
  static final Map<String, Object?> _geometryCatalog =
      (jsonDecode(lucideGeometry) as Map<String, dynamic>);
  static final Map<String, String> _aliasCatalog =
      (jsonDecode(lucideAliases) as Map<String, dynamic>)
          .cast<String, String>();

  static final _dataLucideAttrPattern = RegExp(
    r'''data-lucide\s*=\s*(?:"([^"]*)"|'([^']*)'|([A-Za-z0-9_-]+))''',
    caseSensitive: false,
  );
  static final _reactRuntimeGetPattern = RegExp(
    r'''(?:__artifactRuntimeLucide|__artifactLucideReact)\.get\(\s*["']([A-Za-z0-9_-]+)["']\s*\)''',
  );
  static final _lucideReactImportPattern = RegExp(
    r'''import\s*\{([^}]+)\}\s*from\s*["']lucide-react["']''',
  );
  static final _lucideIconsDotPattern = RegExp(
    r'''lucide\.icons\.([A-Za-z0-9_]+)''',
  );
  static final _lucideIconsBracketPattern = RegExp(
    r'''lucide\.icons\[\s*["']([A-Za-z0-9_-]+)["']\s*\]''',
  );
  static final _datasetLucideLiteralPattern = RegExp(
    r'''\.lucide\s*=\s*["']([A-Za-z0-9_-]+)["']''',
  );
  static final _setAttrLucideLiteralPattern = RegExp(
    r'''setAttribute\(\s*["']data-lucide["']\s*,\s*["']([A-Za-z0-9_-]+)["']\s*\)''',
  );
  static final _dynamicLucideUsagePattern = RegExp(
    r'''dataset\.lucide|setAttribute\(\s*["']data-lucide["']|data-lucide\s*=\s*(?:["'][^"']*\$\{|["']\s*\+)|lucide\.createIcons''',
    caseSensitive: false,
  );
  static final _quotedTokenPattern = RegExp(
    r'''["']([a-z][a-z0-9-]{0,40})["']''',
  );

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

  static String _toKebab(String raw) {
    var result = raw
        .replaceAllMapped(
            RegExp(r'([a-z0-9])([A-Z])'), (m) => '${m[1]}-${m[2]}')
        .replaceAllMapped(
            RegExp(r'([A-Z])([A-Z][a-z])'), (m) => '${m[1]}-${m[2]}');
    result = result.replaceAllMapped(RegExp(r'([a-zA-Z])(\d)'), (m) {
      final a = m[1]!;
      final b = m[2]!;
      final off = m.start;
      if ((a == 'x' || a == 'X') &&
          off > 0 &&
          RegExp(r'\d').hasMatch(result[off - 1])) {
        return '$a$b';
      }
      return '$a-$b';
    });
    result = result.replaceAllMapped(
        RegExp(r'(\d)([A-Z])'), (m) => '${m[1]}-${m[2]}');
    return result.toLowerCase();
  }

  static ({String canonical, String? alias})? _resolveCandidate(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final lower = trimmed.toLowerCase();
    final base = _toKebab(trimmed);
    final candidates = <String>[
      lower,
      if (base != lower) base,
    ];
    if (RegExp(r'\d\d').hasMatch(base)) {
      candidates.add(
        base.replaceAllMapped(RegExp(r'(\d)(?=\d)'), (m) => '${m[1]}-'),
      );
    }
    if (trimmed.length > 4 && trimmed.endsWith('Icon')) {
      candidates.add(_toKebab(trimmed.substring(0, trimmed.length - 4)));
    }
    if (trimmed.length > 6 && trimmed.startsWith('Lucide')) {
      candidates.add(_toKebab(trimmed.substring(6)));
    }
    for (final key in candidates) {
      final aliasTarget = _aliasCatalog[key];
      if (aliasTarget != null && _geometryCatalog.containsKey(aliasTarget)) {
        return (canonical: aliasTarget, alias: key);
      }
      if (_geometryCatalog.containsKey(key)) {
        return (canonical: key, alias: null);
      }
    }
    return null;
  }

  /// Extracts canonical Lucide icon names and aliases referenced by [source].
  static ({
    Set<String> canonical,
    Map<String, String> aliases,
    bool hasDataLucide,
  }) extractReferencedIcons(String source) {
    final canonical = <String>{};
    final aliases = <String, String>{};
    if (source.isEmpty) {
      return (canonical: canonical, aliases: aliases, hasDataLucide: false);
    }

    void addCandidate(String? raw) {
      if (raw == null || raw.isEmpty) return;
      final resolved = _resolveCandidate(raw);
      if (resolved == null) return;
      canonical.add(resolved.canonical);
      if (resolved.alias != null) {
        aliases[resolved.alias!] = resolved.canonical;
      }
    }

    var hasDataLucide = false;
    for (final match in _dataLucideAttrPattern.allMatches(source)) {
      hasDataLucide = true;
      addCandidate(match[1] ?? match[2] ?? match[3]);
    }
    for (final match in _reactRuntimeGetPattern.allMatches(source)) {
      addCandidate(match[1]);
    }
    for (final match in _lucideReactImportPattern.allMatches(source)) {
      final specifiers = match[1] ?? '';
      for (final part in specifiers.split(',')) {
        final cleaned = part.trim();
        if (cleaned.isEmpty) continue;
        final imported = cleaned.split(RegExp(r'\s+as\s+')).first.trim();
        addCandidate(imported);
      }
    }
    for (final match in _lucideIconsDotPattern.allMatches(source)) {
      addCandidate(match[1]);
    }
    for (final match in _lucideIconsBracketPattern.allMatches(source)) {
      addCandidate(match[1]);
    }
    for (final match in _datasetLucideLiteralPattern.allMatches(source)) {
      hasDataLucide = true;
      addCandidate(match[1]);
    }
    for (final match in _setAttrLucideLiteralPattern.allMatches(source)) {
      hasDataLucide = true;
      addCandidate(match[1]);
    }

    if (_dynamicLucideUsagePattern.hasMatch(source)) {
      hasDataLucide = true;
      for (final match in _quotedTokenPattern.allMatches(source)) {
        addCandidate(match[1]);
      }
    }

    return (
      canonical: canonical,
      aliases: aliases,
      hasDataLucide: hasDataLucide,
    );
  }

  /// Minimal stub script emitted when a document references no Lucide icons.
  static const _emptyStubScript = '''
(() => {
  window.lucide = {createIcons(){}};
  const r = new Map();
  window.__artifactLucideReact = Object.freeze({
    get(n) {
      const k = typeof n === 'string' ? n.trim() : '';
      if (r.has(k)) return r.get(k);
      const Icon = () => null;
      Icon.displayName = k || 'LucideIcon';
      r.set(k, Icon);
      return Icon;
    }
  });
})();
''';

  /// Builds an on-demand Lucide script containing only icons referenced in
  /// [source]. Emits a tiny stub (<1 KB) when no icons are referenced.
  ///
  /// When [allowDynamicAdd] is true (used by streaming preview hosts), the
  /// runtime exposes `window.__artifactLucideAdd__(geometry, aliases)` so
  /// subsequent streaming chunks can register newly discovered icons without
  /// reloading the document.
  static String scriptForSource(
    String source, {
    bool allowDynamicAdd = false,
  }) {
    final extracted = extractReferencedIcons(source);
    if (!allowDynamicAdd &&
        extracted.canonical.isEmpty &&
        !extracted.hasDataLucide) {
      return _emptyStubScript;
    }
    final geometrySubset = <String, Object?>{
      for (final name in extracted.canonical) name: _geometryCatalog[name],
    };
    final geometryJson = jsonEncode(geometrySubset);
    final aliasesJson = jsonEncode(extracted.aliases);
    return _buildRuntimeScript(
      geometryJson: geometryJson,
      aliasesJson: aliasesJson,
      includeLicense: extracted.canonical.isNotEmpty,
      allowDynamicAdd: allowDynamicAdd,
    );
  }

  /// Returns a JS snippet registering icons from [source] that are not yet in
  /// [injectedCanonical], updating [injectedCanonical] in place. Returns null
  /// when no new icons need to be registered.
  static String? deltaAddScriptForSource(
    String source,
    Set<String> injectedCanonical,
  ) {
    final extracted = extractReferencedIcons(source);
    final addedGeometry = <String, Object?>{};
    for (final name in extracted.canonical) {
      if (injectedCanonical.add(name)) {
        addedGeometry[name] = _geometryCatalog[name];
      }
    }
    if (addedGeometry.isEmpty) return null;
    final addedAliases = <String, String>{
      for (final entry in extracted.aliases.entries)
        if (addedGeometry.containsKey(entry.value)) entry.key: entry.value,
    };
    return 'window.__artifactLucideAdd__?.(${jsonEncode(addedGeometry)},${jsonEncode(addedAliases)});';
  }

  static String _buildRuntimeScript({
    required String geometryJson,
    required String aliasesJson,
    required bool includeLicense,
    required bool allowDynamicAdd,
  }) {
    final header = includeLicense
        ? '/*! lucide-static $lucideVersion\n$lucideLicense*/\n'
        : '/*! lucide-static $lucideVersion */\n';
    final dynamicAdd = allowDynamicAdd
        ? '''
  window.__artifactLucideAdd__ = (extraIcons, extraAliases) => {
    if (!icons) loadCatalog();
    if (extraIcons) {
      for (const [k, v] of Object.entries(extraIcons)) {
        icons.set(k, v);
        templates.delete(k);
      }
    }
    if (extraAliases) {
      for (const [k, v] of Object.entries(extraAliases)) {
        aliases.set(k, v);
      }
    }
  };
'''
        : '';
    return '''
$header(() => {
  let icons, aliases;
  function loadCatalog() {
    icons = new Map(Object.entries($geometryJson));
    aliases = new Map(Object.entries($aliasesJson));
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
  window.lucide = {createIcons};
$dynamicAdd  const reactIcons = new Map();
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
  }

  /// Full static catalog script (retained for full-catalog verification tests).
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
