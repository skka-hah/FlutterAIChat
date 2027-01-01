import 'package:ai_chat/models/chat/active_turn_status_presentation.dart';
import 'package:ai_chat/models/chat/assistant_turn_block.dart';
import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/models/chat/tool_workflow_step.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/pages/model_management_page.dart';
import 'package:ai_chat/providers/chat_model_selection_provider.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/providers/model_recommendation_provider.dart';
import 'package:ai_chat/services/chat_block_builder.dart';
import 'package:ai_chat/services/tool_card_presentation_mapper.dart';
import 'package:ai_chat/theme/app_motion.dart';
import 'package:ai_chat/theme/app_spacing.dart';
import 'package:ai_chat/widgets/animations/message_growth_animation.dart';
import 'package:ai_chat/widgets/chat_blocks/assistant_doc_block.dart';
import 'package:ai_chat/widgets/chat_blocks/artifact_block.dart';
import 'package:ai_chat/widgets/chat_blocks/final_response_block.dart';
import 'package:ai_chat/widgets/chat_timeline/message_draft_actions.dart';
import 'package:ai_chat/widgets/chat_blocks/reasoning_section.dart';
import 'package:ai_chat/widgets/chat_blocks/structured_output_block.dart';
import 'package:ai_chat/widgets/chat_blocks/tool_inline_step_row.dart';
import 'package:ai_chat/widgets/chat_blocks/unified_turn_status_bar.dart';
import 'package:ai_chat/widgets/chat_blocks/user_anchor_bubble.dart';
import 'package:ai_chat/widgets/chat_message_image_attachments.dart';
import 'package:ai_chat/widgets/interaction/ask_user_question_result_card.dart';
import 'package:ai_chat/widgets/interaction/ask_user_question_timeline_card.dart';
import 'package:ai_chat/widgets/chat_timeline/artifact_keep_alive.dart';
import 'package:ai_chat/widgets/chat_timeline/context_boundary_divider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../services/presentation/turn_sources.dart';
import '../chat_document_attachment.dart';
import '../shared/app_press_feedback.dart';
import 'answer_application_link.dart';
import 'chat_timeline_item.dart';
import 'process_group.dart';

// The ledger can include prior compacted turns, submitted answers or an
// unconfirmed action with no successful tool bubble. Check once per mounted
// failed turn and keep only a boolean. A tap reads the draft afresh.
final _canContinueProvider = FutureProvider.autoDispose
    .family<bool, ({int groupId, int turnId})>((ref, task) async {
  final repository = ref.watch(chatTurnRepositoryProvider);
  final run = ref.read(agentRunManagerProvider).mainTurnForGroup(task.groupId);
  // The failed answer can be painted just before markFailed commits.
  if (run != null && run.turnId == task.turnId) {
    try {
      await run.done;
    } catch (_) {
      // Stream failures may still have a persisted, reviewable checkpoint.
    }
  }
  return await repository.continuationDraft(task.groupId, task.turnId) != null;
});

/// Renders a single stable timeline row.
class ChatTimelineRow extends ConsumerWidget {
  final ChatTimelineItem item;
  final ChatBlockBuilder blockBuilder;
  final int? currentGroupId;

  /// Show message actions at the long-press location in global coordinates.
  final void Function(ChatMessage, Offset) onLongPressMessage;
  final VoidCallback? onLongPressRunningTail;

  /// A one-frame request consumed only when a new live row first mounts.
  final bool shouldAnimate;
  final VoidCallback? onActiveStatusLayoutChanged;

  const ChatTimelineRow({
    super.key,
    required this.item,
    required this.blockBuilder,
    required this.currentGroupId,
    required this.onLongPressMessage,
    this.onLongPressRunningTail,
    this.shouldAnimate = false,
    this.onActiveStatusLayoutChanged,
  });

  bool get _artifactOwnsStatus {
    final status = item.activeStatus;
    return status != null &&
        item.block?.artifactProjection?.isRuntimePreview == true &&
        status.toolName == 'create_visualization' &&
        (status.phase == ActiveTurnStatusPhase.streamingResponse ||
            status.phase == ActiveTurnStatusPhase.executingTool);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = item.activeStatus;
    final row = switch (item.type) {
      ChatTimelineItemType.contextBoundary => _buildContextBoundary(),
      ChatTimelineItemType.userBubble => _buildUserBubble(context, ref),
      ChatTimelineItemType.assistantBlock => _buildAssistantBlock(
          context,
          ref,
        ),
      ChatTimelineItemType.processGroup => ProcessGroup(
          process: item.process!,
          activeStatus: status,
          buildStatus: status == null
              ? null
              : (target) => _inlineStatus(status, target: target),
          identity: item.processId!,
          buildTool: (context, ref, block) {
            final registry = ref.watch(toolUiRendererRegistryProvider);
            final source = resolveTimelineSource(item.sourceMessages, block);
            return block.toolResult != null
                ? _buildToolResultBlockWidget(
                    context: context,
                    result: block.toolResult!,
                    sourceMessage: source,
                    toolUiRegistry: registry)
                : _buildToolWorkflowBlockWidget(
                    context: context,
                    ref: ref,
                    block: block,
                    sourceMessage: source,
                    toolUiRegistry: registry);
          },
        ),
    };

    if (item.process != null) return SizeChangedLayoutNotifier(child: row);
    final artifactStatus = _artifactOwnsStatus;
    return _RowEntrance(
      key: ValueKey((currentGroupId, item.stableKey)),
      animateOnMount: shouldAnimate,
      inlineStatus:
          status != null && !artifactStatus ? _inlineStatus(status) : null,
      child: artifactStatus ? SizeChangedLayoutNotifier(child: row) : row,
    );
  }

  Widget _inlineStatus(ActiveTurnStatusPresentation status, {String? target}) {
    // Keep the anchor for the floating host when the content owns the status.
    final hasDrawingCanvas =
        status.phase == ActiveTurnStatusPhase.executingTool &&
            status.toolName == 'generate_image' &&
            item.block?.type == AssistantTurnBlockType.toolWorkflow &&
            _extractWorkflowSteps(item.block!).lastOrNull?.status ==
                ToolWorkflowStepStatus.running;
    return KeyedSubtree(
      key: item.statusAnchorKey,
      child: hasDrawingCanvas
          ? const SizedBox.shrink()
          : TickerMode(
              enabled: !item.hideInlineStatus,
              child: IgnorePointer(
                ignoring: item.hideInlineStatus,
                child: Opacity(
                  opacity: item.hideInlineStatus ? 0 : 1,
                  alwaysIncludeSemantics: !item.hideInlineStatus,
                  child: UnifiedTurnStatusBar(status: status, target: target),
                ),
              ),
            ),
    );
  }

  Widget _buildUserBubble(BuildContext context, WidgetRef ref) {
    final gap = Theme.of(context).extension<AppSpacing>()!;
    final message = item.userMessage!;
    final taskId = message.payloadJson?['personalTaskId'];
    final taskTitle = switch (message.payloadJson?['personalTaskTitle']) {
      final String value => value.trim(),
      _ => '',
    };
    final isTask = taskId is int &&
        taskId > 0 &&
        ref.watch(currentGroupProvider.select((group) => group?.isLocal)) ==
            true;
    final originLabel = isTask
        ? ['个人任务', if (taskTitle.isNotEmpty) taskTitle].join(' · ')
        : null;
    final photos = message.attachments
        .where((a) => a.kind == ChatAttachmentKind.image)
        .toList();
    return Padding(
      padding: EdgeInsets.only(right: gap.sm, bottom: gap.xxs),
      child: GestureDetector(
        onLongPressStart: (event) =>
            onLongPressMessage(message, event.globalPosition),
        child: Column(children: [
          for (final doc in message.attachments)
            if (doc.kind == ChatAttachmentKind.document)
              Padding(
                  padding: EdgeInsets.only(bottom: gap.xxs),
                  child: ChatDocumentAttachment(attachment: doc)),
          if (photos.isNotEmpty)
            ChatMessageImageAttachments(attachments: photos),
          if (message.text.trim().isNotEmpty) ...[
            if (message.attachments.isNotEmpty) SizedBox(height: gap.xs),
            UserAnchorBubble(
                text: message.text,
                originLabel: originLabel,
                longPressFeedback: true),
          ],
        ]),
      ),
    );
  }

  Widget _buildContextBoundary() {
    final message = item.boundaryMessage!;
    return ContextBoundaryDivider(text: message.text);
  }

  Widget _buildAssistantBlock(BuildContext context, WidgetRef ref) {
    final block = item.block!;
    final sourceMessage = item.sourceMessage;
    final toolUiRegistry = ref.watch(toolUiRendererRegistryProvider);
    final motion = Theme.of(context).extension<AppMotion>()!;

    final isFailedMessage = sourceMessage?.status == MessageStatus.failed;
    late final Widget blockWidget;
    switch (block.type) {
      case AssistantTurnBlockType.analysis:
        final hasReasoning = (block.reasoningText ?? '').trim().isNotEmpty;
        blockWidget = isFailedMessage
            ? FinalResponseBlock(
                title: block.title ?? '最终回答',
                text: block.text ?? '',
                reasoningText: block.reasoningText,
                markdownCacheKey: item.stableKey,
                components: false,
                isError: true,
                onReasoningExpansionChanged: hasReasoning
                    ? (_) => onActiveStatusLayoutChanged?.call()
                    : null,
              )
            : AssistantDocBlock(
                text: block.text ?? '',
                reasoningText: block.reasoningText,
                selectable: true,
                reasoningVariant: hasReasoning
                    ? ReasoningSectionVariant.finalAnswerCollapsible
                    : ReasoningSectionVariant.toolUseInline,
                reasoningInitiallyExpanded: hasReasoning,
                onReasoningExpansionChanged: hasReasoning
                    ? (_) => onActiveStatusLayoutChanged?.call()
                    : null,
                markdownCacheKey: item.stableKey,
              );
        break;
      case AssistantTurnBlockType.finalResponse:
        final isRuntimePreview = block.payload?['isRuntimePreview'] == true;
        final isStreaming = sourceMessage?.status == MessageStatus.generating ||
            isRuntimePreview;
        // Stable cache key shared with the persisted state so the markdown
        // KeepAlive subtree carries across the streaming→completed handoff
        // instead of remounting. `logicalId` (when present) is the shared
        // identity contract emitted by both projection sources.
        final markdownCacheKey = block.logicalId?.trim().isNotEmpty == true
            ? 'final:${block.logicalId}'
            : item.stableKey;
        final canRevisit = sourceMessage?.status == MessageStatus.failed ||
            sourceMessage?.status == MessageStatus.interrupted;
        final prompt = canRevisit
            ? item.sourceMessages.where((m) => m.isUser).firstOrNull
            : null;
        final actions = MessageDraftActions(context, ref);
        final terminal = !canRevisit && block.payload?['isFinalAnswer'] == true;
        final turnId = block.payload?['agentTurnId'];
        final group = ref.read(currentGroupProvider);
        final local = group?.isLocal == true && group?.id == currentGroupId;
        final references = terminal && !isStreaming
            ? referencesForTurn(
                answer: block.text ?? '',
                messages: group == null || local
                    ? item.turnResults ?? item.sourceMessages
                    : const [],
                sourceMessage: sourceMessage,
                turnId: turnId is int ? turnId : null,
              )
            : null;
        final interruptedTurn = sourceMessage?.payloadJson?['agentTurnId'];
        final localFailure =
            local && sourceMessage?.status == MessageStatus.failed;
        final interrupted =
            sourceMessage?.status == MessageStatus.interrupted &&
                sourceMessage?.payloadJson?['processInterrupted'] == true;
        final task = local &&
                currentGroupId != null &&
                interruptedTurn is int &&
                (localFailure || interrupted)
            ? (groupId: currentGroupId!, turnId: interruptedTurn)
            : null;
        final canContinue = task != null &&
            ref.watch(_canContinueProvider(task)).valueOrNull == true;
        final allowAnswerMedia = local &&
            (block.payload?['isFinalAnswer'] == true ||
                block.payload?['isTerminal'] != false &&
                    (isRuntimePreview ||
                        sourceMessage?.status == MessageStatus.interrupted));
        final applicationGroupId =
            local && terminal && !isStreaming ? currentGroupId : null;
        final suggestsSettingsCheck = localFailure &&
            sourceMessage?.payloadJson?['suggestsSettingsCheck'] == true;
        final finalResponse = FinalResponseBlock(
          onChooseModel: localFailure
              ? () => ref
                  .read(modelPickerRequestProvider(currentGroupId).notifier)
                  .state++
              : null,
          onOpenModelSettings: suggestsSettingsCheck
              ? () async {
                  final repository = ref.read(appSettingsRepositoryProvider);
                  await Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => ModelManagementPage(
                        repository: repository,
                        recommendations:
                            ref.read(modelRecommendationControllerProvider),
                      ),
                    ),
                  );
                  if (context.mounted) {
                    ref.invalidate(chatModelSelectionProvider);
                  }
                }
              : null,
          onContinueInterrupted: canContinue
              ? () => actions.continueInterrupted(task.turnId)
              : null,
          references: references,
          answerMediaByLine: allowAnswerMedia ? block.answerMediaByLine : null,
          answerMediaById: allowAnswerMedia ? block.answerMediaById : null,
          answerGeo: allowAnswerMedia ? block.answerGeo : null,
          onInsertDraft: actions.insertDraft,
          onOpenLocalLink: applicationGroupId == null
              ? null
              : answerApplicationLinkAction(
                  context: context,
                  ref: ref,
                  groupId: applicationGroupId,
                  answer: sourceMessage,
                  turnResults: item.turnResults ?? const [],
                ),
          onQuote: terminal ? actions.quote : null,
          onEditPrompt: prompt == null ? null : () => actions.edit(prompt),
          components: !isFailedMessage &&
              (isRuntimePreview || block.payload?['isFinalAnswer'] == true),
          isError: isFailedMessage,
          title: block.title ?? '最终回答',
          text: block.text ?? '',
          reasoningText: block.reasoningText,
          markdownCacheKey: markdownCacheKey,
          isStreaming: isStreaming,
          streamTraceId: block.payload?['streamTraceId'] as String?,
          streamTurnId: block.payload?['streamTurnId'] as String?,
          onReasoningExpansionChanged: (_) =>
              onActiveStatusLayoutChanged?.call(),
        );
        blockWidget = finalResponse;
        break;
      case AssistantTurnBlockType.structuredOutput:
        if (sourceMessage?.contentType ==
            MessageContentType.askUserQuestionPrompt) {
          // The live form belongs to the decision panel. A preliminary
          // prompt can arrive before persistence assigns the answer draft ID.
          blockWidget = sourceMessage!.id != null
              ? const SizedBox.shrink()
              : AskUserQuestionTimelineCard(message: sourceMessage);
          break;
        }
        if (sourceMessage?.contentType ==
            MessageContentType.askUserQuestionResult) {
          blockWidget = AskUserQuestionResultCard(message: sourceMessage!);
          break;
        }
        blockWidget = AppPressFeedback(
          enabled: sourceMessage != null,
          pressedScale: 1,
          longPressOnly: true,
          child: GestureDetector(
            onLongPressStart: sourceMessage == null
                ? null
                : (event) =>
                    onLongPressMessage(sourceMessage, event.globalPosition),
            child: StructuredOutputBlock(
              title: block.title ?? 'Structured Output',
              fields: _extractStructuredFields(block),
            ),
          ),
        );
        break;
      case AssistantTurnBlockType.toolResultSummary:
        final result = block.toolResult ??
            (block.payload == null
                ? null
                : ToolResult.fromJson(block.payload!));
        if (result == null) {
          blockWidget = AssistantDocBlock(
            text: block.text ?? '',
            reasoningText: block.reasoningText,
            markdownCacheKey: item.stableKey,
          );
          break;
        }
        // A projected result is terminal. Never replay an earlier "running"
        // invocation just to keep an animation on screen.
        blockWidget = _buildToolResultBlockWidget(
          context: context,
          result: result,
          sourceMessage: sourceMessage,
          toolUiRegistry: toolUiRegistry,
        );
        break;
      case AssistantTurnBlockType.toolWorkflow:
        blockWidget = _buildToolWorkflowBlockWidget(
          context: context,
          ref: ref,
          block: block,
          sourceMessage: sourceMessage,
          toolUiRegistry: toolUiRegistry,
        );
        break;
      case AssistantTurnBlockType.artifact:
        final projection = block.artifactProjection;
        final artifact = ArtifactBlock(
          key: ValueKey(projection?.instanceId ?? projection?.artifactId),
          projection: projection,
          verifyApplicationHistory: true,
          lastProgressAt:
              _artifactOwnsStatus ? item.activeStatus?.lastProgressAt : null,
          statusAnchorKey: _artifactOwnsStatus ? item.statusAnchorKey : null,
          hideInlineStatus: _artifactOwnsStatus && item.hideInlineStatus,
          logicalId: block.logicalId,
          onLongPressTitle: sourceMessage == null
              ? null
              : () {
                  final row = context.findRenderObject()! as RenderBox;
                  onLongPressMessage(
                      sourceMessage,
                      row.localToGlobal(Offset(
                          row.size.width / 2, kMinInteractiveDimension)));
                },
        );
        blockWidget = projection?.isApplication == true
            ? artifact
            : ArtifactKeepAlive(child: artifact);
        break;
    }

    final assistantAttachments =
        sourceMessage?.attachments ?? const <ChatAttachment>[];
    // A renderer can use the photos themselves as the entire result.
    final gap = Theme.of(context).extension<AppSpacing>()!;
    final Widget blockWithAttachments;
    if (blockWidget is ChatMessageImageAttachments) {
      blockWithAttachments = Padding(
        padding: EdgeInsets.symmetric(horizontal: gap.sm),
        child: blockWidget,
      );
    } else if (assistantAttachments.isEmpty) {
      blockWithAttachments = blockWidget;
    } else {
      blockWithAttachments = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          blockWidget,
          SizedBox(height: gap.xs),
          Padding(
            padding: EdgeInsets.symmetric(horizontal: gap.sm),
            child: ChatMessageImageAttachments(
              alignment: Alignment.centerLeft,
              attachments: assistantAttachments,
            ),
          ),
        ],
      );
    }

    final shouldUseBlockTransition =
        block.type == AssistantTurnBlockType.toolResultSummary ||
            block.type == AssistantTurnBlockType.toolWorkflow;
    if (!shouldUseBlockTransition) {
      return blockWithAttachments;
    }

    return AnimatedSwitcher(
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : motion.quick,
      switchInCurve: motion.easeOut,
      switchOutCurve: motion.easeIn,
      transitionBuilder: (child, animation) {
        return FadeTransition(opacity: animation, child: child);
      },
      child: KeyedSubtree(
        key: ValueKey('${block.type.name}_${block.id}_${block.text ?? ''}'),
        child: blockWithAttachments,
      ),
    );
  }

  Widget _buildToolResultBlockWidget({
    required BuildContext context,
    required ToolResult result,
    required ChatMessage? sourceMessage,
    required ToolUiRendererRegistry toolUiRegistry,
  }) {
    // A call skipped after an earlier step never produced a preview or
    // actionable result. Keep its outcome visible, even for delivery tools.
    if (result.isSkipped || result.errorMessage == 'tool_cancelled') {
      return ToolInlineStepRow(
          model: ToolCardPresentationMapper.mapResult(result));
    }
    final customResultWidget =
        toolUiRegistry.findResultRenderer(result.toolName)?.buildResult(
              context,
              result: result,
              sourceMessage: sourceMessage,
            );
    if (customResultWidget != null) {
      return customResultWidget;
    }
    final presentation = ToolCardPresentationMapper.mapResult(result);
    return ToolInlineStepRow(model: presentation);
  }

  Widget _buildToolWorkflowBlockWidget({
    required BuildContext context,
    required WidgetRef ref,
    required AssistantTurnBlock block,
    required ChatMessage? sourceMessage,
    required ToolUiRendererRegistry toolUiRegistry,
  }) {
    final steps = _extractWorkflowSteps(block);
    if (steps.isNotEmpty &&
        steps.every((step) => step.toolName == 'ask_user_question')) {
      return const SizedBox.shrink();
    }
    final manualExpandedStepId =
        ref.watch(toolWorkflowExpansionProvider)[block.turnId];
    final expandedStepId = resolveWorkflowExpandedStepId(
      turnId: block.turnId,
      steps: steps,
      manualExpandedStepId: manualExpandedStepId,
    );
    final latestStep = steps.isEmpty ? null : steps.last;
    final customWorkflowWidget = latestStep == null
        ? null
        : toolUiRegistry
            .findWorkflowRenderer(latestStep.toolName)
            ?.buildWorkflowStep(
            context,
            steps: steps,
            sourceMessage: sourceMessage,
            isExpanded: latestStep.toolName == 'generate_image'
                ? latestStep.stepId == manualExpandedStepId
                : latestStep.stepId == expandedStepId,
            onTap: () {
              ref
                  .read(toolWorkflowExpansionProvider.notifier)
                  .toggleExpandedStep(
                    turnId: block.turnId,
                    stepId: latestStep.stepId,
                  );
              onActiveStatusLayoutChanged?.call();
            },
          );
    if (customWorkflowWidget != null) {
      return customWorkflowWidget;
    }
    if (latestStep == null) {
      return const SizedBox.shrink();
    }
    final presentation = ToolCardPresentationMapper.mapStep(latestStep);
    return ToolInlineStepRow(model: presentation);
  }

  Map<String, String> _extractStructuredFields(AssistantTurnBlock block) {
    final payload = block.payload;
    if (payload == null) {
      return {
        '内容': block.text ?? '',
      };
    }

    return payload.map((key, value) => MapEntry(key, '$value'));
  }

  List<ToolWorkflowStep> _extractWorkflowSteps(AssistantTurnBlock block) {
    final typedSteps = block.workflowSteps;
    if (typedSteps != null) {
      return typedSteps;
    }

    final rawSteps = block.payload?['steps'];
    if (rawSteps is! List) {
      return const [];
    }

    return rawSteps.whereType<Map>().map((rawStep) {
      final json = Map<String, dynamic>.from(rawStep.cast<dynamic, dynamic>());
      final statusName = json['status'] as String? ?? 'proposed';
      final status = ToolWorkflowStepStatus.values.firstWhere(
        (value) => value.name == statusName,
        orElse: () => ToolWorkflowStepStatus.proposed,
      );

      return ToolWorkflowStep(
        stepId: json['stepId'] as String? ?? 'unknown-step',
        turnId: json['turnId'] as String? ?? block.turnId,
        toolName: json['toolName'] as String? ?? 'unknown_tool',
        title: json['title'] as String? ?? '',
        summary: json['summary'] as String? ?? '',
        status: status,
        requiresConfirmation: json['requiresConfirmation'] as bool? ?? false,
        executionPolicy: json['executionPolicy'] as String?,
        toolAccess: json['toolAccess'] is Map
            ? Map<String, dynamic>.from(json['toolAccess'] as Map)
            : null,
        details: json['details'] is Map
            ? Map<String, dynamic>.from(json['details'] as Map)
            : const {},
      );
    }).toList();
  }
}

/// Keep the original tween alive across token, status and layout updates.
/// A new group or message gets a fresh decision through the parent key.
class _RowEntrance extends StatefulWidget {
  const _RowEntrance({
    required super.key,
    required this.animateOnMount,
    required this.inlineStatus,
    required this.child,
  });

  final bool animateOnMount;
  final Widget? inlineStatus;
  final Widget child;

  @override
  State<_RowEntrance> createState() => _RowEntranceState();
}

class _RowEntranceState extends State<_RowEntrance> {
  // Keep this mount decision fixed. A running entrance settles in place if
  // reduced motion turns on; removing its wrapper would remount the answer.
  late final _animate =
      widget.animateOnMount && !MediaQuery.disableAnimationsOf(context);

  @override
  Widget build(BuildContext context) {
    final status = widget.inlineStatus;
    Widget content = widget.child;
    if (_animate) {
      final motion = Theme.of(context).extension<AppMotion>()!;
      content = MessageGrowthAnimation(
        beginScale: 1,
        offsetY: 6,
        duration: motion.standard,
        curve: motion.easeOut,
        child: content,
      );
    }
    // Keep the same parent when the status retires, including when no entrance
    // ran. Replacing it would reset code wrapping and horizontal table scroll.
    // The floating-status anchor must stay outside the translation.
    return SizeChangedLayoutNotifier(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [content, if (status != null) status],
      ),
    );
  }
}
