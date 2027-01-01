import 'dart:convert';
import 'dart:io';

import 'package:ai_chat/services/application/application_document.dart';
import 'package:ai_chat/services/artifact/artifact_host_style_builder.dart';
import 'package:ai_chat/services/artifact/artifact_icon_data.dart';
import 'package:ai_chat/services/artifact/artifact_icons.dart';
import 'package:ai_chat/services/artifact/artifact_theme_token_mapper.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/widgets/chat_blocks/artifact_preview_surface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart';

void main() {
  final catalog = jsonDecode(lucideGeometry) as Map<String, dynamic>;
  final aliases = (jsonDecode(lucideAliases) as Map).cast<String, String>();

  test('both visualization stages and the application frame supply icons on demand',
      () {
    const source = '<button><i data-lucide="save"></i>保存</button>';
    final outer = parse(buildApplicationDocument(
      source: source,
      session: 'test',
      modules: const {},
      theme: const {},
      reducedMotion: false,
    ));
    final inner = outer.querySelector('iframe')!.attributes['srcdoc']!;
    final expectedFinalScript = ArtifactIcons.scriptForSource(source);
    final expectedStreamingScript = ArtifactIcons.scriptForSource(
      source,
      allowDynamicAdd: true,
    );
    expect(expectedFinalScript, contains('"save"'));
    expect(expectedFinalScript, isNot(contains('"accessibility"')));
    expect(expectedFinalScript.length, lessThan(12 * 1024));

    final streamingHost = parse(buildArtifactPreviewDocument(initialMarkup: source));
    expect(
      streamingHost.querySelectorAll('script[src],link[rel=stylesheet]'),
      isEmpty,
    );
    expect(
      streamingHost
          .querySelectorAll('script')
          .where((s) => s.text.contains(expectedStreamingScript)),
      hasLength(1),
    );
    expect(
      buildArtifactPreviewDocument(initialMarkup: source),
      contains(ArtifactIcons.style),
    );

    for (final document in [
      buildFinalArtifactPreviewDocument(source),
      inner,
    ]) {
      final host = parse(document);
      expect(
          host.querySelectorAll('script[src],link[rel=stylesheet]'), isEmpty);
      expect(
          host
              .querySelectorAll('script')
              .where((s) => s.text.contains(expectedFinalScript)),
          hasLength(1));
      expect(document, contains(ArtifactIcons.style));
    }
  });

  test('scriptForSource emits tiny stub for icon-free sources and subsets React/alias icons',
      () {
    final stub = ArtifactIcons.scriptForSource('<div>Plain chart</div>');
    expect(stub.length, lessThan(1024));
    expect(stub, contains('window.lucide'));
    expect(stub, contains('window.__artifactLucideReact'));

    final reactScript = ArtifactIcons.scriptForSource('''
      import { Play, RotateCcw as Reset, CircleHelp } from 'lucide-react';
      const Icon = __artifactRuntimeLucide.get("Trash2");
    ''');
    expect(reactScript, contains('"play"'));
    expect(reactScript, contains('"rotate-ccw"'));
    expect(reactScript, contains('"circle-question-mark"'));
    expect(reactScript, contains('"circle-help"'));
    expect(reactScript, contains('"trash-2"'));
    expect(reactScript, isNot(contains('"accessibility"')));
    expect(reactScript.length, lessThan(16 * 1024));

    final injected = <String>{'play'};
    expect(
      ArtifactIcons.deltaAddScriptForSource(
        '<i data-lucide="play"></i>',
        injected,
      ),
      isNull,
    );
    final patch = ArtifactIcons.deltaAddScriptForSource(
      '<i data-lucide="play"></i><i data-lucide="camera"></i>',
      injected,
    );
    expect(patch, isNotNull);
    expect(patch, contains('"camera"'));
    expect(patch, isNot(contains('"play"')));
    expect(injected, containsAll(['play', 'camera']));
  });

  test('the offline catalog contains only named, inert SVG geometry', () {
    const attrs = {
      'path': {'d', 'fill'},
      'rect': {'x', 'y', 'width', 'height', 'rx', 'ry'},
      'circle': {'cx', 'cy', 'r', 'fill'},
      'line': {'x1', 'x2', 'y1', 'y2'},
      'ellipse': {'cx', 'cy', 'rx', 'ry'},
      'polygon': {'points'},
      'polyline': {'points'},
    };
    final name = RegExp(r'^[a-z0-9-]+$');
    final path = RegExp(r'^[ACHLMQSTVZachlmqstvz0-9., -]+$');
    final points = RegExp(r'^[0-9., -]+$');
    final number = RegExp(r'^[0-9.]+$');
    expect(
        catalog.keys, containsAll(['camera', 'check', 'chart-line', 'sprout']));
    expect(aliases['circle-help'], 'circle-question-mark');
    for (final alias in aliases.entries) {
      expect(alias.key, matches(name));
      expect(catalog.containsKey(alias.key), isFalse);
      expect(catalog.containsKey(alias.value), isTrue);
    }
    for (final icon in catalog.entries) {
      expect(icon.key, matches(name));
      expect(icon.value, isNotEmpty);
      for (final shape in icon.value as List) {
        final [String tag, Map properties] = shape as List;
        expect(attrs, contains(tag));
        expect(properties, isNotEmpty);
        for (final attr in properties.entries) {
          expect(attrs[tag], contains(attr.key));
          expect(
              attr.value,
              switch (attr.key) {
                'fill' => equals('currentColor'),
                'd' => matches(path),
                'points' => matches(points),
                _ => matches(number),
              });
        }
      }
    }
  });

  test('the guide gives a usable example without copying the catalog', () {
    expect(ArtifactIcons.guide, isNot(contains(lucideGeometry)));
    expect(ArtifactIcons.guide, isNot(contains(lucideKeywords)));
    expect(ArtifactIcons.guide.length, lessThan(catalog.keys.join(',').length));
    final sample =
        parseFragment(ArtifactIcons.guide).querySelector('i[data-lucide]');
    expect(catalog, contains(sample?.attributes['data-lucide']));
    expect(ArtifactIcons.script, contains(lucideLicense));
    expect(ArtifactIcons.script, isNot(contains(lucideKeywords)));
    expect(lucideLicense, contains('Lucide Contributors'));
    expect(lucideLicense, contains('Cole Bemis'));
    expect(ArtifactIcons.script, isNot(contains('</script>')));
  });

  // Set ARTIFACT_HEADLESS_CHROME to a local Chrome binary for the DOM check.
  final chrome = Platform.environment['ARTIFACT_HEADLESS_CHROME'];
  if (chrome == null || chrome.isEmpty) return;
  test('Chrome renders on insertion and on name changes without stealing focus',
      () async {
    final root = await Directory.systemTemp.createTemp('icon-check-');
    addTearDown(() => root.delete(recursive: true));
    final html = File('${root.path}/icons.html');
    final theme = ArtifactThemeTokenMapper.fromSpec(AppThemeSpec.claude());
    await html.writeAsString('''
<!doctype html><meta charset=utf-8>
${const ArtifactHostStyleBuilder().buildStyleBlock(theme)}
${ArtifactIcons.style}
<script>${ArtifactIcons.script}</script>
<div id="artifact-root">
  <button id="action" aria-label="拍照"><i data-lucide="camera">备选</i></button>
  <button id="fallback" aria-label="帮助"><i data-lucide="unlisted"></i></button>
  <button id="labelled" aria-label="保存文稿"><i data-lucide="unlisted"></i>保存</button>
  <i data-lucide="constructor">保留</i>
  <svg id="drawing" viewBox="0 0 10 10"><circle cx="5" cy="5" r="4"/></svg>
</div>
<script>
const root = document.getElementById('artifact-root');
const button = root.querySelector('button');
const icon = button.querySelector('i');
const drawing = document.getElementById('drawing').outerHTML;
const verify = value => { if (!value) throw Error('DOM assertion'); };
document.addEventListener('DOMContentLoaded', async () => {
  verify(icon.querySelector('svg[aria-hidden=true] circle'));
  verify(root.querySelector('i[data-lucide=constructor]').textContent === '保留');
  const fallback = root.querySelector('#fallback i');
  const label = node => getComputedStyle(node, '::before').content;
  verify(label(fallback) === '"帮助"' && fallback.getBoundingClientRect().width > 0);
  verify(label(root.querySelector('#labelled i')) !== '"保存文稿"');
  fallback.dataset.lucide = 'circle-help';
  await Promise.resolve();
  verify(fallback.querySelector('svg') && label(fallback) !== '"帮助"');
  fallback.dataset.lucide = 'unlisted';
  await Promise.resolve();
  verify(!fallback.querySelector('svg') && label(fallback) === '"帮助"');
  const original = icon.firstElementChild;
  button.focus();
  button.onclick = () => {icon.dataset.lucide = 'check'};
  const box = icon.getBoundingClientRect();
  const target = document.elementFromPoint(box.x + box.width/2, box.y + box.height/2);
  verify(target === button);
  target.click();
  await Promise.resolve();
  verify(document.activeElement === button && icon.firstElementChild !== original);
  verify(icon.querySelector('svg path') && !icon.querySelector('circle'));
  icon.removeAttribute('data-lucide');
  await Promise.resolve();
  verify(icon.textContent === '备选' && !icon.querySelector('svg'));
  const extra = document.createElement('i');
  extra.dataset.lucide = 'chart-line';
  extra.style.cssText = 'font-size:22px;color:rgb(11, 22, 33)';
  root.appendChild(extra);
  await Promise.resolve();
  const glyph = extra.querySelector('svg');
  verify(glyph.getBoundingClientRect().height === 22);
  verify(getComputedStyle(glyph).stroke === 'rgb(11, 22, 33)');
  // Explicit calls run synchronously, before the automatic observer fires.
  const items = document.createElement('template');
  items.innerHTML = '<i data-lucide="save"></i><i data-lucide="unknown">操作</i>';
  const outside = document.createElement('i');
  outside.dataset.lucide = 'camera';
  root.appendChild(outside);
  lucide.createIcons({root: items.content});
  verify(items.content.querySelector('i[data-lucide=save] svg'));
  verify(!outside.firstElementChild);
  root.appendChild(items.content);
  lucide.createIcons();
  verify(outside.querySelector('svg'));
  verify(root.querySelector('i[data-lucide=unknown]').textContent === '操作');
  verify(root.querySelectorAll('i[data-lucide=save] svg').length === 1);
  verify(extra.firstElementChild === glyph);
  verify(document.getElementById('drawing').outerHTML === drawing);
  // Mount every public name, including aliases, in a single DOM update.
  const aliases = $lucideAliases;
  const names = ${jsonEncode(catalog.keys.toList())}.concat(Object.keys(aliases));
  const icons = new Map(names.map(name => {
    const marker = document.createElement('i');
    marker.dataset.lucide = name;
    return [name, marker];
  }));
  const container = document.createElement('div');
  container.append(...icons.values());
  root.append(container);
  await Promise.resolve();
  for (const [name, marker] of icons) {
    const svg = marker.querySelector('svg[aria-hidden=true]');
    verify(svg && marker.childElementCount === 1);
    const bounds = svg.getBBox();
    verify(bounds.width + bounds.height > 0);
    if (aliases[name]) verify(svg.isEqualNode(icons.get(aliases[name]).firstElementChild));
  }
  container.remove();
  root.dataset.passed = 'yes';
});
</script>''');
    final result = await Process.run(chrome, [
      '--headless=new',
      '--no-first-run',
      '--disable-background-networking',
      '--user-data-dir=${root.path}/profile',
      '--dump-dom',
      html.uri.toString(),
    ]);
    expect(result.exitCode, 0);
    expect(
        parse(result.stdout).querySelector('#artifact-root[data-passed=yes]'),
        isNotNull);
  });
}
