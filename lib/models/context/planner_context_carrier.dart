import '../chat_turn.dart';
import '../chat/chat_attachment.dart';
import '../llm/raw_assistant_token_estimator.dart';
import 'model_content_part.dart';

/// Role of a synthetic (our-side) carrier.
///
/// Provider-captured assistant turns use [RawAssistantCarrier] instead.
enum SyntheticRole { system, user, toolResult }

/// One element in the planner request context.
///
/// Sealed so that adapters can switch over the closed set when materializing
/// carriers into provider wire format.
sealed class PlannerContextCarrier {
  const PlannerContextCarrier();

  /// Rough token estimate used by [SessionTokenBudgetService].
  int get estimatedTokens;
}

/// A carrier produced by our side: system prompts, user inputs, tool results,
/// runtime context, compaction snapshot summaries.
///
/// Adapters convert these into the provider's wire shape using their own
/// knowledge of role mapping.
class SyntheticCarrier extends PlannerContextCarrier {
  final SyntheticRole role;
  final String content;
  final String? toolCallId;
  final List<ChatAttachment> attachments;
  final List<ModelContentPart>? _parts;

  const SyntheticCarrier._({
    required this.role,
    required this.content,
    this.toolCallId,
    this.attachments = const <ChatAttachment>[],
    List<ModelContentPart>? parts,
  }) : _parts = parts;

  const SyntheticCarrier.system(String content)
      : this._(role: SyntheticRole.system, content: content);

  const SyntheticCarrier.user(
    String content, {
    List<ChatAttachment> attachments = const <ChatAttachment>[],
  }) : this._(
          role: SyntheticRole.user,
          content: content,
          attachments: attachments,
        );

  const SyntheticCarrier.toolResult({
    required String toolCallId,
    required String content,
    List<ChatAttachment> attachments = const <ChatAttachment>[],
  }) : this._(
          role: SyntheticRole.toolResult,
          content: content,
          toolCallId: toolCallId,
          attachments: attachments,
        );

  factory SyntheticCarrier.fromParts({
    required SyntheticRole role,
    required List<ModelContentPart> parts,
    String? toolCallId,
  }) {
    final textBuffer = StringBuffer();
    final extractedAttachments = <ChatAttachment>[];
    for (final part in parts) {
      switch (part) {
        case TextContentPart(:final text):
          if (textBuffer.isNotEmpty && text.isNotEmpty) {
            textBuffer.write('\n');
          }
          textBuffer.write(text);
        case ImageContentPart(:final attachment):
          extractedAttachments.add(attachment);
      }
    }
    return SyntheticCarrier._(
      role: role,
      content: textBuffer.toString(),
      toolCallId: toolCallId,
      attachments: List<ChatAttachment>.unmodifiable(extractedAttachments),
      parts: List<ModelContentPart>.unmodifiable(parts),
    );
  }

  /// Structured multimodal parts for this carrier.
  List<ModelContentPart> get parts {
    final explicit = _parts;
    if (explicit != null) {
      return explicit;
    }
    return List<ModelContentPart>.unmodifiable([
      if (content.isNotEmpty) TextContentPart(content),
      for (final attachment in attachments)
        if (attachment.kind == ChatAttachmentKind.image)
          ImageContentPart(attachment),
    ]);
  }

  @override
  int get estimatedTokens =>
      parts.fold<int>(0, (total, part) => total + part.estimatedTokens);
}

/// A previous assistant turn captured at parse time, stored verbatim in the
/// provider's wire shape.
///
/// Adapters splice [rawJson] into outbound requests byte-identically. The
/// [apiStyle] guards against cross-provider message smuggling.
class RawAssistantCarrier extends PlannerContextCarrier {
  final ChatTurnProviderStyle apiStyle;
  final Map<String, dynamic> rawJson;

  const RawAssistantCarrier({
    required this.apiStyle,
    required this.rawJson,
  });

  static const _estimator = RawAssistantTokenEstimator();

  @override
  int get estimatedTokens => _estimator.estimate(rawJson);
}
