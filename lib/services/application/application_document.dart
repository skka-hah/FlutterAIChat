import 'dart:convert';

import 'package:flutter/services.dart';

import '../../models/artifact/application_display.dart';
import '../artifact/artifact_control_script.dart';
import '../artifact/artifact_host_style_builder.dart';
import '../artifact/artifact_icons.dart';
import '../artifact/artifact_motion_script.dart';
import '../artifact/artifact_source_sanitizer.dart';
import 'application_inspection.dart';
import 'capabilities.dart';

/// Loads the fixed, packaged React runtime only for an opened React application.
Future<String> loadApplicationReactRuntime() async {
  const path = 'assets/application/react';
  final scripts = await Future.wait([
    rootBundle.loadString('$path/react.production.min.js'),
    rootBundle.loadString('$path/react-dom.production.min.js'),
  ]);
  return scripts.join('\n;\n');
}

/// Loads the fixed Three.js bundle for the standalone 3D host.
Future<String> loadApplicationThreeRuntime() =>
    rootBundle.loadString('assets/application/three/three.production.min.js');

String _safeAreaPx(double? value) {
  if (value == null || !value.isFinite || value <= 0) return '0px';
  final rounded = (value * 10).round() / 10;
  return rounded == rounded.truncateToDouble()
      ? '${rounded.toInt()}px'
      : '${rounded}px';
}

/// Only the outer, trusted document gets the channel credential. The generated
/// fragment executes in an opaque-origin sandbox with no navigation privileges.
/// This also separates its browser storage from all other application instances.
String buildApplicationDocument({
  required String source,
  required String session,
  required Set<String> modules,
  required Map<String, String> theme,
  required bool reducedMotion,
  ({String runtime, String script})? react,
  String? three,
  ApplicationDisplayMode displayMode = ApplicationDisplayMode.utility,
  ({double top, double right, double bottom, double left})? safeArea,
  ({double width, double height})? capsuleSize,
  bool allowAutomation = false,
}) {
  if (three != null && (three.isEmpty || _unsafeScript.hasMatch(three))) {
    throw const FormatException('Invalid Three.js runtime');
  }
  final checked =
      react == null ? const ArtifactSourceSanitizer().sanitize(source) : null;
  if (checked != null &&
      (!checked.isValid || checked.sanitizedSource.trim().isEmpty)) {
    throw const FormatException('Invalid application document');
  }
  if (react != null &&
      (react.script.isEmpty ||
          _unsafeScript.hasMatch(react.script) ||
          _unsafeScript.hasMatch(react.runtime))) {
    throw const FormatException('Invalid React script');
  }
  final readyScript = react != null
      ? _reactReadyScript
      : three == null
          ? "window.addEventListener('DOMContentLoaded', () => send({event:'ready'}));"
          : '';
  final runtime = three == null ? '' : '<script>$three</script>';
  final body = react == null
      ? '<main id="artifact-root">${checked!.sanitizedSource}</main>'
      : '<main id="artifact-root"></main><script>${react.runtime}</script>'
          '<script>${react.script}</script>';
  modules = ApplicationCapabilities.declared(modules);
  final methods = jsonEncode(ApplicationCapabilities.methods(modules).toList());
  final isImmersive = displayMode == ApplicationDisplayMode.immersive;
  final hostTheme = <String, String>{
    ...theme,
    '--app-safe-top': _safeAreaPx(safeArea?.top),
    '--app-safe-right': _safeAreaPx(safeArea?.right),
    '--app-safe-bottom': _safeAreaPx(safeArea?.bottom),
    '--app-safe-left': _safeAreaPx(safeArea?.left),
    '--app-capsule-width': capsuleSize != null
        ? _safeAreaPx(capsuleSize.width)
        : (isImmersive ? '108px' : '0px'),
    '--app-capsule-height': capsuleSize != null
        ? _safeAreaPx(capsuleSize.height)
        : (isImmersive ? '48px' : '0px'),
  };
  final style = const ArtifactHostStyleBuilder().buildStyleBlock(hostTheme);
  final displayStyle = displayMode == ApplicationDisplayMode.immersive
      ? ArtifactHostStyleBuilder.immersiveApplicationStyle
      : ArtifactHostStyleBuilder.applicationStyle;
  final viewport = displayMode == ApplicationDisplayMode.immersive
      ? 'width=device-width, initial-scale=1, viewport-fit=cover'
      : 'width=device-width, initial-scale=1';
  const policy = "default-src 'none'; script-src 'unsafe-inline'; "
      "style-src 'unsafe-inline'; img-src data: blob:; media-src data: blob:; "
      "font-src data:; base-uri 'none'; form-action 'none'; connect-src 'none'; "
      "object-src 'none'; worker-src blob:;";
  final iconSource =
      react == null ? checked!.sanitizedSource : '$source\n${react.script}';
  final iconScript = ArtifactIcons.scriptForSource(iconSource);
  final inner = '''
<!doctype html><html data-artifact-reduced-motion="$reducedMotion"><head>
<meta charset="utf-8">
<meta http-equiv="Content-Security-Policy" content="$policy frame-src 'none';">
<meta name="referrer" content="no-referrer">
<meta name="viewport" content="$viewport">
$style
$displayStyle
${ArtifactHostStyleBuilder.applicationUtilityClasses}
${ArtifactHostStyleBuilder.controlPaint}
${ArtifactIcons.style}
<script>
$iconScript
$artifactMotionScript
(() => {
$artifactControlScript
})();
(() => {
  const pending = new Map();
  const modules = new Set(${jsonEncode(modules.toList())});
  const sdk = {has: name => modules.has(name)};
  const fail = code => Object.assign(new Error(code), {code});
  let next = 0;
  const send = data => parent.postMessage(data, '*');
  window.addEventListener('message', event => {
    if (event.source !== parent) return;
    const data = event.data;
    if (data?.type === 'artifact-safe-area' && data.insets) {
      const rootStyle = document.documentElement.style;
      const px = v => (typeof v === 'number' && Number.isFinite(v) && v > 0 ? Math.round(v * 10) / 10 + 'px' : '0px');
      rootStyle.setProperty('--app-safe-top', px(data.insets.top));
      rootStyle.setProperty('--app-safe-right', px(data.insets.right));
      rootStyle.setProperty('--app-safe-bottom', px(data.insets.bottom));
      rootStyle.setProperty('--app-safe-left', px(data.insets.left));
      if (typeof data.insets.capsuleWidth === 'number' && Number.isFinite(data.insets.capsuleWidth) && data.insets.capsuleWidth >= 0) {
        rootStyle.setProperty('--app-capsule-width', px(data.insets.capsuleWidth));
      }
      if (typeof data.insets.capsuleHeight === 'number' && Number.isFinite(data.insets.capsuleHeight) && data.insets.capsuleHeight >= 0) {
        rootStyle.setProperty('--app-capsule-height', px(data.insets.capsuleHeight));
      }
      return;
    }
    const call = pending.get(data?.id);
    if (!call) return;
    pending.delete(data.id);
    clearTimeout(call.timer);
    if (data.error) call.reject(fail(data.error));
    else call.resolve(data.result);
  });
  for (const path of $methods) {
    const [module, method] = path.split('.');
    sdk[module] ??= {};
    sdk[module][method] = (...args) => new Promise((resolve,reject) => {
      if (pending.size >= 16) return reject(fail('busy'));
      const id = ++next;
      const timer = setTimeout(() => {
        pending.delete(id);
        reject(fail('unavailable'));
      }, 120000);
      pending.set(id, {resolve, reject, timer});
      try { send({id,method:path,args}); }
      catch (_) {
        clearTimeout(timer);
        pending.delete(id);
        reject(fail('invalid_argument'));
      }
    });
  }
  Object.defineProperty(window,'artifact',{value:sdk});
  const reportError = (kind, err, line, col) => {
    const msg = String(err?.message || err || 'Script error').slice(0, 400);
    send({
      event: 'error',
      kind,
      message: msg,
      line: Number.isInteger(line) ? line : null,
      column: Number.isInteger(col) ? col : null,
    });
  };
  window.addEventListener('error', e => reportError('error', e.error || e.message, e.lineno, e.colno));
  window.addEventListener('unhandledrejection', e => reportError('unhandledrejection', e.reason, null, null));
  $applicationConsoleCaptureScript
  $applicationInspectHandlerScript
  ${allowAutomation ? applicationInteractHandlerScript : ''}
  $readyScript
})();
</script></head><body>$runtime$body</body></html>''';
  final escaped = const HtmlEscape(HtmlEscapeMode.attribute).convert(inner);
  return '''
<!doctype html><html><head><meta charset="utf-8">
<meta http-equiv="Content-Security-Policy" content="$policy frame-src 'self' about:;">
<meta name="viewport" content="$viewport">
<style>body{margin:0}iframe{display:block;width:100%;height:100%;border:0;position:fixed;inset:0}</style>
<script>
(() => {
  const channel = window.ApplicationBridge;
  const frame = () => document.getElementById('app');
  const session = ${jsonEncode(session)};
  let pendingInspectId = null;
  let errorEventCount = 0;
  ${allowAutomation ? 'let pendingInteractId = null;' : ''}
  window.addEventListener('message', e => {
    if (!frame() || e.source !== frame().contentWindow || e.origin !== 'null') return;
    try {
      const data = e.data;
      if (data && typeof data === 'object' && typeof data.event === 'string') {
        if (data.event === 'error') {
          if (++errorEventCount > 20) return;
        } else if (data.event === 'inspectResult') {
          if (!pendingInspectId || data.requestId !== pendingInspectId) return;
          pendingInspectId = null;
        } else if (data.event === 'interactResult') {
          ${allowAutomation ? 'if (!pendingInteractId || data.requestId !== pendingInteractId) return; pendingInteractId = null;' : 'return;'}
        }
      }
      const payload = JSON.stringify({session, request:data});
      const eventName = data && typeof data === 'object' ? data.event : null;
      const limit = eventName === 'error'
        ? 2048
        : (eventName === 'inspectResult' || eventName === 'interactResult')
          ? 65536
          : 4500000;
      if (payload.length > limit) {
        if (data && data.id !== undefined) {
          frame().contentWindow.postMessage({id:data.id,error:'quota_exceeded'}, '*');
        }
        return;
      }
      channel.postMessage(payload);
    } catch (_) {
      if (e.data && e.data.id !== undefined) {
        frame().contentWindow.postMessage({id:e.data.id,error:'invalid_argument'}, '*');
      }
    }
  });
  window.__deliver = (key, json) => {
    if (session === key) frame()?.contentWindow.postMessage(JSON.parse(json),'*');
  };
  window.__setArtifactSafeArea = (key, insets) => {
    if (session === key) frame()?.contentWindow.postMessage({type:'artifact-safe-area', insets},'*');
  };
  window.__inspectArtifact = (key, requestId, capsuleRect) => {
    if (session !== key || typeof requestId !== 'string' || !requestId) return;
    pendingInspectId = requestId;
    frame()?.contentWindow.postMessage({type:'artifact-inspect', requestId, capsuleRect}, '*');
  };
  ${allowAutomation ? "window.__interactArtifact = (key, requestId, steps, capsuleRect) => { if (session !== key || typeof requestId !== 'string' || !requestId) return; pendingInteractId = requestId; frame()?.contentWindow.postMessage({type:'artifact-interact', requestId, steps, capsuleRect}, '*'); };" : ''}
  ${three == null ? '' : _threeHostScript}
})();
</script></head><body><iframe id="app" title="应用" sandbox="allow-scripts"
allow="camera 'none'; microphone 'none'; geolocation 'none'; clipboard-read 'none'; clipboard-write 'none'"
srcdoc="$escaped"></iframe></body></html>''';
}

final _unsafeScript = RegExp(r'<(?:/script|!--)', caseSensitive: false);

const _reactReadyScript = '''
  window.addEventListener('DOMContentLoaded', () => {
    const root = document.getElementById('artifact-root');
    const observer = new MutationObserver(ready);
    function ready() {
      if (!root.childElementCount && !root.textContent.trim()) return;
      observer.disconnect();
      send({event:'ready'});
    }
    observer.observe(root, {childList:true, subtree:true, characterData:true});
    ready();
  });
''';

const _threeHostScript = '''
  let visible = true;
  let closed = false;
  const notify = () => frame()?.contentWindow.postMessage(closed
    ? {type:'artifact-dispose'}
    : {type:'artifact-visibility',visible}, '*');
  window.__setArtifactVisibility = (key, next) => {
    if (session !== key || closed) return;
    closed = next === 'close';
    visible = next === 'show';
    notify();
  };
  document.addEventListener('load', event => {
    if (event.target === frame()) notify();
  }, true);
''';
