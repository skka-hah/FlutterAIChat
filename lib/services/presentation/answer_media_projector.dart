import '../../models/chat/answer_media.dart';
import '../../models/chat/assistant_turn_block.dart';
import '../../models/chat_message.dart';
import '../../models/response/message_content_type.dart';
import '../../models/tool/tool_result.dart';
import '../web_search_images.dart';

/// Positions media in answers using the loaded local tool receipts as evidence.
class AnswerMediaProjector {
  AnswerMediaProjector({
    required List<ChatMessage> messages,
    required List<AssistantTurnBlock> artifactBlocks,
  })  : _messages = messages,
        _artifactBlocks = artifactBlocks;

  final List<ChatMessage> _messages;
  final List<AssistantTurnBlock> _artifactBlocks;
  final _savedClaims = <int>{};
  final _photosByMessage = <int, List<(String, ResolvedAnswerPhoto)>>{};

  late final _messagesById = {
    for (final message in _messages)
      if (message.id case final id?) id: message,
  };

  late final _visualizationsByMessage = {
    for (final block in _artifactBlocks)
      if (block.artifactProjection case final artifact?)
        if (!artifact.isApplication && !artifact.isRuntimePreview)
          if (artifact.sourceMessageId case final id?)
            id: ResolvedAnswerVisualization(
              projection: artifact,
              logicalId: block.logicalId,
            ),
  };

  late final _receiptsByTurn = _indexReceipts();

  /// Resolve saved answers once for each history revision.
  List<AssistantTurnBlock> projectSaved(List<AssistantTurnBlock> blocks) {
    _savedClaims.clear();
    return [
      for (final block in blocks)
        if (block.type == AssistantTurnBlockType.finalResponse &&
            block.payload?['isFinalAnswer'] == true &&
            _mayContainMedia(block))
          _withMedia(block, _savedClaims, runtime: false)
        else
          block,
    ];
  }

  /// An unclaimed visualization remains visible in its original timeline row.
  bool claimedBySavedAnswer(AssistantTurnBlock artifact) =>
      _savedClaims.contains(artifact.artifactProjection?.sourceMessageId);

  /// Apply live placement after preview takeover has removed obsolete rows.
  List<AssistantTurnBlock> projectRuntime(
    List<AssistantTurnBlock> blocks,
    List<AssistantTurnBlock> liveAnswers,
  ) {
    final candidates = liveAnswers.where((block) =>
        block.type == AssistantTurnBlockType.finalResponse &&
        block.payload?['isRuntimePreview'] == true &&
        block.payload?['isTerminal'] != false &&
        _mayContainMedia(block));
    if (candidates.isEmpty) return blocks;
    final updates = <AssistantTurnBlock, AssistantTurnBlock>{};
    final claims = {..._savedClaims};
    for (final block in candidates) {
      if (!blocks.contains(block)) continue;
      final projected = _withMedia(block, claims, runtime: true);
      if (!identical(projected, block)) updates[block] = projected;
    }
    if (updates.isEmpty) return blocks;
    return [
      for (final block in blocks)
        if (!claims.contains(block.artifactProjection?.sourceMessageId))
          updates[block] ?? block,
    ];
  }

  static bool _mayContainMedia(AssistantTurnBlock block) =>
      block.text?.contains('answer-media') == true;

  Map<int, List<ChatMessage>> _indexReceipts() {
    final indexed = <int, List<ChatMessage>>{};
    for (final message in _messages) {
      final messageId = message.id;
      final data = message.payloadJson;
      final agentTurn = data?['agentTurnId'];
      final toolName = data?['toolName'];
      if (messageId == null ||
          messageId <= 0 ||
          !message.isAssistant ||
          message.status != MessageStatus.completed ||
          message.contentType != MessageContentType.toolResult ||
          data?['status'] != ToolExecutionStatus.success.name ||
          toolName is! String ||
          (toolName != 'create_visualization' &&
              !providesWebPhotos(toolName)) ||
          agentTurn is! int ||
          agentTurn <= 0) {
        continue;
      }
      (indexed[agentTurn] ??= []).add(message);
    }
    for (final receipts in indexed.values) {
      receipts.sort(compareChatMessagesForTimeline);
    }
    return indexed;
  }

  AssistantTurnBlock _withMedia(
    AssistantTurnBlock block,
    Set<int> claims, {
    required bool runtime,
  }) {
    final source = _messagesById[block.payload?['sourceMessageId']];
    final attempt = runtime
        ? int.tryParse(block.payload?['streamTurnId']?.toString() ?? '')
        : source?.payloadJson?['agentTurnId'];
    if (attempt is! int ||
        (!runtime && source?.status != MessageStatus.completed)) {
      return block;
    }
    final candidates = _receiptsByTurn[attempt];
    if (candidates == null) return block;
    final references = parseAnswerMediaReferences(block.text!);
    if (references.isEmpty) return block;
    final earlier = candidates.where((receipt) => source == null
        ? !receipt.timestamp.isAfter(block.createdAt)
        : compareChatMessagesForTimeline(receipt, source) < 0);
    late final photos = _photos(earlier);
    late final visuals = _visualizations(earlier);
    final resolved = <int, ResolvedAnswerMedia>{};
    final shownPhotos = <String>{};
    for (final entry in references) {
      final reference = entry.reference;
      switch (reference.kind) {
        case AnswerMediaKind.photo:
          final photo = photos[reference.id];
          if (photo != null && shownPhotos.add(reference.id)) {
            resolved[entry.line] = photo;
          }
        case AnswerMediaKind.visualization:
          final matches = visuals[reference.id];
          if (matches == null || matches.length != 1) continue;
          final visualization = matches.single;
          final projection = visualization.projection;
          if (projection.source?.trim().isNotEmpty != true ||
              !claims.add(projection.sourceMessageId!)) {
            continue;
          }
          resolved[entry.line] = visualization;
      }
    }
    return resolved.isEmpty
        ? block
        : block.copyWith(answerMediaByLine: Map.unmodifiable(resolved));
  }

  Map<String, ResolvedAnswerPhoto> _photos(Iterable<ChatMessage> receipts) {
    final photos = <String, ResolvedAnswerPhoto>{};
    final ambiguous = <String>{};
    for (final message in receipts) {
      final payload = message.payloadJson!;
      final toolName = payload['toolName'] as String;
      final data = payload['data'];
      if (!providesWebPhotos(toolName) || data is! Map) continue;
      final candidates = _photosByMessage.putIfAbsent(
          message.id!,
          () => [
                for (final photo in normalizeWebSearchImages(data['images']))
                  (
                    webSearchPhotoId(photo['url']!),
                    ResolvedAnswerPhoto(
                      url: photo['url']!,
                      description: photo['description']!,
                    )
                  ),
              ]);
      for (final (id, photo) in candidates) {
        final previous = photos[id];
        if (previous != null && previous.url != photo.url) ambiguous.add(id);
        photos.putIfAbsent(id, () => photo);
      }
    }
    for (final id in ambiguous) {
      photos.remove(id);
    }
    return photos;
  }

  Map<String, List<ResolvedAnswerVisualization>> _visualizations(
    Iterable<ChatMessage> receipts,
  ) {
    final visuals = <String, List<ResolvedAnswerVisualization>>{};
    for (final message in receipts) {
      if (_visualizationsByMessage[message.id] case final visual?) {
        final id = visual.projection.artifactId;
        (visuals[id] ??= []).add(visual);
      }
    }
    return visuals;
  }
}
