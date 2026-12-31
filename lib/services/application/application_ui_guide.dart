import '../artifact/artifact_host_style_builder.dart';

/// Application design decisions and optional patterns exposed only on request.
/// The creator's tool schema stays independent of the layout the author chooses.
abstract final class ApplicationUiGuide {
  static const _inset = ArtifactHostStyleBuilder.applicationInset;
  static const _target = ArtifactHostStyleBuilder.touchTarget;

  /// Judge the design by what a person can see and do in real use.
  static const layout = [
    'Design the first view around what the user came to see or do. Make that content distinctive with scale, precise detail and aligned whitespace. Skip repeated titles, explanatory filler and stacks of equal cards.',
    'Style boundary: in utility mode, default to the host surface, typography and --app-artifact-* theme tokens so tools blend with light/dark mode; custom domain styling is welcome when the task or user calls for it. In immersive mode (games, 3D worlds, creative canvases, simulations), choose any visual art direction, palette, atmosphere, lighting and custom HUD that best serves the experience instead of forcing a form look.',
    'Follow the user’s language and circumstances. In utility mode treat the native title bar as part of the design; in immersive mode let the canvas or stage fill 100dvh, respect var(--app-safe-top/right/bottom/left), and never place HUD controls under the top-right host capsule (reserve padding-right: calc(var(--app-capsule-width) + 16px) on top bars, or place top-right controls below calc(var(--app-safe-top) + var(--app-capsule-height) + 16px)).',
    'Let the task shape the composition. For direct manipulation or gameplay, make the subject itself the working surface. Keep required actions discoverable by touch without hover, and reveal secondary actions on demand.',
  ];

  /// Small independent examples use the same classes as the actual WebView.
  static const markup = '''
<!-- Host provides back, title/capsule, type, theme, safe-area vars (--app-safe-top/right/bottom/left), immersive capsule clearance (--app-capsule-width, --app-capsule-height), and ${_inset}px outer padding in utility mode (0px full-bleed in immersive mode). -->
<main id="artifact-root"><!-- your fragment here --></main>
Independent built-ins for static or dynamically created UI. Combine only those that fit:
<section class="app-stack"><span class="app-meta">…</span><output class="app-value">…</output></section>
<label class="app-field">…<input></label>
<div class="app-row"><span>…</span><button data-variant="quiet">…</button></div>
<div class="app-list"><details class="app-detail"><summary>…</summary><div class="app-actions">…</div></details></div>
Zero-specificity offline utility classes are also available (flex, grid, grid-cols-2/3, items-center, justify-between, gap-1..4, p-2..6, px-2..4, py-1..3, rounded-sm/md/lg/full, surface, panel, glass, badge, pill, text-xs..2xl, font-medium/semibold/bold, w-full, h-full, relative, absolute, inset-0, z-10/20, tabular-nums, sr-only).
.app-stack spaces sections, .app-list separates items, .app-detail supplies native disclosure, .app-empty centers a first action. Use inline UI or dialog.showModal() and dialog.close(). The sandbox blocks alert(), confirm() and prompt().
''';

  /// Host features that matter on a touch screen.
  static const rendering = [
    'Built-in controls (button data-variant="primary"|"quiet"|"icon", native inputs, sliders) and host tokens (var(--app-artifact-text-primary), --app-artifact-text-secondary, --app-artifact-surface, --app-artifact-border-subtle, --app-artifact-action, --app-artifact-on-action, --app-artifact-chart-1..-5) are ready defaults for utility apps. In immersive or custom-themed apps, feel free to define your own palette, materials and custom controls while keeping text readable against its actual background.',
    'Label fields, preserve focus and keep touch targets at least ${_target}px across. Allow for the keyboard in input screens and keep controls responsive in both portrait and landscape. Honor data-artifact-reduced-motion (or use window.artifactMotion(ms, paint, done)).',
    'For games and simulations, synthesize tactile sound effects offline with Web Audio API (unlock AudioContext inside a user gesture), offload heavy AI/physics to offline Blob Web Workers (worker-src blob:), and pair actions with artifact.haptics.impact/selection/notification.',
  ];

  /// Close the projected guide with a concrete check at the point of use.
  static const review =
      'Before writing, picture the real phone viewport (about 390px wide in portrait, or full landscape stage when locked) with real inputs. Trace the first render, a repeated action and a return visit. Check the same data fields drive display, interaction and saved state, and keep the primary canvas or task front and center.';
}
