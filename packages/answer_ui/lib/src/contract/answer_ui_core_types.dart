// Pure-Dart core contract types (zero Flutter dependency) so CLI validators,
// headless benchmarks, and non-UI runtimes can use `answer_ui_core.dart`.

/// User-selectable visual density preference for model answers.
enum AnswerUiDensity {
  /// Automatically compose rich native UI when it improves clarity or actionability.
  autoRich,

  /// Prefer plain Markdown prose unless the user explicitly asks for visuals or tools.
  simpleText,
}

/// Supported prompt locales for engine-generated model instructions.
enum AnswerUiLocale {
  english,
  chinese,
}

/// DSL argument syntax preference (evaluated empirically in Stage 1).
enum UiSyntaxStyle {
  /// Pure positional arguments aligned with OpenUI Lang (e.g. `Slider($x, "Days", 1, 14, 1, "d")`).
  positional,

  /// Core required arguments positional, optional arguments named (e.g. `Slider($x, "Days", min: 1, max: 14, unit: "d")`).
  mixedNamed,
}

/// Controlled media asset resolved strictly by the host for the owning turn.
abstract class AnswerUiMediaAsset {
  const AnswerUiMediaAsset();
}

/// Verified photo reference returned by a tool in the same turn.
final class AnswerUiPhotoAsset extends AnswerUiMediaAsset {
  const AnswerUiPhotoAsset({
    required this.id,
    required this.url,
    this.description = '',
    this.sourceLabel = '',
  });

  final String id;
  final String url;
  final String description;
  final String sourceLabel;
}

/// Explicit, user-triggered action emitted by an Answer UI block.
///
/// Engines must never send messages implicitly; host apps handle these explicitly.
sealed class AnswerUiHostAction {
  const AnswerUiHostAction();
}

/// Copy formatted result text to clipboard.
final class AnswerUiCopyAction extends AnswerUiHostAction {
  const AnswerUiCopyAction(this.text);
  final String text;
}

/// Populate the composer draft without auto-sending.
final class AnswerUiInsertDraftAction extends AnswerUiHostAction {
  const AnswerUiInsertDraftAction(this.text);
  final String text;
}

/// Open a full-screen preview for a verified photo.
final class AnswerUiOpenPhotoAction extends AnswerUiHostAction {
  const AnswerUiOpenPhotoAction(this.photo);
  final AnswerUiPhotoAsset photo;
}

/// Open a host-approved link destination.
final class AnswerUiOpenLinkAction extends AnswerUiHostAction {
  const AnswerUiOpenLinkAction(this.uri);
  final Uri uri;
}

/// Port 1: Provides system-prompt fragments derived from the engine's catalog.
abstract interface class AnswerUiPromptPort {
  String buildSystemPrompt({
    required AnswerUiLocale locale,
    required AnswerUiDensity density,
  });
}

/// Port 2: Identifies fenced Answer UI blocks in Markdown without leaking DSL internals.
abstract interface class AnswerUiFencePort {
  /// Fence info tag, e.g. `ui`.
  String get fenceTag;

  /// Fast check before invoking full parsing.
  bool mayContainBlock(String markdown);
}

/// Pure-Dart photo resolver subset used by text projection and non-UI runtimes.
abstract interface class AnswerUiPhotoResolver {
  AnswerUiPhotoAsset? resolvePhoto(String photoId);
}
