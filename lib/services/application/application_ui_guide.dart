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
    'Follow the user’s language, style and circumstances. Treat the native title bar as part of the design. Begin with the useful content or action. What must stand out at a glance? What should stay within reach during repeated use?',
    'Let the task shape the composition. Emphasize an outcome with expressive type or a precise drawing. Align peers for comparison. For direct manipulation, make the subject itself the working surface. Use custom layouts where they communicate better.',
    'Group by proximity. Keep labels and units near their values. Use quieter type for context and align changing numbers. Use a surface boundary only where it separates distinct work.',
    'Keep the frequent path direct. Where a row of actions would crowd out the content, reveal occasional actions on selection or in an editor. Make required actions discoverable by touch without hover.',
  ];

  /// Small independent examples use the same classes as the actual WebView.
  static const markup = '''
<!-- Host provides back, title, type, theme and ${_inset}px outer padding. -->
<main id="artifact-root"><!-- your fragment here --></main>
Independent built-ins for static or dynamically created UI. Combine only those that fit:
<section class="app-stack"><span class="app-meta">…</span><output class="app-value">…</output></section>
<label class="app-field">…<input></label>
<div class="app-row"><span>…</span><button data-variant="quiet">…</button></div>
<div class="app-list"><details class="app-detail"><summary>…</summary><div class="app-actions">…</div></details></div>
.app-stack spaces sections, .app-list separates items, .app-detail supplies native disclosure, .app-empty centers a first action. Use inline UI or dialog.showModal() and dialog.close(). The sandbox blocks alert(), confirm() and prompt().
''';

  /// Host features that matter on a touch screen.
  static const rendering = [
    ArtifactGuidelineContractBuilder.controlGuide,
    'Use theme colors via var(--app-artifact-text-primary), --app-artifact-text-secondary, --app-artifact-surface, --app-artifact-border-subtle and --app-artifact-chart-1 through -5. Pair --app-artifact-action with --app-artifact-on-action. Check contrast on the actual background.',
    'Label fields, preserve focus and keep targets at least ${_target}px across. Allow for the keyboard. Keep labels, controls and feedback in sync with the current state. For transitions window.artifactMotion(ms, paint, done) passes eased progress to paint and honors reduced motion.',
  ];

  /// Close the projected guide with a concrete check at the point of use.
  static const review =
      'Before writing, picture a typical phone (about 390px wide, ${390 - 2 * _inset}px of content). Trace the first render with the user’s actual inputs, a repeated action and a return visit. Check the same data fields drive display, interaction and saved state. Simplify anything competing with the work.';
}
