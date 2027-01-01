import '../models/chat/chat_attachment.dart';
import '../models/context/model_content_part.dart';
import '../models/context/planner_context_carrier.dart';
import 'session_context_service.dart';

/// Governs visual/media payloads across multi-turn history so long multimodal
/// sessions stay bounded without losing awareness of earlier visual assets.
class MultimodalContextGovernor {
  const MultimodalContextGovernor({
    this.defaultKeepRecentVisualTurns = 2,
    this.defaultMaxHistoryVisualTokens = 6000,
  });

  final int defaultKeepRecentVisualTurns;
  final int defaultMaxHistoryVisualTokens;

  /// Iterates from newest to oldest history turn, preserving full inline image
  /// attachments for turns within both [keepRecentVisualTurns] and
  /// [maxHistoryVisualTokens].
  ///
  /// Older visual turns (or turns that would exceed the visual token budget)
  /// have inline image attachments on [SyntheticCarrier] (`user` and
  /// `toolResult`) replaced with compact, deterministic text stubs while
  /// emptying `attachments` so old images are not re-encoded on every turn.
  List<SessionContextTurnSegment> applyHistoryVisualDecay(
    List<SessionContextTurnSegment> recentSegments, {
    int? keepRecentVisualTurns,
    int? maxHistoryVisualTokens,
  }) {
    if (recentSegments.isEmpty) {
      return const <SessionContextTurnSegment>[];
    }
    final maxVisualTurns =
        keepRecentVisualTurns ?? defaultKeepRecentVisualTurns;
    final maxVisualTokens =
        maxHistoryVisualTokens ?? defaultMaxHistoryVisualTokens;

    final result = List<SessionContextTurnSegment>.of(recentSegments);
    var keptVisualTurns = 0;
    var usedVisualTokens = 0;

    for (var i = recentSegments.length - 1; i >= 0; i -= 1) {
      final segment = recentSegments[i];
      final turnVisualTokens = _segmentVisualTokens(segment);
      if (turnVisualTokens <= 0) {
        continue;
      }

      final canKeepTurn = keptVisualTurns < maxVisualTurns &&
          usedVisualTokens + turnVisualTokens <= maxVisualTokens;
      if (canKeepTurn) {
        keptVisualTurns += 1;
        usedVisualTokens += turnVisualTokens;
        continue;
      }

      result[i] = _decaySegment(segment);
    }

    return List<SessionContextTurnSegment>.unmodifiable(result);
  }

  /// Produces concise, deterministic plain-text media fact lines so history
  /// compaction preserves which images or documents were shared or inspected
  /// without ever embedding base64 payloads or host filesystem paths.
  static String formatMediaFactsForSummary(List<ChatAttachment> attachments) {
    if (attachments.isEmpty) {
      return '';
    }
    final lines = <String>[];
    for (final attachment in attachments) {
      final fileName = _normalizedFileName(attachment);
      final parts = <String>[
        attachment.kind.name,
        'file: $fileName',
      ];
      if (attachment.kind == ChatAttachmentKind.image) {
        final dims = _dimensionsOf(attachment);
        if (dims != null) {
          parts.add('dimensions: ${dims.width}x${dims.height}');
        }
      }
      final agentPath = _agentWorkspacePathOf(attachment);
      if (agentPath != null) {
        parts.add('path: $agentPath');
      }
      lines.add('[Media asset: ${parts.join(', ')}]');
    }
    return lines.join('\n');
  }

  /// Formats one deterministic stub line for a decayed image attachment.
  static String formatDecayedImageStub(
    ChatAttachment attachment, {
    int? width,
    int? height,
  }) {
    final fileName = _normalizedFileName(attachment);
    final dims = _dimensionsOf(attachment, width: width, height: height);
    final dimsSuffix = dims != null ? ' (${dims.width}x${dims.height})' : '';
    final agentPath = _agentWorkspacePathOf(attachment);
    final pathSuffix = agentPath != null
        ? ', path: $agentPath. Use Read if you need to re-inspect it visually.'
        : '.';
    return '[Earlier image attachment omitted to save context: '
        '$fileName$dimsSuffix$pathSuffix]';
  }

  static int _segmentVisualTokens(SessionContextTurnSegment segment) {
    var total = 0;
    for (final carrier in segment.carriers) {
      if (carrier is! SyntheticCarrier) continue;
      if (carrier.role != SyntheticRole.user &&
          carrier.role != SyntheticRole.toolResult) {
        continue;
      }
      for (final part in carrier.parts.whereType<ImageContentPart>()) {
        total += part.estimatedTokens;
      }
    }
    return total;
  }

  static SessionContextTurnSegment _decaySegment(
    SessionContextTurnSegment segment,
  ) {
    final decayedCarriers = <PlannerContextCarrier>[];
    var changed = false;

    for (final carrier in segment.carriers) {
      if (carrier is! SyntheticCarrier ||
          (carrier.role != SyntheticRole.user &&
              carrier.role != SyntheticRole.toolResult)) {
        decayedCarriers.add(carrier);
        continue;
      }
      final imageParts =
          carrier.parts.whereType<ImageContentPart>().toList(growable: false);
      if (imageParts.isEmpty && carrier.attachments.isEmpty) {
        decayedCarriers.add(carrier);
        continue;
      }

      changed = true;
      final stubs = <String>[
        for (final part in imageParts)
          formatDecayedImageStub(
            part.attachment,
            width: part.resolvedWidth,
            height: part.resolvedHeight,
          ),
      ];
      final baseContent = carrier.content.trimRight();
      final stubBlock = stubs.join('\n');
      final mergedContent = baseContent.isEmpty
          ? stubBlock
          : (stubBlock.isEmpty ? baseContent : '$baseContent\n$stubBlock');

      if (carrier.role == SyntheticRole.user) {
        decayedCarriers.add(
          SyntheticCarrier.user(
            mergedContent,
            attachments: const <ChatAttachment>[],
          ),
        );
      } else {
        decayedCarriers.add(
          SyntheticCarrier.toolResult(
            toolCallId: carrier.toolCallId ?? '',
            content: mergedContent,
            attachments: const <ChatAttachment>[],
          ),
        );
      }
    }

    if (!changed) {
      return segment;
    }

    final estimatedTokens = decayedCarriers.fold<int>(
      0,
      (total, carrier) => total + carrier.estimatedTokens,
    );
    return SessionContextTurnSegment(
      turnId: segment.turnId,
      messages: segment.messages,
      carriers: List<PlannerContextCarrier>.unmodifiable(decayedCarriers),
      estimatedTokens: estimatedTokens,
      deliveredAnswer: segment.deliveredAnswer,
    );
  }

  static String _normalizedFileName(ChatAttachment attachment) {
    final trimmed = attachment.fileName.trim();
    if (trimmed.isNotEmpty) {
      return trimmed;
    }
    return attachment.kind == ChatAttachmentKind.image ? 'image' : 'document';
  }

  static ({int width, int height})? _dimensionsOf(
    ChatAttachment attachment, {
    int? width,
    int? height,
  }) {
    final part = ImageContentPart(attachment, width: width, height: height);
    final w = part.resolvedWidth;
    final h = part.resolvedHeight;
    if (w != null && h != null && w > 0 && h > 0) {
      return (width: w, height: h);
    }
    return null;
  }

  /// Extracts an agent-visible `/workspaces/...` path if present.
  /// Never returns host filesystem paths, `file://` URIs, or data URLs.
  static String? _agentWorkspacePathOf(ChatAttachment attachment) {
    final candidates = <Object?>[
      attachment.providerFileRefJson?['agent_path'],
      attachment.providerFileRefJson?['agentPath'],
      attachment.providerFileRefJson?['workspace_path'],
      attachment.providerFileRefJson?['path'],
      attachment.localPath,
    ];
    for (final candidate in candidates) {
      if (candidate is! String) continue;
      final trimmed = candidate.trim();
      if (trimmed.startsWith('/workspaces/')) {
        return trimmed;
      }
    }
    return null;
  }
}
