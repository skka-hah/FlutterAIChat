import 'dart:async';

import 'package:ai_chat/models/chat/answer_geo.dart';
import 'package:ai_chat/models/chat/answer_media.dart';
import 'package:ai_chat/models/debug/streaming_trace_snapshot.dart';
import 'package:ai_chat/providers/streaming_trace_providers.dart';
import 'package:ai_chat/services/presentation/turn_sources.dart';
import 'package:ai_chat/theme/app_control_style.dart';
import 'package:ai_chat/theme/app_motion.dart';
import 'package:ai_chat/theme/app_spacing.dart';
import 'package:ai_chat/theme/app_theme_context.dart';
import 'package:ai_chat/theme/app_typography.dart';
import 'package:ai_chat/widgets/chat_blocks/answer_action_button.dart';
import 'package:ai_chat/widgets/chat_blocks/answer_media_block.dart';
import 'package:ai_chat/widgets/chat_blocks/read_answer_button.dart';
import 'package:ai_chat/widgets/chat_blocks/answer_selection.dart';
import 'package:ai_chat/widgets/chat_blocks/answer_sources_menu.dart';
import 'package:ai_chat/widgets/chat_blocks/reasoning_section.dart';
import 'package:ai_chat/widgets/chat_timeline/stable_markdown_block.dart';
import 'package:answer_ui/answer_ui.dart';
import 'package:ai_chat/services/answer_ui/host_answer_ui_engine.dart';
import 'package:ai_chat/widgets/answer_ui/answer_ui_markdown_bridge.dart';
import 'package:ai_chat/widgets/markdown/flutter_markdown_impl.dart';
import 'package:ai_chat/widgets/shared/app_chat_icons.dart';
import 'package:ai_chat/widgets/shared/app_icon.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Final answer block used for both streaming preview and persisted state.
///
/// A single widget renders both phases so the timeline performs no widget-type
/// swap when truth takeover lands; only the text data updates. The streaming
/// phase shows a breathing cursor overlay and a collapsible reasoning section
/// that defaults to expanded, while the completed phase collapses reasoning by
/// default and renders the optional document title.
class FinalResponseBlock extends ConsumerStatefulWidget {
  final String title;

  /// Markdown source text. Always rendered through [FlutterMarkdownImpl] so
  /// streaming and completed states share the same parser and layout.
  final String text;
  final String? reasoningText;

  /// Stable cache key shared with the persisted state when the block describes
  /// the same logical answer; lets [StableMarkdownBlock] keep the subtree
  /// alive across the streaming→completed transition.
  final String? markdownCacheKey;
  final ValueChanged<bool>? onReasoningExpansionChanged;

  /// Receives a reader-selected excerpt, never the unselected answer.
  final ValueChanged<String>? onQuote;

  /// Returns an interrupted or failed request to the composer for review.
  final VoidCallback? onEditPrompt;

  /// Prepare a new, editable continuation after process interruption.
  final VoidCallback? onContinueInterrupted;

  /// Opens the existing model menu without retrying the failed request.
  final VoidCallback? onChooseModel;

  /// Opens model settings to inspect Base URL, API key, or provider status.
  final VoidCallback? onOpenModelSettings;

  /// Sources for the optional sheet, independent of the answer text.
  final AnswerReferences? references;

  /// Tool assets the host resolved at their positions in this answer.
  /// Null means the source is outside the local answer media contract.
  final Map<int, ResolvedAnswerMedia>? answerMediaByLine;

  /// Turn-verified photos and visualizations indexed by exact ID for Answer UI blocks.
  final Map<String, ResolvedAnswerMedia>? answerMediaById;

  /// Turn-verified geographic places and routes resolved from local tool receipts.
  final ResolvedAnswerGeo? answerGeo;

  /// Explicitly inserts text from an interactive Answer UI control into the draft.
  final ValueChanged<String>? onInsertDraft;

  /// Opens a local application reference verified by the owning timeline row.
  final ValueChanged<String>? onOpenLocalLink;

  /// True while SSE deltas are still arriving. Drives cursor visibility and
  /// reasoning default expansion; never changes which widget renders the body.
  final bool isStreaming;

  /// Intermediate planner messages can share this layout without rich content.
  final bool components;

  /// True when this block represents a system/request/tool failure notice
  /// rather than a normal model reply. Framed in a distinct alert box.
  final bool isError;

  /// Optional streaming trace correlation, only used while [isStreaming].
  final String? streamTraceId;
  final String? streamTurnId;

  const FinalResponseBlock({
    super.key,
    required this.title,
    required this.text,
    this.reasoningText,
    this.markdownCacheKey,
    this.onReasoningExpansionChanged,
    this.onQuote,
    this.onEditPrompt,
    this.onContinueInterrupted,
    this.onChooseModel,
    this.onOpenModelSettings,
    this.references,
    this.answerMediaByLine,
    this.answerMediaById,
    this.answerGeo,
    this.onInsertDraft,
    this.onOpenLocalLink,
    this.isStreaming = false,
    this.components = true,
    this.isError = false,
    this.streamTraceId,
    this.streamTurnId,
  });

  @override
  ConsumerState<FinalResponseBlock> createState() => _FinalResponseBlockState();
}

class _FinalResponseBlockState extends ConsumerState<FinalResponseBlock>
    with WidgetsBindingObserver {
  static final _nonWhitespace = RegExp(r'\S');
  GlobalKey? _markdownKey;
  ScrollPosition? _waitingForScroll;
  bool _frameScheduled = false;
  bool _waitingForResume = false;
  bool _pendingVisibility = true;
  bool _hasReportedFirstVisible = false;
  bool _isCopied = false;
  final AnswerUiSessionStore _answerUiSessions = AnswerUiSessionStore();
  final AnswerUiVisualizationClaimRegistry _visualizationClaimRegistry =
      AnswerUiVisualizationClaimRegistry();
  Timer? _copiedResetTimer;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _scheduleVisibilityCheck();
  }

  @override
  void didUpdateWidget(covariant FinalResponseBlock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.streamTraceId != widget.streamTraceId ||
        oldWidget.streamTurnId != widget.streamTurnId) {
      _hasReportedFirstVisible = false;
      _pendingVisibility = true;
    }
    if (oldWidget.markdownCacheKey != widget.markdownCacheKey) {
      _visualizationClaimRegistry.clear();
    }
    if (oldWidget.text != widget.text || !oldWidget.isStreaming) {
      _pendingVisibility = true;
    }
    _scheduleVisibilityCheck();
  }

  @override
  void dispose() {
    _answerUiSessions.dispose();
    _visualizationClaimRegistry.dispose();
    _stopWaiting();
    _copiedResetTimer?.cancel();
    super.dispose();
  }

  void _stopWaiting() {
    _waitingForScroll?.removeListener(_scheduleVisibilityCheck);
    _waitingForScroll = null;
    if (_waitingForResume) {
      WidgetsBinding.instance.removeObserver(this);
      _waitingForResume = false;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _scheduleVisibilityCheck();
  }

  void _scheduleVisibilityCheck() {
    if (!widget.isStreaming ||
        (widget.streamTraceId?.trim().isEmpty ?? true) ||
        (widget.streamTurnId?.trim().isEmpty ?? true) ||
        !_nonWhitespace.hasMatch(widget.text)) {
      _pendingVisibility = false;
      _stopWaiting();
      return;
    }
    if (!_pendingVisibility || _frameScheduled) return;
    _markdownKey ??= GlobalKey();
    _frameScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _frameScheduled = false;
      if (mounted && _pendingVisibility) _reportVisibilityStages();
    });
  }

  // Check only the Markdown box's paint path. Cached list rows, Offstage and
  // a visible title above a clipped answer do not count as visible text.
  bool _bodyVisible() {
    final box = _markdownKey?.currentContext?.findRenderObject();
    if (box is! RenderBox ||
        !box.attached ||
        !box.hasSize ||
        box.size.isEmpty) {
      return false;
    }
    RenderObject anchor = box;
    var bounds = box.paintBounds;
    for (RenderObject child = box;
        child.parent != null;
        child = child.parent!) {
      final parent = child.parent!;
      if (!parent.paintsChild(child)) return false;
      final clip = parent.describeApproximatePaintClip(child) ??
          (parent.parent == null ? parent.paintBounds : null);
      if (clip == null) continue;
      bounds = MatrixUtils.transformRect(anchor.getTransformTo(parent), bounds);
      if (!bounds.isFinite || !bounds.overlaps(clip)) return false;
      bounds = bounds.intersect(clip);
      anchor = parent;
    }
    return true;
  }

  void _reportVisibilityStages() {
    final binding = WidgetsBinding.instance;
    if (binding.lifecycleState != null &&
        binding.lifecycleState != AppLifecycleState.resumed) {
      if (!_waitingForResume) binding.addObserver(this);
      _waitingForResume = true;
      return;
    }
    if (!_bodyVisible()) {
      // A buffered answer can scroll into view without another model delta.
      final position = Scrollable.maybeOf(context)?.position;
      if (position != _waitingForScroll) {
        _stopWaiting();
        _waitingForScroll = position;
        position?.addListener(_scheduleVisibilityCheck);
      }
      return;
    }
    _stopWaiting();
    _pendingVisibility = false;
    final traceId = widget.streamTraceId!.trim();
    final turnId = widget.streamTurnId!.trim();
    final recorder = ref.read(selectedStreamingTraceNotifierProvider);
    final trace = recorder.activeSnapshot;
    if (trace != null &&
        (trace.traceId != traceId ||
            trace.turnId != turnId ||
            trace.status != StreamingTraceLifecycleStatus.running)) {
      return;
    }
    // A recycled row can rejoin an already-visible answer.
    final first = !_hasReportedFirstVisible &&
        !(trace?.entries.any((entry) =>
                entry.stage == StreamingTraceStage.uiFirstVisible &&
                entry.details['source'] == 'final_response_text') ??
            false);
    _hasReportedFirstVisible = true;
    recorder.recordStage(
      traceId: traceId,
      turnId: turnId,
      stage: first
          ? StreamingTraceStage.uiFirstVisible
          : StreamingTraceStage.uiUpdated,
      timestamp: DateTime.now(),
      details: {
        'source': 'final_response_text',
        'textLength': widget.text.length,
        // First-visible timing is persisted. Preview text is runtime-only.
        if (!first)
          'previewText': String.fromCharCodes(widget.text.runes.take(48)),
      },
    );
  }

  AnswerUiEngine _resolveEngine({required bool watch}) {
    if (context.findAncestorWidgetOfExactType<UncontrolledProviderScope>() !=
        null) {
      return watch
          ? ref.watch(answerUiEngineProvider)
          : ref.read(answerUiEngineProvider);
    }
    return defaultHostAnswerUiEngine;
  }

  String get _readableText =>
      widget.components || widget.answerMediaByLine != null
          ? readableAnswer(
              widget.text,
              components: widget.components,
              mediaByLine: widget.answerMediaByLine,
              mediaById: widget.answerMediaById,
              geoResolver: widget.isError ||
                      widget.answerGeo == null ||
                      widget.answerGeo!.isEmpty
                  ? null
                  : HostAnswerUiGeoPort(widget.answerGeo!),
              engine: _resolveEngine(watch: false),
            )
          : widget.text;

  Future<void> _pickExcerpt() async {
    final original = widget;
    final excerpt = await pickAnswerExcerpt(context, _readableText);
    if (!mounted ||
        excerpt == null ||
        widget.isStreaming ||
        widget.markdownCacheKey != original.markdownCacheKey ||
        widget.text != original.text) {
      return;
    }
    widget.onQuote?.call(excerpt);
  }

  Future<void> _copyAnswerBody() async {
    await Clipboard.setData(ClipboardData(text: _readableText));
    if (!mounted) {
      return;
    }
    _copiedResetTimer?.cancel();
    setState(() => _isCopied = true);
    _copiedResetTimer = Timer(const Duration(seconds: 2), () {
      if (!mounted) {
        return;
      }
      setState(() => _isCopied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final motion = Theme.of(context).extension<AppMotion>()!;
    final spacing = Theme.of(context).extension<AppSpacing>()!;

    final hasReasoning = (widget.reasoningText ?? '').trim().isNotEmpty;
    final showTitle =
        !widget.isError && widget.title.trim().isNotEmpty && widget.title != '最终回答';
    final showCopyButton = !widget.isStreaming && widget.text.trim().isNotEmpty;
    final references =
        widget.isStreaming || widget.isError ? null : widget.references;
    final allowComponents = !widget.isError && widget.components;

    // Streaming and completed phases render the exact same Markdown subtree
    // so takeover is a pure text update with no visual transition. The
    // active-turn status bar already conveys "is streaming" elsewhere, so
    // no inline cursor is needed here.
    final stableMarkdown = StableMarkdownBlock(
      cacheKey: widget.markdownCacheKey ??
          'final:${widget.title.trim()}:${widget.text.hashCode}',
      child: AnswerSelection(
        onQuote: widget.isStreaming || widget.isError ? null : widget.onQuote,
        footer: (hasSelection, quoteSelection) => !showCopyButton
            ? const SizedBox.shrink()
            : Padding(
                padding: EdgeInsets.only(top: spacing.xxs),
                child: Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    AnswerActionButton.action(
                      action: _isCopied ? AppChatIcon.copied : AppChatIcon.copy,
                      onPressed: _copyAnswerBody,
                    ),
                    if (allowComponents && widget.onEditPrompt == null)
                      ReadAnswerButton(
                        answerId: widget.markdownCacheKey,
                        text: () => _readableText,
                      ),
                    if (!widget.isError && widget.onQuote != null)
                      AnswerActionButton.action(
                        action: AppChatIcon.quote,
                        onPressed: hasSelection ? quoteSelection : _pickExcerpt,
                      ),
                    if (references != null && references.sources.isNotEmpty)
                      AnswerSourcesMenu(sources: references.sources),
                    if (widget.onContinueInterrupted != null)
                      AnswerActionButton(
                        tooltip: '准备继续上次任务',
                        icon: LucideIcons.circlePlay,
                        onPressed: widget.onContinueInterrupted!,
                      ),
                    if (widget.onChooseModel != null)
                      AnswerActionButton(
                        tooltip: '切换模型',
                        icon: LucideIcons.arrowLeftRight,
                        onPressed: widget.onChooseModel!,
                      ),
                    if (widget.onOpenModelSettings != null)
                      AnswerActionButton(
                        tooltip: '模型设置',
                        icon: LucideIcons.slidersHorizontal,
                        onPressed: widget.onOpenModelSettings!,
                      ),
                    if (widget.onEditPrompt != null)
                      AnswerActionButton(
                        tooltip: '重新编辑问题',
                        icon: LucideIcons.pencil,
                        onPressed: widget.onEditPrompt!,
                      ),
                  ],
                ),
              ),
        child: AnswerUiPhase(
          streaming: widget.isStreaming,
          answerId: widget.markdownCacheKey ?? 'final:${widget.title.trim()}',
          engine: _resolveEngine(watch: true),
          sessionStore: _answerUiSessions,
          visualizationClaimRegistry: _visualizationClaimRegistry,
          onInsertDraft: widget.onInsertDraft,
          child: AnswerGeoScope(
            geo: widget.isError
                ? ResolvedAnswerGeo.empty
                : (widget.answerGeo ?? ResolvedAnswerGeo.empty),
            child: AnswerMediaScope(
              byLine: widget.isError
                  ? const {}
                  : (widget.answerMediaByLine ?? const {}),
              byId: widget.isError
                  ? const {}
                  : (widget.answerMediaById ?? const {}),
              child: FlutterMarkdownImpl(
                key: _markdownKey,
                data: widget.text,
                components: allowComponents,
                answerMedia: !widget.isError && widget.answerMediaByLine != null,
                onOpenLocalLink: widget.isError ? null : widget.onOpenLocalLink,
              ),
            ),
          ),
        ),
      ),
    );

    final Widget bodyContent = widget.isError
        ? Semantics(
            container: true,
            child: DecoratedBox(
              key: const ValueKey('chat-error-notice-card'),
              decoration: BoxDecoration(
                color: spec.toolExceptionSurface,
                borderRadius: BorderRadius.circular(spec.core.radius.lg),
                border: Border.all(
                  color: spec.semantic.state.error.withValues(alpha: 0.24),
                  width: spec.core.stroke.thin,
                ),
              ),
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  spacing.md,
                  spacing.sm + spacing.xxs,
                  spacing.md,
                  spacing.sm,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        AppIcon(
                          LucideIcons.circleAlert,
                          size: AppIconSize.sm,
                          color: spec.semantic.state.error,
                        ),
                        SizedBox(width: spacing.xs),
                        Flexible(
                          child: Text(
                            '未能完成',
                            style: context.uiText(
                              AppTextRole.caption,
                              color: spec.semantic.state.error,
                              weight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                    SizedBox(height: spacing.xs),
                    stableMarkdown,
                  ],
                ),
              ),
            ),
          )
        : stableMarkdown;

    return AnimatedOpacity(
      duration: motion.quick,
      curve: motion.easeOut,
      opacity: 1,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          spacing.sm,
          widget.isError ? spacing.xxs : 0,
          spacing.sm,
          widget.isError ? spacing.xs : spacing.xxs,
        ),
        child: SizedBox(
          width: double.infinity,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (showTitle) ...[
                Text(
                  widget.title,
                  style: AppTypography.uiStyle(
                    color: Theme.of(context).colorScheme.onSurface,
                    fontSize: 15,
                    fontWeight: FontWeight.w500,
                    height: 1.14,
                  ),
                ),
                SizedBox(height: spacing.xxs + 1),
              ],
              if (hasReasoning)
                ReasoningSection(
                  text: widget.reasoningText!,
                  variant: ReasoningSectionVariant.finalAnswerCollapsible,
                  initiallyExpanded: widget.isStreaming,
                  onExpansionChanged: widget.onReasoningExpansionChanged,
                ),
              bodyContent,
            ],
          ),
        ),
      ),
    );
  }
}
