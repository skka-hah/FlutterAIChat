import 'dart:convert';
import 'dart:io';

import 'package:ai_chat/services/application/application_document.dart';
import 'package:ai_chat/services/application/application_ui_guide.dart';
import 'package:ai_chat/services/artifact/artifact_control_script.dart';
import 'package:ai_chat/services/artifact/artifact_guideline_contract_builder.dart';
import 'package:ai_chat/services/artifact/artifact_host_style_builder.dart';
import 'package:ai_chat/services/artifact/artifact_theme_token_mapper.dart';
import 'package:ai_chat/services/tool_result_context_projector.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/handlers/create_application_guideline_tool_handler.dart';
import 'package:ai_chat/widgets/chat_blocks/artifact_preview_surface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart';

const _sample = '''
<div class="app-empty" hidden><p>Start</p></div>
<ul class="app-list"><li class="app-row">
  <h2>Longer label</h2>
  <div class="app-actions">
    <button data-variant="quiet">Adjust order</button>
    <button data-variant="primary">New item</button>
  </div>
</li></ul>
<button data-variant="icon" aria-label="Details"><i data-lucide="info"></i></button>
<button data-variant="primary" hidden>Hidden</button>
<button data-variant="quiet" id="custom">Custom</button>
<div class="app-row">
  <div>Keep a readable line for text with a long title</div>
  <div class="app-actions" id="tools">
    <button data-variant="icon" aria-label="Read"><i data-lucide="book"></i></button>
    <button data-variant="icon" aria-label="More"><i data-lucide="ellipsis"></i></button>
  </div>
</div>
<dialog><p>Details</p></dialog>
<details id="plain" style="font-size:15px"><summary>Options</summary>Extra information</details>
<style>#custom { background: rgb(10, 22, 30); }</style>
''';

String _app(Map<String, String> theme, {String source = _sample}) {
  final host = buildApplicationDocument(
      source: source,
      session: 'test',
      modules: const {},
      theme: theme,
      reducedMotion: true);
  return parse(host).querySelector('iframe')!.attributes['srcdoc']!;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final spec = AppThemeSpec.claude();
  final theme = ArtifactThemeTokenMapper.fromSpec(spec);

  Future<String> applicationGuide() async {
    final handler = CreateApplicationGuidelineToolHandler(
        availableModules: () async => {'storage'});
    final result = await handler.execute(ToolExecutionContext(
        groupId: 1,
        toolName: handler.definition.name,
        arguments: const {},
        history: const [],
        now: DateTime(2026)));
    return const ToolResultContextProjector().projectToContextText(result)!;
  }

  test(
      'interactive hosts share press and choice feedback and keep the preview inert',
      () {
    final app = _app(theme);
    final visual =
        buildFinalArtifactPreviewDocument(_sample, hostCssVariables: theme);
    final preview = buildArtifactPreviewDocument(
        initialMarkup: _sample, hostCssVariables: theme);
    for (final page in [app, visual, preview]) {
      expect(page, contains(ArtifactHostStyleBuilder.controlPaint));
    }
    expect(app, contains(artifactControlScript));
    expect(visual, contains(artifactControlScript));
    expect(preview, isNot(contains(artifactControlScript)));
    expect(app, contains(ArtifactHostStyleBuilder.applicationStyle));
    expect(visual, isNot(contains(ArtifactHostStyleBuilder.applicationStyle)));
  });

  test(
      'both guides explain the shared controls without replaying their implementation',
      () async {
    final visual = const ArtifactGuidelineContractBuilder().build(spec: spec);
    final app = await applicationGuide();
    final wrapper = parse(app).querySelector('#artifact-root')!;
    final actual = parse(_app(theme)).querySelector('#artifact-root')!;
    expect(wrapper.localName, actual.localName);
    for (final section in [
      ...ApplicationUiGuide.layout,
      ...ApplicationUiGuide.rendering,
      ApplicationUiGuide.review,
    ]) {
      expect(app, contains(section));
    }
    expect(visual.renderingRules, isNot(contains(ApplicationUiGuide.review)));
    final visualText = visual.renderingRules.join('\n');
    expect(
        visualText, contains(ArtifactGuidelineContractBuilder.compositionGuide));
    expect(visualText, contains(ArtifactGuidelineContractBuilder.controlGuide));
    expect(app, contains('button data-variant="primary"|"quiet"|"icon"'));
    for (final guide in [app, visualText]) {
      expect(guide, isNot(contains(ArtifactHostStyleBuilder.controlPaint)));
      expect(guide, isNot(contains(artifactControlScript)));
    }
  });

  final chrome = Platform.environment['ARTIFACT_HEADLESS_CHROME'];
  if (chrome == null || chrome.isEmpty) return;
  test(
      'a narrow, enlarged application keeps labelled targets, theme and custom styling',
      () async {
    final root = await Directory.systemTemp.createTemp('app-controls-');
    addTearDown(() => root.delete(recursive: true));
    final html = File('${root.path}/test.html');
    // Exercise the markup the model sees inside the actual iframe document.
    final patterns = parse(await applicationGuide());
    final list = patterns.querySelector('.app-list')!;
    list.querySelector('.app-actions')!.innerHtml =
        '<button data-variant="quiet">Review</button>';
    final stack = patterns.querySelector('.app-stack')!;
    stack.querySelector('.app-value')!.text = '123456789012';
    final field = patterns.querySelector('.app-field')!;
    const hidden = '<section hidden class="app-stack">Hidden</section>';
    final page = _app(
        ArtifactThemeTokenMapper.fromSpec(AppThemeSpec.olivePaper()),
        source: _sample +
            list.outerHtml +
            stack.outerHtml +
            field.outerHtml +
            hidden);
    await html.writeAsString(page.replaceFirst('</body>', '''
<style>html {font-size:32px} body {width:320px}</style>
<script>
document.addEventListener('DOMContentLoaded', () => {
  const style = el => getComputedStyle(el);
  const summary = document.querySelector('.app-detail summary');
  const detailAction = document.querySelector('details button');
  // A closed details element can retain descendant layout boxes in Chromium.
  const collapsed = !detailAction.checkVisibility();
  summary.click();
  const all = [...document.querySelectorAll('button:not([hidden])')];
  const [quiet, primary, icon, custom] = all;
  const swatch = document.createElement('div');
  swatch.style.color = 'var(--app-artifact-action)';
  document.body.append(swatch);
  const value = document.querySelector('.app-value');
  const caption = document.querySelector('.app-stack .app-meta');
  const field = document.querySelector('.app-field input');
  const result = {
    nativeDisclosure: document.querySelector('#plain summary').offsetHeight>=44,
    hierarchy: parseFloat(style(value).fontSize) > parseFloat(style(caption).fontSize),
    spacing: value.offsetTop > caption.offsetTop + caption.offsetHeight,
    field: field.labels.length===1 && field.offsetHeight>=44 && field.getBoundingClientRect().right<=320,
    disclosure: collapsed && summary.offsetHeight>=44 && detailAction.checkVisibility(),
    touch: all.every(e => e.offsetWidth>=44 && e.offsetHeight>=44),
    fits: document.body.scrollWidth<=320 && all.every(e => e.getBoundingClientRect().right<=320),
    hidden: [...document.querySelectorAll('[hidden]')].every(e=>!e.getClientRects().length),
    icon: !!icon.querySelector('svg') && style(icon).backgroundColor===style(quiet).backgroundColor,
    primary: style(primary).backgroundColor===style(swatch).color && style(primary).backgroundColor!==style(quiet).backgroundColor,
    reduced: style(primary).transitionDuration==='0s',
    custom: style(custom).backgroundColor==='rgb(10, 22, 30)'
  };
  summary.click();
  result.closed = !detailAction.checkVisibility();
  const [a,b] = document.querySelectorAll('#tools button');
  result.inline = a.offsetTop === b.offsetTop;
  const dialog = document.querySelector('dialog');
  dialog.showModal();
  result.modal = dialog.getClientRects().length===1 && style(dialog).backgroundColor!==style(dialog).color;
  dialog.close();
  result.dismissed = !dialog.getClientRects().length;
  document.body.dataset.result=JSON.stringify(result);
});
</script></body>'''));
    final result = await Process.run(chrome, [
      '--headless=new',
      '--no-first-run',
      '--disable-background-networking',
      '--user-data-dir=${root.path}/profile',
      '--dump-dom',
      html.uri.toString()
    ]);
    expect(result.exitCode, 0);
    final data = parse(result.stdout).body!.attributes['data-result'];
    expect(data, isNotNull);
    final checks = jsonDecode(data!) as Map;
    expect(checks, isNotEmpty);
    expect(checks.values, everyElement(true), reason: data);
  });
}
