import 'dart:convert';

import 'package:flutter/services.dart';

import '../artifact/artifact_control_script.dart';
import '../artifact/artifact_host_style_builder.dart';
import '../artifact/artifact_icons.dart';
import '../artifact/artifact_motion_script.dart';
import '../artifact/artifact_source_sanitizer.dart';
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
}) {
  if (three != null &&
      (react != null || three.isEmpty || _unsafeScript.hasMatch(three))) {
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
  final readyScript = switch ((react, three)) {
    (null, null) =>
      "window.addEventListener('DOMContentLoaded', () => send({event:'ready'}));",
    (_, null) => _reactReadyScript,
    _ => '',
  };
  final runtime = three == null ? '' : '<script>$three</script>';
  final body = react == null
      ? '<main id="artifact-root">${checked!.sanitizedSource}</main>'
      : '<main id="artifact-root"></main><script>${react.runtime}</script>'
          '<script>${react.script}</script>';
  modules = ApplicationCapabilities.declared(modules);
  final methods = jsonEncode(ApplicationCapabilities.methods(modules).toList());
  final style = const ArtifactHostStyleBuilder().buildStyleBlock(theme);
  const policy = "default-src 'none'; script-src 'unsafe-inline'; "
      "style-src 'unsafe-inline'; img-src data: blob:; media-src data: blob:; "
      "font-src data:; base-uri 'none'; form-action 'none'; connect-src 'none'; "
      "object-src 'none'; worker-src 'none';";
  final inner = '''
<!doctype html><html data-artifact-reduced-motion="$reducedMotion"><head>
<meta charset="utf-8">
<meta http-equiv="Content-Security-Policy" content="$policy frame-src 'none';">
<meta name="referrer" content="no-referrer">
<meta name="viewport" content="width=device-width, initial-scale=1">
$style
${ArtifactHostStyleBuilder.applicationStyle}
${ArtifactHostStyleBuilder.controlPaint}
${ArtifactIcons.style}
<script>
${ArtifactIcons.script}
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
  window.addEventListener('error', () => send({event:'error'}));
  window.addEventListener('unhandledrejection', () => send({event:'error'}));
  $readyScript
})();
</script></head><body>$runtime$body</body></html>''';
  final escaped = const HtmlEscape(HtmlEscapeMode.attribute).convert(inner);
  return '''
<!doctype html><html><head><meta charset="utf-8">
<meta http-equiv="Content-Security-Policy" content="$policy frame-src 'self' about:;">
<meta name="viewport" content="width=device-width, initial-scale=1">
<style>body{margin:0}iframe{display:block;width:100%;height:100%;border:0;position:fixed;inset:0}</style>
<script>
(() => {
  const channel = window.ApplicationBridge;
  const frame = () => document.getElementById('app');
  const session = ${jsonEncode(session)};
  window.addEventListener('message', e => {
    if (!frame() || e.source !== frame().contentWindow || e.origin !== 'null') return;
    try {
      const payload = JSON.stringify({session, request:e.data});
      if (payload.length > 300000) {
        frame().contentWindow.postMessage({id:e.data.id,error:'quota_exceeded'}, '*');
        return;
      }
      channel.postMessage(payload);
    } catch (_) {
      frame().contentWindow.postMessage({id:e.data?.id,error:'invalid_argument'}, '*');
    }
  });
  window.__deliver = (key, json) => {
    if (session === key) frame()?.contentWindow.postMessage(JSON.parse(json),'*');
  };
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
