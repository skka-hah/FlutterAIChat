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

  test('both visualization stages and the application frame supply icons', () {
    const source = '<button><i data-lucide="save"></i>保存</button>';
    final outer = parse(buildApplicationDocument(
      source: source,
      session: 'test',
      modules: const {},
      theme: const {},
      reducedMotion: false,
    ));
    final inner = outer.querySelector('iframe')!.attributes['srcdoc']!;
    for (final document in [
      buildArtifactPreviewDocument(initialMarkup: source),
      buildFinalArtifactPreviewDocument(source),
      inner,
    ]) {
      final host = parse(document);
      expect(
          host.querySelectorAll('script[src],link[rel=stylesheet]'), isEmpty);
      expect(
          host
              .querySelectorAll('script')
              .where((s) => s.text.contains(ArtifactIcons.script)),
          hasLength(1));
      expect(document, contains(ArtifactIcons.style));
    }
  });

  test('the offline catalog contains only named, inert SVG geometry', () {
    const attrs = {
      'path': {'d'},
      'rect': {'x', 'y', 'width', 'height', 'rx', 'ry'},
      'circle': {'cx', 'cy', 'r'},
      'line': {'x1', 'x2', 'y1', 'y2'},
    };
    expect(catalog.keys, containsAll(['camera', 'check', 'chart-line']));
    for (final icon in catalog.entries) {
      expect(icon.key, matches(RegExp(r'^[a-z0-9-]+$')));
      expect(icon.value, isNotEmpty);
      for (final shape in icon.value as List) {
        final [String tag, Map properties] = shape as List;
        expect(attrs, contains(tag));
        expect(properties, isNotEmpty);
        for (final attr in properties.entries) {
          expect(attrs[tag], contains(attr.key));
          expect(attr.value, matches(RegExp(r'^[A-Za-z0-9., -]+$')));
        }
      }
    }
  });

  test(
      'authors receive the supported names and each document retains the license',
      () {
    final names = RegExp(r'[a-z][a-z0-9-]*')
        .allMatches(ArtifactIcons.guide)
        .map((m) => m[0])
        .toSet();
    expect(names, containsAll(catalog.keys));
    final sample =
        parseFragment(ArtifactIcons.guide).querySelector('i[data-lucide]');
    expect(catalog, contains(sample?.attributes['data-lucide']));
    expect(ArtifactIcons.script, contains(lucideLicense));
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
