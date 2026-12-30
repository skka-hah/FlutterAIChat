import '../../models/artifact/artifact_guideline_contract.dart';
import '../../theme/app_theme_spec.dart';
import 'artifact_host_style_builder.dart';
import 'artifact_icons.dart';
import 'artifact_theme_token_mapper.dart';

/// Describes the host capabilities available to model-authored visuals.
class ArtifactGuidelineContractBuilder {
  const ArtifactGuidelineContractBuilder();

  /// Both guides describe implementation details for the authoring step.
  static const authoringNote =
      'Use this guide privately to author the source. When ready, issue the '
      'tool call directly with no text preamble. Discuss features, limitations '
      'and user choices in chat. Explain implementation only if the user asks '
      'or needs it to act.';

  /// Shared visual hierarchy. Each surface defines its own task and framing.
  static const compositionGuide =
      'Design the first view around what the user came to see or do. '
      'Make that content distinctive with scale, precise detail and aligned whitespace. '
      'Use the host surface and typography. Skip repeated titles, explanatory filler, '
      'stacks of equal cards and decorative badges. Reserve color for meaning and '
      'pair it with a label or shape. Reveal secondary detail in context.';

  /// Both HTML surfaces expose the same native-feeling control variants.
  static const controlGuide =
      'Use native fields, sliders and buttons with host styles and interaction states. '
      'For one prominent action use <button data-variant="primary">…</button>, "quiet" for text or '
      '<button data-variant="icon" aria-label="…"><i data-lucide="ellipsis">…</i></button> '
      'for a compact action. Show feedback where the result changes.';

  /// Describes the embedding environment without prescribing a visual design.
  ArtifactGuidelineContract build({
    required AppThemeSpec spec,
  }) {
    const target = ArtifactHostStyleBuilder.touchTarget;
    final variables = ArtifactThemeTokenMapper.fromSpec(spec);
    final hostStyles = const ArtifactHostStyleBuilder().buildStyleBlock(
      variables,
      includeControls: false,
    );

    return ArtifactGuidelineContract(
      usage:
          'Plan what the reader needs to see. Use drawings for relationships and real photos for appearance. If seeing the subjects would help the reader recognize or choose them, gather representative photos with image_search before writing, unless you already have suitable references. Skip photos that add no information. Return only the content of #artifact-root for the next create_visualization call. The host supplies the title, surrounding page and styles. Make the initial visual readable without interaction. When the visual illustrates a point in a longer answer, show that point here and give the surrounding explanation in the answer. $authoringNote',
      hostMarkupContract: '''
<!-- Provided by the app. Reference the variables, do not copy this wrapper. -->
<html>
  <head>
$hostStyles
  </head>
  <body>
    <div id="artifact-root"><!-- your fragment here --></div>
  </body>
</html>
''',
      layoutConstraints: const <String>[
        'Check the composition at a narrow phone width of 320 CSS px. For a full-width SVG, a 320-unit viewBox width makes one drawing unit correspond to one CSS pixel. The conversation handles vertical swipes. Avoid nested scrolling.',
        'The answer can grow vertically. Include the complete visual even when it extends below the fold. Fit the frame to the content with a small margin. Give distinct views their own space so they stay visible through the full range of motion.',
      ],
      renderingRules: <String>[
        compositionGuide,
        ArtifactIcons.guide,
        controlGuide,
        'Choose a composition that reveals the subject and its relationships. Give the subject visual priority through scale and detail. Place short labels nearby on clear backgrounds. Keep at least 4.5:1 contrast between text and its actual background across states. Keep labels legible as the artwork changes opacity. Preserve meaningful positions, proportions and values. Mark approximations when precision matters.',
        'Close the first meaningful part of the markup early so it can appear during generation. A top-level SVG with viewBox fills the host width. For progressive SVG detail, use sibling <g> elements directly under <svg>. Put all scripts last.',
        'Check the initial content with scripts off. For SVG, include objects, labels, positions, transforms and values in the markup. If scripted, start from the same initial state. For Canvas, skip placeholders and draw on initialization.',
        'Keep labels at least ${ArtifactHostStyleBuilder.labelFontSize} CSS px after scaling. At other scales compensate for available width / viewBox width and any additional transforms. Reserve space for the longest text at edges and during motion. Use wrapping HTML for longer explanations.',
        'Use self-contained inline SVG, Canvas, CSS and plain JavaScript. For Canvas colors, read a host variable from a DOM element, e.g. getComputedStyle(document.documentElement).getPropertyValue("--app-artifact-accent").trim(). Assign the resolved value to fillStyle or strokeStyle.',
        'HTML photos require a matching photoId from image_search or fetch_webpage this turn. Use <img data-photo-id="exact photoId" alt="description"> without src. Place photos beside the information they explain. Reserve their proportions with CSS aspect-ratio and object-fit. Keep text useful if a photo fails.',
        'If the purpose is to watch a process, start the motion automatically, respecting reduced motion. Keep related parts and labels in sync. Check that the picture and explanation agree at the start, in between and at the extremes.',
        'If the goal depends on user input, prefer direct manipulation of the relevant object. When that is sufficient, omit secondary ways to set the same state. Show the result immediately throughout the gesture. If touch is needed, use non-overlapping touch targets of at least $target × $target CSS px. Size the visual content inside each target independently.',
        'If animating a transition, CSS or window.artifactMotion(durationMs, paint, onFinish) are available. In paint(eased, linear) interpolate from a fixed start to the target. Both values reach 1 before the optional callback. The helper honors reduced motion and returns a cancel function.',
        'Use unique IDs. If using scripts, check script syntax and references. Verify that each selector resolves to its intended target before use. Trace the calls from initialization or input through state changes to the visible effect, including repeated use.',
      ],
    );
  }
}
