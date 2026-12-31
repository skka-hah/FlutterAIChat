import 'package:ai_chat/models/artifact/artifact_turn_projection.dart';
import 'package:ai_chat/models/artifact/artifact_type.dart';
import 'package:ai_chat/models/chat/assistant_turn_block.dart';
import 'package:ai_chat/models/chat/chat_timeline_projection.dart';
import 'package:ai_chat/models/chat/runtime_assistant_draft.dart';
import 'package:ai_chat/models/chat/runtime_streaming_preview_state.dart';
import 'package:ai_chat/models/llm/streaming_message_event.dart';
import 'package:ai_chat/models/chat/tool_presentation_event.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/llm/adapters/adapter_utils.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/models/skill/skill_read_receipt.dart';
import 'package:ai_chat/models/tool/tool_invocation.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/services/answer_ui/host_answer_ui_engine.dart';
import 'package:ai_chat/services/artifact/runtime_artifact_preview_parser.dart';
import 'package:ai_chat/services/artifact/artifact_search_photos.dart';
import 'package:ai_chat/services/artifact/artifact_turn_resolver.dart';
import 'package:ai_chat/services/application/application_lifecycle.dart';
import 'package:ai_chat/services/chat_block_builder.dart';
import 'package:ai_chat/services/chat_timeline_order_anchor_store.dart';
import 'package:ai_chat/services/presentation/answer_media_projector.dart';
import 'package:ai_chat/services/tool_presentation_block_projector.dart';
import 'package:answer_ui/answer_ui.dart';
import 'package:flutter/foundation.dart' show listEquals;

/// A projection for a single message-list revision. Only live output is
/// supplied on each update. The provider owns this function's lifetime.
typedef ProjectTimeline = ChatTimelineProjection Function({
  required RuntimeStreamingPreviewState runtimePreviewState,
  RuntimeAssistantDraft? runtimeDraft,
});

/// Builds one consistent projection snapshot for timeline rendering and
/// waiting-state providers so consumers do not independently rescan messages.
class ChatTimelineProjectionService {
  ChatTimelineProjectionService({
    ChatBlockBuilder? blockBuilder,
    ArtifactTurnResolver? artifactTurnResolver,
    ToolPresentationBlockProjector? toolBlockProjector,
    ChatTimelineOrderAnchorStore? orderAnchorStore,
    AnswerUiEngine? answerUiEngine,
  })  : _blockBuilder = blockBuilder ?? ChatBlockBuilder(),
        _artifactTurnResolver = artifactTurnResolver,
        _runtimeArtifactPreviewParser = const RuntimeArtifactPreviewParser(),
        _toolBlockProjector =
            toolBlockProjector ?? const ToolPresentationBlockProjector(),
        _orderAnchorStore = orderAnchorStore ?? ChatTimelineOrderAnchorStore(),
        _answerUiEngine = answerUiEngine ?? defaultHostAnswerUiEngine;

  final ChatBlockBuilder _blockBuilder;
  final ArtifactTurnResolver? _artifactTurnResolver;
  final RuntimeArtifactPreviewParser _runtimeArtifactPreviewParser;
  final ToolPresentationBlockProjector _toolBlockProjector;
  final ChatTimelineOrderAnchorStore _orderAnchorStore;
  final AnswerUiEngine _answerUiEngine;
  int? _anchorGroupId;

  /// Project a standalone snapshot without retaining the caller's messages.
  ChatTimelineProjection build({
    required List<ChatMessage> messages,
    int? groupId,

    /// Enable local tool references only for a verified local conversation.
    bool allowAnswerMedia = false,
    ApplicationLifecycle? applicationLifecycle,
    RuntimeAssistantDraft? runtimeDraft,
    RuntimeStreamingPreviewState runtimePreviewState =
        const RuntimeStreamingPreviewState(),
  }) =>
      prepareHistory(
          messages: messages,
          groupId: groupId,
          allowAnswerMedia: allowAnswerMedia,
          applicationLifecycle: applicationLifecycle)(
        runtimeDraft: runtimeDraft,
        runtimePreviewState: runtimePreviewState,
      );

  /// Sort and decode persisted messages, including local artifact sources,
  /// only when the conversation or its message list changes.
  ProjectTimeline prepareHistory({
    required List<ChatMessage> messages,
    int? groupId,

    /// Enable local tool references only for a verified local conversation.
    bool allowAnswerMedia = false,
    ApplicationLifecycle? applicationLifecycle,
  }) {
    final latestTurnId = _latestUserTurnId(messages, groupId);
    final question = _findActiveAskUserQuestion(messages);
    final confirmation = _findPendingConfirmation(messages);
    final (toolPresentationEvents, interruptedTurns) =
        _buildToolPresentationEvents(
      messages: messages,
      groupId: groupId,
    );
    final blocks = _buildNonToolBlocks(
      messages: messages,
      groupId: groupId,
    );
    final toolBlocks = _toolBlockProjector.project(
      events: toolPresentationEvents,
      interruptedTurns: interruptedTurns,
    );
    final artifactBlocks = _buildArtifactBlocks(
      messages: messages,
      groupId: groupId,
      applicationLifecycle: applicationLifecycle,
    );
    final answerMedia = allowAnswerMedia && groupId != null
        ? AnswerMediaProjector(
            messages: messages,
            artifactBlocks: artifactBlocks,
            answerUiEngine: _answerUiEngine,
          )
        : null;
    final answerBlocks = answerMedia?.projectSaved(blocks) ?? blocks;
    final standaloneArtifacts = answerMedia == null
        ? artifactBlocks
        : artifactBlocks
            .where((block) => !answerMedia.claimedBySavedAnswer(block))
            .toList(growable: false);
    final resolvedArtifactProviderCallIds = artifactBlocks
        .where((block) => block.artifactProjection?.isApplication != true)
        .map((block) => block.artifactProjection?.providerCallId?.trim())
        .whereType<String>()
        .where((value) => value.isNotEmpty)
        .toSet();
    // A skipped proposal can already have streamed HTML. Retire only that
    // preview, even when a steer has since added a new user row.
    for (final block in toolBlocks) {
      final result = block.toolResult;
      if (result == null ||
          !result.isSkipped ||
          result.toolName != 'create_visualization') {
        continue;
      }
      final id = result.providerCallId?.trim();
      if (id != null && id.isNotEmpty) resolvedArtifactProviderCallIds.add(id);
    }
    _TimelineLayout? layout;
    return ({required runtimePreviewState, runtimeDraft}) {
      // A provider may reuse call IDs in another conversation.
      if (groupId != _anchorGroupId) {
        _orderAnchorStore.retainLogicalIds(const {});
        _anchorGroupId = groupId;
        layout = null;
      }
      final runtimeTurnId = runtimeDraft != null &&
              !_isTransientRuntimeTurnId(runtimeDraft.turnId)
          ? runtimeDraft.turnId
          : latestTurnId;
      final liveBlocks = [
        ..._buildRuntimePreviewBlocks(
          runtimePreviewState: runtimePreviewState,
          resolvedTurnId: runtimeTurnId,
        ),
        if (_buildRuntimeDraftBlock(runtimeDraft) case final draft?) draft,
      ];
      final runtimeArtifactBlocks = _buildRuntimeArtifactBlocks(
        runtimePreviewState: runtimePreviewState,
        resolvedTurnId: runtimeTurnId,
        toolEvents: toolPresentationEvents,
        resolvedArtifactProviderCallIds: resolvedArtifactProviderCallIds,
      );
      final anchors = _buildRuntimeArtifactOrderAnchors(
        runtimePreviewState: runtimePreviewState,
        resolvedTurnId: runtimeTurnId,
      );
      final live = [...liveBlocks, ...runtimeArtifactBlocks];
      final previous = layout;
      final List<AssistantTurnBlock> mergedBlocks;
      if (previous != null && previous.matches(live, anchors)) {
        mergedBlocks = previous.replace(live);
      } else {
        mergedBlocks = _mergeBlocks(
          baseBlocks: [...answerBlocks, ...toolBlocks, ...liveBlocks],
          artifactBlocks: [
            for (final block in standaloneArtifacts)
              if (anchors[block.logicalId] case final anchor?)
                block.copyWith(
                  sequence: anchor.sequence,
                  createdAt: anchor.createdAt,
                )
              else
                block,
            ...runtimeArtifactBlocks,
          ],
        );
        _rememberOrderAnchors(mergedBlocks);
        layout =
            live.isEmpty ? null : _TimelineLayout(mergedBlocks, live, anchors);
      }
      return ChatTimelineProjection(
        activeAskUserQuestionMessage: question,
        pendingToolConfirmation: confirmation,
        assistantBlocks:
            answerMedia?.projectRuntime(mergedBlocks, liveBlocks) ??
                mergedBlocks,
        toolPresentationEvents: toolPresentationEvents,
        interruptedTurns: interruptedTurns,
        runtimeAssistantDraft: runtimeDraft,
        runtimePreviewState: runtimePreviewState,
      );
    };
  }

  List<AssistantTurnBlock> _buildNonToolBlocks({
    required List<ChatMessage> messages,
    required int? groupId,
  }) {
    final nonToolMessages = messages
        .where(
          (message) =>
              message.isUser || _belongsToNonToolBlockProjection(message),
        )
        .toList(growable: false);
    return _blockBuilder
        .buildAssistantBlocks(
          messages: nonToolMessages,
          groupId: groupId,
        )
        .toList(growable: false);
  }

  (List<ToolPresentationEvent>, Set<String>) _buildToolPresentationEvents({
    required List<ChatMessage> messages,
    required int? groupId,
  }) {
    final sortedMessages = [...messages]..sort(compareChatMessagesForTimeline);
    final events = <ToolPresentationEvent>[];
    final interruptedTurns = <String>{};
    String? currentTurnId;
    var fallbackUserIndex = 0;

    for (final message in sortedMessages) {
      if (message.isUser) {
        fallbackUserIndex += 1;
        currentTurnId = _buildTurnId(
          groupId: groupId,
          messageId: message.id,
          fallbackIndex: fallbackUserIndex,
        );
        continue;
      }

      currentTurnId ??= _buildTurnId(
        groupId: groupId,
        messageId: message.id,
        fallbackIndex: fallbackUserIndex + 1,
      );

      if (message.status == MessageStatus.interrupted) {
        interruptedTurns.add(currentTurnId);
      }

      switch (message.contentType) {
        case MessageContentType.contextBoundary:
          break;
        case MessageContentType.toolInvocation:
        case MessageContentType.actionConfirmation:
          final invocation =
              ToolInvocation.fromJson(message.payloadJson ?? const {});
          events.add(
            ToolPresentationEvent(
              toolName: invocation.toolName,
              phase: _mapInvocationPhase(invocation.status),
              turnId: currentTurnId,
              stepId: _resolveStepId(
                turnId: currentTurnId,
                payload: message.payloadJson,
              ),
              providerCallId: _readProviderCallId(message.payloadJson),
              sourceContentType: message.contentType,
              sourceMessageId: message.id,
              timestamp: message.timestamp,
              data: {
                ...?message.payloadJson,
                'arguments': invocation.arguments,
                'summary': invocation.summary,
                'requiresConfirmation': invocation.requiresConfirmation,
                if (invocation.status == ToolInvocationStatus.cancelled) ...{
                  'status': ToolExecutionStatus.failure.name,
                  'errorMessage': 'tool_cancelled',
                  'summary': message.text,
                },
              },
            ),
          );
          break;
        case MessageContentType.toolResult:
          final result = ToolResult.fromJson(message.payloadJson ?? const {});
          if (result.toolName.trim().isEmpty) {
            break;
          }
          final receiptAnchor =
              message.payloadJson?[SkillReadReceipt.sourceMessageIdKey];
          final explicitSkill = receiptAnchor is int &&
              receiptAnchor > 0 &&
              SkillReadReceipt.fromResult(result) != null;
          final resultTurnId = explicitSkill
              ? _buildTurnId(
                  groupId: groupId,
                  messageId: receiptAnchor,
                  fallbackIndex: fallbackUserIndex,
                )
              : currentTurnId;
          events.add(
            ToolPresentationEvent(
              toolName: result.toolName,
              phase: ToolPresentationEventPhase.result,
              turnId: resultTurnId,
              stepId: _resolveStepId(
                turnId: resultTurnId,
                payload: message.payloadJson,
              ),
              providerCallId: _readProviderCallId(message.payloadJson),
              sourceContentType: message.contentType,
              sourceMessageId: message.id,
              standaloneId: explicitSkill ? 'skill-read:$resultTurnId' : null,
              timestamp: message.timestamp,
              data: {
                ...?message.payloadJson,
                'summary': result.summary,
                'data': result.data,
              },
            ),
          );
          break;
        case MessageContentType.plainText:
        case MessageContentType.askUserQuestionPrompt:
        case MessageContentType.askUserQuestionResult:
          break;
      }
    }

    return (events, interruptedTurns);
  }

  bool _belongsToNonToolBlockProjection(ChatMessage message) {
    switch (message.contentType) {
      case MessageContentType.contextBoundary:
        return false;
      case MessageContentType.toolInvocation:
      case MessageContentType.toolResult:
      case MessageContentType.actionConfirmation:
        return false;
      case MessageContentType.plainText:
      case MessageContentType.askUserQuestionPrompt:
      case MessageContentType.askUserQuestionResult:
        return true;
    }
  }

  List<AssistantTurnBlock> _buildArtifactBlocks({
    required List<ChatMessage> messages,
    required int? groupId,
    ApplicationLifecycle? applicationLifecycle,
  }) {
    final resolver = _artifactTurnResolver;
    if (resolver == null) {
      return const <AssistantTurnBlock>[];
    }
    final projections = resolver.resolve(
        messages: messages,
        groupId: groupId,
        applicationLifecycle: applicationLifecycle);
    return projections.map((projection) {
      // Applications never have a preview. Give each saved instance its own
      // row even if a tool call or a human-readable artifact id is reused.
      final instance = projection.instanceId;
      final logicalId = instance != null
          ? 'application:$instance:${projection.sourceMessageId}'
          : _artifactLogicalId(
              providerCallId: projection.providerCallId,
              turnId: projection.turnId,
              artifactId: projection.artifactId,
            );
      return AssistantTurnBlock(
        id: '${projection.turnId}-artifact-${instance == null ? projection.artifactId : '$instance-${projection.sourceMessageId}'}',
        turnId: projection.turnId,
        type: AssistantTurnBlockType.artifact,
        sequence: 100000,
        createdAt: projection.createdAt,
        updatedAt: projection.updatedAt,
        logicalId: logicalId,
        title: projection.title,
        text: projection.source,
        payload: {
          'sourceMessageId': projection.sourceMessageId,
          'artifactId': projection.artifactId,
          'type': projection.type.name,
          'sourcePath': projection.sourcePath,
          if ((projection.providerCallId ?? '').trim().isNotEmpty)
            'providerCallId': projection.providerCallId,
          if (projection.source != null) 'source': projection.source,
        },
        artifactProjection: projection,
      );
    }).toList(growable: false);
  }

  Map<String, _ArtifactOrderAnchor> _buildRuntimeArtifactOrderAnchors({
    required RuntimeStreamingPreviewState runtimePreviewState,
    required String? resolvedTurnId,
  }) {
    if (runtimePreviewState.isEmpty) {
      return const <String, _ArtifactOrderAnchor>{};
    }

    final anchors = <String, _ArtifactOrderAnchor>{};
    for (final message in runtimePreviewState.messages) {
      for (final block in message.blocks) {
        if (!RuntimeArtifactPreviewParser.isArtifact(block)) continue;
        // The call id anchors persisted rows even while the next paragraph
        // streams. Only providers without an id need the source arguments.
        var logicalId = _artifactCallKey(block.toolUseId);
        if (logicalId == null) {
          final preview = _runtimeArtifactPreviewParser.parse(
            includePartialHtml: false,
            message: message,
            block: block,
            turnId: _resolveProjectedRuntimeTurnId(
              entryTurnId: 'preview:${message.messageId}',
              fallbackTurnId: resolvedTurnId,
            ),
          );
          if (preview == null) continue;
          logicalId = _artifactLogicalId(
            providerCallId: null,
            turnId: preview.turnId,
            artifactId: preview.artifactId,
          );
        }
        final existing = anchors[logicalId];
        if (existing == null || block.createdAt.isBefore(existing.createdAt)) {
          anchors[logicalId] = _ArtifactOrderAnchor(
            createdAt: block.createdAt,
            sequence: 99998,
          );
        }
      }
    }
    return anchors;
  }

  List<AssistantTurnBlock> _buildRuntimePreviewBlocks({
    required RuntimeStreamingPreviewState runtimePreviewState,
    required String? resolvedTurnId,
  }) {
    if (runtimePreviewState.isEmpty) {
      return const <AssistantTurnBlock>[];
    }

    final runtimePreviewBlocks = <AssistantTurnBlock>[];
    for (final message in runtimePreviewState.messages) {
      var sequence = 90000;
      final targetTurnId = _resolveProjectedRuntimeTurnId(
        entryTurnId: 'preview:${message.messageId}',
        fallbackTurnId: resolvedTurnId,
      );
      final aggregates = _buildRuntimePreviewMessageBlocks(
        message: message,
        responseScopedMessages: _runtimePreviewMessagesForResponse(
          stateMessages: runtimePreviewState.messages,
          message: message,
        ),
        turnId: targetTurnId,
        startSequence: sequence,
      );
      if (aggregates.isNotEmpty) {
        runtimePreviewBlocks.addAll(aggregates);
        sequence += aggregates.length;
      }
    }
    return runtimePreviewBlocks;
  }

  List<AssistantTurnBlock> _buildRuntimePreviewMessageBlocks({
    required RuntimeStreamingPreviewMessage message,
    required List<RuntimeStreamingPreviewMessage> responseScopedMessages,
    required String turnId,
    required int startSequence,
  }) {
    final blocks = <AssistantTurnBlock>[];
    StringBuffer? reasoningBuffer;
    RuntimeStreamingPreviewBlock? reasoningAnchor;
    StringBuffer? textContentBuffer;
    StringBuffer? textReasoningBuffer;
    RuntimeStreamingPreviewBlock? textAnchor;

    for (final block in message.blocks) {
      if (block.blockType == StreamingContentBlockType.thinking) {
        if (block.text.trim().isEmpty) {
          continue;
        }
        reasoningBuffer ??= StringBuffer();
        reasoningBuffer.write(block.text);
        reasoningAnchor ??= block;
        continue;
      }
      if (block.blockType != StreamingContentBlockType.text) {
        continue;
      }
      final extraction = extractThinkTaggedText(block.text);
      final content = extraction.content;
      final reasoning = extraction.reasoning;
      if ((content ?? '').isEmpty && (reasoning ?? '').isEmpty) {
        continue;
      }
      textAnchor ??= block;
      if ((content ?? '').isNotEmpty) {
        textContentBuffer ??= StringBuffer();
        textContentBuffer.write(content);
      }
      if ((reasoning ?? '').isNotEmpty) {
        textReasoningBuffer ??= StringBuffer();
        textReasoningBuffer.write(reasoning);
      }
    }

    // Text can arrive before the tool call, including in a sibling message.
    // Once the response is known to be a tool decision, match the persisted
    // planner message's presentation without changing its content.
    final hasToolUse = responseScopedMessages.any(
      (candidate) => candidate.blocks.any(
        (block) => block.blockType == StreamingContentBlockType.toolUse,
      ),
    );
    var sequence = startSequence;
    if (reasoningBuffer != null && reasoningAnchor != null) {
      final reasoningLogicalId = _runtimePreviewAggregateLogicalId(
        message: message,
        hasToolUse: hasToolUse,
        turnId: turnId,
        blockKind: 'reasoning',
      );
      blocks.add(
        AssistantTurnBlock(
          id: '${message.messageId}:reasoning',
          turnId: turnId,
          type: AssistantTurnBlockType.analysis,
          sequence: sequence,
          createdAt: reasoningAnchor.createdAt,
          updatedAt: reasoningAnchor.updatedAt,
          logicalId: reasoningLogicalId,
          reasoningText: reasoningBuffer.toString(),
          payload: _runtimePreviewAggregatePayload(
            message: message,
            blockKind: 'reasoning',
            anchorBlock: reasoningAnchor,
            logicalId: reasoningLogicalId,
            hasToolUse: hasToolUse,
          ),
        ),
      );
      sequence += 1;
    }

    final finalText = textContentBuffer?.toString();
    final finalReasoning = textReasoningBuffer?.toString();
    if (((finalText ?? '').isNotEmpty || (finalReasoning ?? '').isNotEmpty) &&
        textAnchor != null) {
      final textLogicalId = _runtimePreviewAggregateLogicalId(
        message: message,
        hasToolUse: hasToolUse,
        turnId: turnId,
        blockKind: 'text',
      );
      blocks.add(
        AssistantTurnBlock(
          id: '${message.messageId}:text',
          turnId: turnId,
          type: AssistantTurnBlockType.finalResponse,
          sequence: sequence,
          createdAt: textAnchor.createdAt,
          updatedAt: textAnchor.updatedAt,
          logicalId: textLogicalId,
          text: finalText,
          reasoningText: finalReasoning,
          payload: _runtimePreviewAggregatePayload(
            message: message,
            blockKind: 'text',
            anchorBlock: textAnchor,
            logicalId: textLogicalId,
            hasToolUse: hasToolUse,
          ),
        ),
      );
    }

    return blocks;
  }

  List<AssistantTurnBlock> _buildRuntimeArtifactBlocks({
    required RuntimeStreamingPreviewState runtimePreviewState,
    required String? resolvedTurnId,
    required List<ToolPresentationEvent> toolEvents,
    required Set<String> resolvedArtifactProviderCallIds,
  }) {
    if (runtimePreviewState.isEmpty) {
      return const <AssistantTurnBlock>[];
    }

    // Build only for HTML, once per snapshot. Timeline turn IDs include the
    // owning group and user message. Never use the entire conversation.
    late final photoUrls = artifactPhotoUrls(
      toolEvents
          .where((event) =>
              event.turnId == resolvedTurnId &&
              event.phase == ToolPresentationEventPhase.result)
          .map((event) => event.data),
    );
    final runtimeArtifactBlocks = <AssistantTurnBlock>[];
    for (final message in runtimePreviewState.messages) {
      for (final block in message.blocks) {
        if (!RuntimeArtifactPreviewParser.isArtifact(block)) continue;
        final providerCallId = block.toolUseId?.trim();
        if (resolvedArtifactProviderCallIds.contains(providerCallId)) continue;
        final targetTurnId = _resolveProjectedRuntimeTurnId(
          entryTurnId: 'preview:${message.messageId}',
          fallbackTurnId: resolvedTurnId,
        );
        final preview = _runtimeArtifactPreviewParser.parse(
          message: message,
          block: block,
          turnId: targetTurnId,
        );
        if (preview == null) {
          continue;
        }

        final logicalId = _artifactLogicalId(
          providerCallId: providerCallId,
          turnId: preview.turnId,
          artifactId: preview.artifactId,
        );
        final artifactBlock = AssistantTurnBlock(
          id: preview.entryId,
          turnId: targetTurnId,
          type: AssistantTurnBlockType.artifact,
          sequence: 99998,
          createdAt: preview.createdAt,
          updatedAt: preview.updatedAt,
          logicalId: logicalId,
          title: preview.title,
          text: preview.source,
          payload: {
            'isRuntimePreview': true,
            if (providerCallId != null && providerCallId.isNotEmpty)
              'providerCallId': providerCallId,
          },
          artifactProjection: ArtifactTurnProjection(
            artifactId: preview.artifactId,
            turnId: preview.turnId,
            title: preview.title,
            type: preview.type,
            providerCallId: providerCallId,
            isRuntimePreview: true,
            photoUrls: preview.type == ArtifactType.html ? photoUrls : const {},
            sourcePath: preview.sourcePath,
            source: preview.source,
            createdAt: preview.createdAt,
            updatedAt: preview.updatedAt,
          ),
        );
        runtimeArtifactBlocks.add(artifactBlock);
      }
    }
    return runtimeArtifactBlocks;
  }

  static String? _artifactCallKey(String? providerCallId) {
    final id = providerCallId?.trim();
    return id == null || id.isEmpty ? null : 'artifact:$id';
  }

  static String _artifactLogicalId({
    required String? providerCallId,
    required String turnId,
    required String artifactId,
  }) {
    return _artifactCallKey(providerCallId) ?? 'artifact:$turnId:$artifactId';
  }

  Map<String, dynamic> _runtimePreviewPayload({
    required RuntimeStreamingPreviewMessage message,
    required String messageId,
    required RuntimeStreamingPreviewBlock block,
  }) {
    return {
      'isRuntimePreview': true,
      'previewMessageId': messageId,
      'previewContentBlockId': block.contentBlockId,
      'previewBlockType': block.blockType.name,
      if (message.streamTraceId?.trim().isNotEmpty == true)
        'streamTraceId': message.streamTraceId!.trim(),
      if (message.streamTurnId?.trim().isNotEmpty == true)
        'streamTurnId': message.streamTurnId!.trim(),
      if (block.toolUseId?.trim().isNotEmpty == true)
        'providerCallId': block.toolUseId!.trim(),
    };
  }

  Map<String, dynamic> _runtimePreviewAggregatePayload({
    required RuntimeStreamingPreviewMessage message,
    required String blockKind,
    required RuntimeStreamingPreviewBlock anchorBlock,
    required String? logicalId,
    required bool hasToolUse,
  }) {
    return {
      ..._runtimePreviewPayload(
        message: message,
        messageId: message.messageId,
        block: anchorBlock,
      ),
      'previewAggregateKind': blockKind,
      if (hasToolUse) 'isTerminal': false,
      if (logicalId != null) 'logicalId': logicalId,
    };
  }

  String? _latestUserTurnId(List<ChatMessage> messages, int? groupId) {
    var fallbackUserIndex = 0;
    String? latestUserTurnId;
    for (final message in messages) {
      if (!message.isUser) {
        continue;
      }
      fallbackUserIndex += 1;
      latestUserTurnId = _buildTurnId(
        groupId: groupId,
        messageId: message.id,
        fallbackIndex: fallbackUserIndex,
      );
    }
    return latestUserTurnId;
  }

  String _resolveProjectedRuntimeTurnId({
    required String entryTurnId,
    required String? fallbackTurnId,
  }) {
    return !_isTransientRuntimeTurnId(entryTurnId)
        ? entryTurnId
        : (fallbackTurnId ?? entryTurnId);
  }

  bool _isTransientRuntimeTurnId(String turnId) {
    return turnId == 'planner_runtime' ||
        turnId.contains('_runtime_') ||
        turnId.startsWith('preview:');
  }

  List<AssistantTurnBlock> _mergeBlocks({
    required List<AssistantTurnBlock> baseBlocks,
    required List<AssistantTurnBlock> artifactBlocks,
  }) {
    final filteredBaseBlocks = _dropPreviewBlocksSupersededByTruth(baseBlocks);

    final blocksByTurn = <String, List<AssistantTurnBlock>>{};
    for (final block in filteredBaseBlocks) {
      blocksByTurn.putIfAbsent(block.turnId, () => []).add(block);
    }
    for (final artifactBlock in artifactBlocks) {
      final turnBlocks = blocksByTurn.putIfAbsent(
          artifactBlock.turnId, () => <AssistantTurnBlock>[]);
      final finalResponseIndex = turnBlocks.indexWhere(
        (block) => block.type == AssistantTurnBlockType.finalResponse,
      );
      if (finalResponseIndex == -1) {
        turnBlocks.add(artifactBlock);
      } else {
        turnBlocks.insert(finalResponseIndex, artifactBlock);
      }
    }

    final merged = <AssistantTurnBlock>[];
    // The local map already retains first-seen turn order, including
    // artifact-only turns. Its lists are owned by this merge.
    for (final turnBlocks in blocksByTurn.values) {
      turnBlocks.sort(_compareTurnBlocks);
      merged.addAll(turnBlocks);
    }
    return merged;
  }

  void _rememberOrderAnchors(List<AssistantTurnBlock> blocks) {
    final liveLogicalIds = <String>{};
    for (final block in blocks) {
      final logicalId = block.logicalId?.trim();
      if (logicalId == null || logicalId.isEmpty) {
        continue;
      }
      liveLogicalIds.add(logicalId);
      _orderAnchorStore.remember(
        logicalId: logicalId,
        anchorMicros: block.createdAt.microsecondsSinceEpoch,
        sequence: block.sequence,
      );
    }
    _orderAnchorStore.retainLogicalIds(liveLogicalIds);
  }

  /// Drops preview-origin blocks whose [AssistantTurnBlock.logicalId] is
  /// already represented by a truth-origin block.
  ///
  /// Implements the per-entity preview-takeover contract: once the persisted
  /// truth ledger emits a block with the same logical identity (matching
  /// `tool:<providerCallId>` or `final:<turnId>`), the corresponding runtime
  /// preview block is hidden so the timeline stops rendering duplicates while
  /// the SSE stream continues. Generalizes the artifact dedup applied at
  /// [_buildRuntimeArtifactBlocks].
  List<AssistantTurnBlock> _dropPreviewBlocksSupersededByTruth(
    List<AssistantTurnBlock> blocks,
  ) {
    final truthLogicalIds = <String>{};
    for (final block in blocks) {
      if (block.payload?['isRuntimePreview'] == true) {
        continue;
      }
      final logicalId = block.logicalId?.trim();
      if (logicalId != null && logicalId.isNotEmpty) {
        truthLogicalIds.add(logicalId);
      }
    }
    if (truthLogicalIds.isEmpty) {
      return blocks;
    }
    final filtered = <AssistantTurnBlock>[];
    for (final block in blocks) {
      final logicalId = block.logicalId?.trim();
      final isPreview = block.payload?['isRuntimePreview'] == true;
      if (isPreview &&
          logicalId != null &&
          logicalId.isNotEmpty &&
          truthLogicalIds.contains(logicalId)) {
        continue;
      }
      filtered.add(block);
    }
    return filtered;
  }

  AssistantTurnBlock? _buildRuntimeDraftBlock(RuntimeAssistantDraft? draft) {
    if (draft == null) {
      return null;
    }
    final logicalId = _runtimeDraftLogicalId(draft);
    return AssistantTurnBlock(
      id: draft.draftId,
      turnId: draft.turnId,
      type: draft.blockType,
      sequence: 99999,
      createdAt: draft.createdAt,
      updatedAt: draft.updatedAt,
      logicalId: logicalId,
      text: draft.text,
      reasoningText: draft.reasoningText,
      payload: draft.payload,
    );
  }

  String? _runtimeDraftLogicalId(RuntimeAssistantDraft draft) {
    final raw = draft.payload?['logicalId'];
    if (raw is String) {
      final trimmed = raw.trim();
      if (trimmed.isNotEmpty) {
        return trimmed;
      }
    }
    return null;
  }

  String? _runtimePreviewAggregateLogicalId({
    required RuntimeStreamingPreviewMessage message,
    required bool hasToolUse,
    required String turnId,
    required String blockKind,
  }) {
    final responseId = message.responseId?.trim();
    if (hasToolUse && responseId != null && responseId.isNotEmpty) {
      return switch (blockKind) {
        'reasoning' => 'toolReasoning:$responseId',
        'text' => 'toolText:$responseId',
        _ => null,
      };
    }
    final finalTurnId = message.streamTurnId?.trim().isNotEmpty == true
        ? message.streamTurnId!.trim()
        : turnId;
    if (finalTurnId.isNotEmpty) {
      return switch (blockKind) {
        'reasoning' => 'finalReasoning:$finalTurnId',
        'text' => 'final:$finalTurnId',
        _ => null,
      };
    }
    return null;
  }

  List<RuntimeStreamingPreviewMessage> _runtimePreviewMessagesForResponse({
    required List<RuntimeStreamingPreviewMessage> stateMessages,
    required RuntimeStreamingPreviewMessage message,
  }) {
    final responseId = message.responseId?.trim();
    if (responseId == null || responseId.isEmpty) {
      return [message];
    }
    final matches = stateMessages
        .where((candidate) => candidate.responseId?.trim() == responseId)
        .toList(growable: false);
    if (matches.isNotEmpty) {
      return matches;
    }
    return [message];
  }

  int _compareTurnBlocks(
    AssistantTurnBlock left,
    AssistantTurnBlock right,
  ) {
    final leftAnchor = _orderAnchorForBlock(left);
    final rightAnchor = _orderAnchorForBlock(right);
    final timeOrder =
        leftAnchor.anchorMicros.compareTo(rightAnchor.anchorMicros);
    if (timeOrder != 0) {
      return timeOrder;
    }

    final sequenceOrder = leftAnchor.sequence.compareTo(rightAnchor.sequence);
    if (sequenceOrder != 0) {
      return sequenceOrder;
    }

    final typeOrder = _turnBlockTypePriority(left.type)
        .compareTo(_turnBlockTypePriority(right.type));
    if (typeOrder != 0) {
      return typeOrder;
    }

    return left.id.compareTo(right.id);
  }

  _ResolvedOrderAnchor _orderAnchorForBlock(AssistantTurnBlock block) {
    final logicalId = block.logicalId?.trim();
    if (logicalId == null || logicalId.isEmpty) {
      return _ResolvedOrderAnchor(
        anchorMicros: block.createdAt.microsecondsSinceEpoch,
        sequence: block.sequence,
      );
    }
    final remembered = _orderAnchorStore.remember(
      logicalId: logicalId,
      anchorMicros: block.createdAt.microsecondsSinceEpoch,
      sequence: block.sequence,
    );
    return _ResolvedOrderAnchor(
      anchorMicros: remembered.anchorMicros,
      sequence: remembered.sequence,
    );
  }

  int _turnBlockTypePriority(AssistantTurnBlockType type) {
    switch (type) {
      case AssistantTurnBlockType.analysis:
        return 0;
      case AssistantTurnBlockType.toolWorkflow:
        return 1;
      case AssistantTurnBlockType.toolResultSummary:
        return 2;
      case AssistantTurnBlockType.artifact:
        return 3;
      case AssistantTurnBlockType.structuredOutput:
        return 4;
      case AssistantTurnBlockType.finalResponse:
        return 5;
    }
  }

  ChatMessage? _findActiveAskUserQuestion(List<ChatMessage> messages) {
    // A single turn can ask again after the first form has been resolved.
    // Only a later answer can close a prompt. The local runtime accepts
    // submissions for the latest suspended request, never older history.
    for (final message in messages.reversed) {
      if (message.isUser ||
          message.status == MessageStatus.interrupted ||
          message.status == MessageStatus.failed ||
          message.payloadJson?['isFinalAnswer'] == true ||
          message.contentType == MessageContentType.askUserQuestionResult) {
        return null;
      }
      if (message.contentType != MessageContentType.askUserQuestionPrompt) {
        continue;
      }
      final payload = message.payloadJson;
      final turnId = payload?['agentTurnId'];
      final status = payload?['status'];
      if (turnId is! int) {
        continue;
      }
      if (status is String &&
          status.isNotEmpty &&
          status != 'awaitingResponse') {
        continue;
      }
      return message;
    }

    return null;
  }

  ProjectedPendingToolConfirmation? _findPendingConfirmation(
    List<ChatMessage> messages,
  ) {
    // A recovered chat can contain both the original confirmation and
    // its later outcome. Never offer to execute that same action again.
    final resolved = <(String, String)>{};
    for (final message in messages.reversed) {
      if (message.isUser ||
          message.status == MessageStatus.interrupted ||
          message.status == MessageStatus.failed ||
          message.payloadJson?['isFinalAnswer'] == true) {
        return null;
      }
      final contentType = message.contentType;
      if (contentType == MessageContentType.toolResult) {
        final payload = message.payloadJson;
        final call = _readProviderCallId(payload);
        final step = payload?['stepId'];
        if (call != null) resolved.add(('call', call));
        if (step != null) resolved.add(('step', step.toString()));
        continue;
      }
      if (contentType != MessageContentType.actionConfirmation &&
          contentType != MessageContentType.toolInvocation) {
        continue;
      }

      final payload = message.payloadJson;
      if (payload == null) {
        continue;
      }

      final invocation = ToolInvocation.fromJson(payload);
      if (invocation.status != ToolInvocationStatus.awaitingConfirmation ||
          !invocation.requiresConfirmation) {
        continue;
      }

      final call = _readProviderCallId(payload);
      final step = payload['stepId'];
      if (call != null
          ? resolved.contains(('call', call))
          : step != null && resolved.contains(('step', step.toString()))) {
        continue;
      }
      return ProjectedPendingToolConfirmation(
        message: message,
        invocation: invocation,
      );
    }

    return null;
  }

  ToolPresentationEventPhase _mapInvocationPhase(
    ToolInvocationStatus status,
  ) {
    switch (status) {
      case ToolInvocationStatus.proposed:
        return ToolPresentationEventPhase.proposed;
      case ToolInvocationStatus.awaitingConfirmation:
        return ToolPresentationEventPhase.awaitingConfirmation;
      case ToolInvocationStatus.running:
        return ToolPresentationEventPhase.running;
      case ToolInvocationStatus.cancelled:
        return ToolPresentationEventPhase.result;
    }
  }

  String _buildTurnId({
    required int? groupId,
    required int? messageId,
    required int fallbackIndex,
  }) {
    return '${groupId ?? 0}_${messageId ?? 'user_$fallbackIndex'}';
  }

  String? _resolveStepId({
    required String turnId,
    required Map<String, dynamic>? payload,
  }) {
    final rawStepId = payload?['stepId'];
    if (rawStepId is int) {
      return '$turnId-step-$rawStepId';
    }
    if (rawStepId is String && rawStepId.trim().isNotEmpty) {
      return '$turnId-step-${rawStepId.trim()}';
    }
    return null;
  }

  String? _readProviderCallId(Map<String, dynamic>? payload) {
    final raw = payload?['providerCallId'];
    if (raw is! String) {
      return null;
    }
    final trimmed = raw.trim();
    return trimmed.isEmpty ? null : trimmed;
  }
}

/// Reuse block positions only while every input to ordering and preview
/// takeover is unchanged. Keep the prior projection immutable for readers.
class _TimelineLayout {
  _TimelineLayout(this._blocks, List<AssistantTurnBlock> live,
      Map<String, _ArtifactOrderAnchor> anchors)
      : _order = _orderOf(live, anchors) {
    // A long tool loop can have many live siblings. Index them in one pass.
    final indices = Map<AssistantTurnBlock, int>.identity();
    for (var i = 0; i < _blocks.length; i++) {
      indices[_blocks[i]] = i;
    }
    _positions = [for (final block in live) indices[block] ?? -1];
  }

  final List<AssistantTurnBlock> _blocks;
  final List<Object> _order;
  late final List<int> _positions;

  static List<Object> _orderOf(List<AssistantTurnBlock> live,
          Map<String, _ArtifactOrderAnchor> anchors) =>
      [
        for (final block in live)
          (
            block.id,
            block.turnId,
            block.type,
            block.logicalId,
            block.createdAt,
            block.sequence,
            block.payload?['isRuntimePreview'] == true,
          ),
        for (final entry in anchors.entries)
          (entry.key, entry.value.createdAt, entry.value.sequence),
      ];

  bool matches(List<AssistantTurnBlock> live,
          Map<String, _ArtifactOrderAnchor> anchors) =>
      listEquals(_order, _orderOf(live, anchors));

  List<AssistantTurnBlock> replace(List<AssistantTurnBlock> live) {
    final next = List.of(_blocks);
    for (var i = 0; i < live.length; i++) {
      final index = _positions[i];
      // A preview superseded by its persisted block remains hidden.
      if (index != -1) next[index] = live[i];
    }
    return next;
  }
}

class _ArtifactOrderAnchor {
  const _ArtifactOrderAnchor({
    required this.createdAt,
    required this.sequence,
  });

  final DateTime createdAt;
  final int sequence;
}

class _ResolvedOrderAnchor {
  const _ResolvedOrderAnchor({
    required this.anchorMicros,
    required this.sequence,
  });

  final int anchorMicros;
  final int sequence;
}
