import 'dart:convert';

import '../artifact/artifact_control_script.dart';
import '../artifact/artifact_host_style_builder.dart';
import '../artifact/artifact_icons.dart';
import '../artifact/artifact_motion_script.dart';
import '../artifact/artifact_source_sanitizer.dart';
import 'capabilities.dart';

/// Only the outer, trusted document gets the channel credential. The generated
/// fragment executes in an opaque-origin sandbox with no navigation privileges.
/// This also separates its browser storage from all other application instances.
String buildApplicationDocument({
  required String source,
  required String session,
  required Set<String> modules,
  required Map<String, String> theme,
  required bool reducedMotion,
}) {
  final checked = const ArtifactSourceSanitizer().sanitize(source);
  if (!checked.isValid || checked.sanitizedSource.trim().isEmpty) {
    throw const FormatException('Invalid application document');
  }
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
  window.addEventListener('DOMContentLoaded', () => send({event:'ready'}));
})();
</script></head><body><main id="artifact-root">${checked.sanitizedSource}</main></body></html>''';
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
})();
</script></head><body><iframe id="app" title="应用" sandbox="allow-scripts"
allow="camera 'none'; microphone 'none'; geolocation 'none'; clipboard-read 'none'; clipboard-write 'none'"
srcdoc="$escaped"></iframe></body></html>''';
}
