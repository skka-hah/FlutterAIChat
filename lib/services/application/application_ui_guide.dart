import '../artifact/artifact_guideline_contract_builder.dart';
import '../artifact/artifact_host_style_builder.dart';

/// Application design decisions and optional patterns exposed only on request.
/// The creator's tool schema stays independent of the layout the author chooses.
abstract final class ApplicationUiGuide {
  static const _inset = ArtifactHostStyleBuilder.applicationInset;
  static const _target = ArtifactHostStyleBuilder.touchTarget;

  /// Judge the design by what a person can see and do in real use.
  static const layout = [
    ArtifactGuidelineContractBuilder.compositionGuide,
    'Follow the user’s language, style and circumstances. In utility mode treat the native title bar as part of the design; in immersive mode let the canvas or stage fill 100dvh, respect var(--app-safe-top/right/bottom/left), and leave the top-right floating capsule zone unobstructed. Begin with the useful content or action.',
    'Let the task shape the composition. Emphasize an outcome with expressive type or a precise drawing. Align peers for comparison. For direct manipulation or gameplay, make the subject itself the working surface. Use custom layouts where they communicate better.',
    'Group by proximity. Keep labels and units near their values. Use quieter type for context and align changing numbers. Use a surface boundary only where it separates distinct work.',
    'Keep the frequent path direct. Where a row of actions would crowd out the content, reveal occasional actions on selection or in an editor. Make required actions discoverable by touch without hover.',
  ];

  /// Small independent examples use the same classes as the actual WebView.
  static const markup = '''
<!-- Host provides back, title/capsule, type, theme, safe-area vars (--app-safe-top/right/bottom/left), and ${_inset}px outer padding in utility mode (0px full-bleed in immersive mode). -->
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
    ArtifactGuidelineContractBuilder.controlGuide,
    'Use theme colors via var(--app-artifact-text-primary), --app-artifact-text-secondary, --app-artifact-surface, --app-artifact-border-subtle and --app-artifact-chart-1 through -5. Pair --app-artifact-action with --app-artifact-on-action. Check contrast on the actual background.',
    'Label fields, preserve focus and keep targets at least ${_target}px across. Allow for the keyboard. Keep labels, controls and feedback in sync with the current state. For transitions window.artifactMotion(ms, paint, done) passes eased progress to paint and honors reduced motion.',
    'For games and simulations, synthesize tactile sound effects offline with Web Audio API (unlock AudioContext inside a user gesture), offload heavy AI/physics to offline Blob Web Workers (worker-src blob:), and pair actions with artifact.haptics.impact/selection/notification.',
  ];

  /// Close the projected guide with a concrete check at the point of use.
  static const review =
      'Before writing, picture a typical phone (about 390px wide, ${390 - 2 * _inset}px of content). Trace the first render with the user’s actual inputs, a repeated action and a return visit. Check the same data fields drive display, interaction and saved state. Simplify anything competing with the work.';
}
