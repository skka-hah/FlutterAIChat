/// Shared styles for the authoring contract and both native preview modes.
class ArtifactHostStyleBuilder {
  const ArtifactHostStyleBuilder();

  /// Default touch target in CSS pixels shared with the authoring contract.
  static const touchTarget = 44;

  /// Suggested readable label size after SVG coordinate transforms.
  static const labelFontSize = 13;

  /// Native range thumb diameter used for painting and gesture endpoints.
  static const rangeThumbSize = 24;

  /// The application host owns the outer inset. Visualization margins are
  /// determined by the surrounding chat and the drawing's measured bounds.
  static const applicationInset = 16;

  /// Match the same native sliders for styling and touch handling. Keep
  /// specificity at zero so the author's own control styles take precedence.
  static const rangeSelector =
      ':where(#artifact-root, .viz) :where(input[type=range])';
  static const _buttons =
      ':where(#artifact-root, .viz) :where(button, input:is([type=button],[type=submit],[type=reset]))';

  /// Shared defaults also cover controls outside the optional .viz layout.
  String buildStyleBlock(Map<String, String> hostCssVariables,
      {bool includeControls = true}) {
    final variableLines = hostCssVariables.entries
        .map((entry) => '  ${entry.key}: ${entry.value};')
        .join('\n');
    final rootBlock = variableLines.isEmpty
        ? ''
        : '''
:root {
$variableLines
}
''';
    return '''
<style>
$rootBlock
html, body {
  margin: 0;
  padding: 0;
  background: var(--app-artifact-page-bg, #ffffff);
  color: var(--app-artifact-text-primary, #1f1f1e);
  font-family: var(--app-artifact-font-ui, -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif);
}
* { box-sizing: border-box; }
#artifact-root {
  display: flow-root;
  width: 100%;
  background: var(--app-artifact-page-bg, #ffffff);
  color: var(--app-artifact-text-primary, #1f1f1e);
  -webkit-tap-highlight-color: transparent;
}
#artifact-root > svg[viewBox] { display: block; width: 100%; height: auto; }
${includeControls ? _controlLayout : ''}
</style>
''';
  }

  // Layout helpers are opt-in. Native controls work in any fragment.
  static const _controlLayout = '''
.viz {
  display: grid;
  grid-template-columns: minmax(0, 1fr);
  gap: var(--app-artifact-space-4);
  max-width: 36rem;
  margin: auto;
  padding: var(--app-artifact-space-2) var(--app-artifact-space-1);
  font-size: 15px;
  line-height: 1.5;
  overflow-wrap: anywhere;
  font-variant-numeric: tabular-nums;
}
.viz > svg { display: block; width: 100%; height: auto; }
:where(#artifact-root article) { overflow-wrap: anywhere; font-variant-numeric: tabular-nums; }
:where(#artifact-root article) :where(h1,h2,h3) { line-height: 1.28; text-wrap: balance; }
:where(#artifact-root article) :where(figure) { margin-inline: 0; }
:where(#artifact-root article) :where(svg[viewBox],img) { max-width: 100%; height: auto; }
:where(#artifact-root) :where(img[data-photo-id]) {
  display: block;
  width: 100%;
  height: auto;
  border-radius: var(--app-artifact-radius-md);
}
#artifact-root img[data-photo-id]:not([src]), #artifact-root img[data-photo-id][hidden] { display: none; }
/* A stroke centered on the viewBox edge needs a little paint space.
   Keep the layout and explicit clipping of nested plots unchanged. */
@supports (overflow-clip-margin: 3px) {
  :where(.viz > svg[viewBox]:not([overflow])) {
    overflow: clip;
    overflow-clip-margin: 3px;
  }
}
.viz-readout {
  min-width: 0;
  font-size: 24px;
  font-weight: 600;
  line-height: 32px;
  letter-spacing: -.025em;
  text-align: center;
  text-wrap: balance;
}
/* Allow a changing caption to wrap without moving the slider under a finger. */
.viz-note { color: var(--app-artifact-text-secondary); font-size: 14px; min-height: 3em; text-wrap: pretty; }
.viz > label { font-size: 14px; font-weight: 500; line-height: 22px; color: var(--app-artifact-text-secondary); }
.viz > label > :is(output, .viz-value) { float: inline-end; font-weight: 600; color: var(--app-artifact-accent-ink); }
:where(.viz-controls) { display: flex; flex-wrap: wrap; gap: var(--app-artifact-space-2); align-items: center; }
:where(#artifact-root, .viz) :where(button, input, select, textarea) {
  max-width: 100%;
  margin: 0;
  font: 500 14px/1.4 var(--app-artifact-font-ui);
  font-variant-numeric: tabular-nums;
  color: var(--app-artifact-action);
  accent-color: var(--app-artifact-action);
  -webkit-tap-highlight-color: transparent;
}
:where(#artifact-root, .viz) :where(input:not([type=button],[type=submit],[type=reset]), select, textarea) {
  min-height: ${touchTarget}px;
  min-width: ${touchTarget}px;
}
/* Reserve room for the system back gesture. Auto margins shrink if the
   fragment supplies its own width, including an explicit 100%. */
$rangeSelector {
  display: block;
  width: calc(100% - 2 * var(--app-artifact-space-5));
  margin-inline: auto;
  touch-action: pan-y;
}
$_buttons {
  appearance: none;
  user-select: none;
  -webkit-user-select: none;
  /* WebKit needs auto height for multiline button labels to grow. */
  width: ${touchTarget}px;
  min-height: ${touchTarget}px;
  min-width: fit-content;
  padding: var(--app-artifact-space-1);
  background: var(--app-artifact-control);
  border: 0;
  border-radius: var(--app-artifact-radius-md);
  overflow-wrap: anywhere;
  text-wrap: balance;
  cursor: pointer;
}
:where(#artifact-root, .viz) :where(input:not([type]), input:is([type=text],[type=number],[type=search],[type=date],[type=time]), select, textarea) {
  padding: var(--app-artifact-space-2) var(--app-artifact-space-4);
  background: var(--app-artifact-panel);
  color: var(--app-artifact-text-primary);
  border: 1px solid var(--app-artifact-border-strong);
  border-radius: var(--app-artifact-radius-md);
  font-weight: 400;
}
/* Selection changes paint only. Keep the box stable under the finger. */
:where(#artifact-root, .viz) :where(button[data-variant], button[aria-pressed], input[type=reset], input[type=submit]) {
  padding-inline: var(--app-artifact-space-3);
}
:where(#artifact-root, .viz) :where(button[data-variant=quiet], input[type=reset]) {
  background: transparent;
  color: var(--app-artifact-text-secondary);
}
:where(#artifact-root, .viz) :where(button[data-variant=primary], input[type=submit], button[aria-pressed=true]) {
  background: var(--app-artifact-action);
  color: var(--app-artifact-on-action);
}
:where(#artifact-root button:is([data-variant=primary],[data-variant=quiet],[data-variant=icon]):not([hidden])) {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  gap: var(--app-artifact-space-2);
  width: auto;
  min-width: ${touchTarget}px;
  font-size: .9375rem;
  font-weight: 500;
  padding-inline: var(--app-artifact-space-4);
  vertical-align: middle;
}
:where(#artifact-root button[data-variant=primary]) {
  padding-inline: var(--app-artifact-space-5);
  font-weight: 600;
}
:where(#artifact-root button[data-variant=icon]) {
  flex: 0 0 auto;
  padding: var(--app-artifact-space-2);
  font-size: 1.125rem;
  border-radius: var(--app-artifact-radius-md);
}
:where(#artifact-root button[data-variant=icon]:not([aria-pressed=true])) {
  background: transparent;
  color: var(--app-artifact-text-secondary);
}
:where(#artifact-root, .viz) :where(button, input, select, textarea):focus-visible {
  outline: var(--app-artifact-focus-width) solid var(--app-artifact-accent);
  outline-offset: 2px;
}
:where(#artifact-root, .viz) :where(button, input, select, textarea):disabled {
  cursor: default;
  color: var(--app-artifact-disabled);
  background-color: var(--app-artifact-control);
}
:where(.viz-controls > button) { flex: 1 0 auto; }
:where(#artifact-root, .viz) :where([role=radiogroup]:has(> button[role=radio])) {
  display: flex;
  flex-wrap: wrap;
  position: relative;
  isolation: isolate;
  padding: var(--app-artifact-space-1);
  gap: var(--app-artifact-space-1);
  border-radius: var(--app-artifact-radius-md);
  background: var(--app-artifact-control);
  align-items: stretch;
}
:where(#artifact-root, .viz) :where([role=radiogroup][aria-orientation=vertical]) {
  flex-direction: column;
}
:where(#artifact-root, .viz) :where([role=radiogroup] > button[role=radio]) {
  flex: 1 0 auto;
  padding: var(--app-artifact-space-1);
  border-radius: var(--app-artifact-radius-sm);
  font-size: 14px;
  font-weight: 500;
  background: transparent;
  color: var(--app-artifact-text-secondary);
}
:where(#artifact-root, .viz) :where([role=radiogroup] > button[role=radio][aria-checked=true]) {
  color: var(--app-artifact-text-primary);
  background: var(--app-artifact-panel);
  box-shadow: var(--app-artifact-shadow-soft);
}
''';

  /// Lightweight application defaults. The layout helpers have zero
  /// specificity so custom layouts and the native hidden attribute still work.
  static const applicationStyle = '''
<style>
body {
  padding: var(--app-artifact-space-5, ${applicationInset}px);
  overflow-wrap: anywhere;
  line-height: 1.55;
}
:where(#artifact-root :is(input,select,textarea)) { font-size: 1rem; }
:where(#artifact-root :is(h1,h2,h3)) {
  font-weight: 600;
  line-height: 1.3;
  margin: 0;
  text-wrap: balance;
}
:where(#artifact-root h1) { font-size: 1.375rem; letter-spacing: -.02em; }
:where(#artifact-root h2) { font-size: 1.125rem; }
:where(#artifact-root h3) { font-size: 1rem; }
/* Opt-in rhythm for sections and labelled fields, with room for controls
   that have an intrinsic width. Leave unwrapped content to its author. */
:where(.app-stack:not([hidden]), .app-field:not([hidden])) {
  display: grid;
  grid-template-columns: minmax(0, 1fr);
  gap: var(--app-artifact-space-5);
  min-width: 0;
}
:where(.app-field) {
  gap: var(--app-artifact-space-2);
  font-size: .875rem;
  font-weight: 500;
}
:where(.app-stack > p, .app-field > p) { margin-block: 0; }
:where(.app-value) {
  font-size: clamp(1.75rem, 9vw, 2.5rem);
  font-weight: 600;
  line-height: 1.15;
  font-variant-numeric: tabular-nums;
  letter-spacing: -.025em;
}
:where(.app-meta) {
  color: var(--app-artifact-text-secondary);
  font-size: .875rem;
  line-height: 1.45;
  font-variant-numeric: tabular-nums;
}
:where(.app-empty:not([hidden])) {
  display: flex;
  flex-direction: column;
  align-items: center;
  justify-content: center;
  gap: var(--app-artifact-space-4);
  max-width: 26rem;
  margin-inline: auto;
  padding-block: clamp(2rem, 12vh, 7rem);
  text-align: center;
  text-wrap: pretty;
}
:where(.app-empty > p) { margin: 0; color: var(--app-artifact-text-secondary); }
:where(.app-empty > :is(figure, svg, img)) { margin: 0; max-width: 100%; }
:where(.app-list) { margin: 0; padding: 0; list-style: none; }
:where(.app-list > *) { padding-block: var(--app-artifact-space-4); }
:where(.app-list > * + *) { border-block-start: 1px solid var(--app-artifact-border-subtle); }
/* The summary is the tappable content. Native disclosure owns keyboard
   activation and open state, even before any application script runs. */
:where(#artifact-root details > summary) {
  min-height: ${touchTarget}px;
  cursor: pointer;
}
:where(details.app-detail > summary:not([hidden])) {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: var(--app-artifact-space-4);
  list-style: none;
}
:where(details.app-detail > summary)::-webkit-details-marker { display: none; }
:where(details.app-detail > summary)::after {
  content: "";
  flex: 0 0 auto;
  width: .4rem;
  height: .4rem;
  margin-inline-end: .5rem;
  border: solid var(--app-artifact-text-secondary);
  border-width: 0 1.5px 1.5px 0;
  transform: rotate(45deg);
}
:where(details.app-detail[open] > summary)::after { transform: rotate(225deg); }
:where(details.app-detail .app-meta) { display: block; margin-top: .25rem; }
:where(details.app-detail > .app-actions) { margin-top: var(--app-artifact-space-2); }
@media (prefers-reduced-motion: no-preference) {
  :where(html:not([data-artifact-reduced-motion=true]) details.app-detail > summary)::after {
    transition: transform var(--app-artifact-quick) var(--app-artifact-ease-out);
  }
}
:where(.app-row:not([hidden]), .app-actions:not([hidden])) {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: var(--app-artifact-space-3);
  min-width: 0;
}
:where(.app-actions:not([hidden])) {
  flex: 0 1 auto;
  flex-wrap: wrap;
  max-width: 100%;
  justify-content: flex-end;
  gap: 0;
}
/* Keep compact targets together while leaving a readable column for text. */
:where(.app-row > .app-actions) {
  flex-shrink: 0;
  max-width: calc(100% - 3em - var(--app-artifact-space-3));
}
:where(#artifact-root dialog) {
  width: min(26rem, 100% - 2 * var(--app-artifact-space-5));
  max-height: 85vh;
  margin: auto;
  overflow: auto;
  padding: var(--app-artifact-space-6);
  color: var(--app-artifact-text-primary);
  background: var(--app-artifact-panel);
  border: 0;
  border-radius: var(--app-artifact-radius-lg);
  box-shadow: var(--app-artifact-shadow-soft);
}
:where(#artifact-root dialog)::backdrop {
  background: color-mix(in srgb, var(--app-artifact-text-primary) 24%, transparent);
}
</style>
''';

  /// Paint-only WebView details. Keep vendor selectors out of the model prompt.
  static const controlPaint = '''
<style>
/* Shared choice indicator follows the current item, including RTL. */
[data-artifact-marker]::before {
  position: absolute;
  content: "";
  pointer-events: none;
  z-index: -1;
  top: 0;
  left: 0;
  transform: translate(var(--choice-x), var(--choice-y));
  width: var(--choice-w);
  height: var(--choice-h);
  border-radius: var(--app-artifact-radius-sm);
  background: var(--app-artifact-panel);
  box-shadow: var(--app-artifact-shadow-soft);
}
:where([role=radiogroup][data-artifact-marker] > button[role=radio]) {
  background: transparent;
  box-shadow: none;
}
$_buttons:where(:enabled:active) {
  box-shadow: inset 0 0 0 48px color-mix(in srgb, currentColor 13%, transparent);
}
@media (forced-colors: none) {
  @supports selector(input::-webkit-slider-thumb) {
    $rangeSelector {
      -webkit-appearance: none;
      appearance: none;
      overflow: hidden;
      background: transparent;
      border: 0;
      height: ${touchTarget}px;
      /* In WebView a drag starting on padding can miss the native track. */
      padding: 0;
      border-radius: ${touchTarget ~/ 2}px;
    }
    $rangeSelector::-webkit-slider-runnable-track {
      height: var(--app-artifact-space-1);
      background: color-mix(in srgb, var(--app-artifact-chart-1) 15%, transparent);
      border-radius: var(--app-artifact-radius-sm);
    }
    /* Draw the filled rail from the actual thumb. This also follows direct
       value assignments from a preset, with no JS reads during a drag. */
    $rangeSelector::-webkit-slider-thumb {
      -webkit-appearance: none;
      width: ${rangeThumbSize}px;
      height: ${rangeThumbSize}px;
      margin-top: calc((var(--app-artifact-space-1) - ${rangeThumbSize}px) / 2);
      border: 0;
      border-radius: 50%;
      background: radial-gradient(circle closest-side, var(--app-artifact-panel) 53%,
        var(--app-artifact-chart-1) 56% 65%, transparent 69%);
      border-image: linear-gradient(var(--app-artifact-chart-1) 0 0)
        0 1 / 10px 0 10px 100vw / 0 0 0 100vw;
    }
    $rangeSelector:where(:dir(rtl))::-webkit-slider-thumb {
      border-image-width: 10px 100vw 10px 0;
      border-image-outset: 0 100vw 0 0;
    }
    $rangeSelector:where(:active,[data-artifact-drag])::-webkit-slider-thumb {
      background-size: 114% 114%;
      background-position: center;
      box-shadow: 0 0 0 6px var(--app-artifact-accent-halo);
    }
  }
}
@media (prefers-reduced-motion: no-preference) {
  :where(html:not([data-artifact-reduced-motion=true])) $_buttons {
    transition: scale var(--app-artifact-quick) var(--app-artifact-ease-out),
      box-shadow var(--app-artifact-press) var(--app-artifact-ease-out);
  }
  :where(html:not([data-artifact-reduced-motion=true])) $_buttons:where(:enabled:active) {
    scale: .97;
    transition-duration: var(--app-artifact-press);
  }
  html:not([data-artifact-reduced-motion=true]) [data-artifact-marker=move]::before {
    transition: transform var(--app-artifact-quick) var(--app-artifact-ease-out),
      width var(--app-artifact-quick) var(--app-artifact-ease-out);
  }
  :where(html:not([data-artifact-reduced-motion=true])) $rangeSelector::-webkit-slider-thumb {
    transition: box-shadow var(--app-artifact-press) var(--app-artifact-ease-out);
  }
}
</style>
''';
}
