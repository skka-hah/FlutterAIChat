import 'package:ai_chat/theme/app_control_style.dart';
import 'dart:async';

import 'package:ai_chat/models/debug/streaming_trace_snapshot.dart';
import 'package:ai_chat/providers/streaming_trace_providers.dart';
import 'package:ai_chat/theme/app_motion.dart';
import 'package:ai_chat/theme/app_spacing.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/theme/app_typography.dart';
import 'package:ai_chat/widgets/chat_blocks/reasoning_section.dart';
import 'package:ai_chat/widgets/chat_timeline/stable_markdown_block.dart';
import 'package:ai_chat/widgets/inline_components/component_markdown.dart';
import 'package:ai_chat/widgets/markdown/flutter_markdown_impl.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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

  /// Available for a persisted final answer, never for planner text.
  final VoidCallback? onQuote;

  /// Returns an interrupted or failed request to the composer for review.
  final VoidCallback? onEditPrompt;

  /// True while SSE deltas are still arriving. Drives cursor visibility and
  /// reasoning default expansion; never changes which widget renders the body.
  final bool isStreaming;

  /// Intermediate planner messages can share this layout without rich content.
  final bool components;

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
    this.isStreaming = false,
    this.components = true,
    this.streamTraceId,
    this.streamTurnId,
  });

  @override
  ConsumerState<FinalResponseBlock> createState() => _FinalResponseBlockState();
}

class _FinalResponseBlockState extends ConsumerState<FinalResponseBlock> {
  bool _hasReportedFirstVisible = false;
  String _lastReportedText = '';
  bool _isCopied = false;
  Timer? _copiedResetTimer;

  @override
  void initState() {
    super.initState();
    if (widget.isStreaming) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _reportVisibilityStages();
      });
    }
  }

  @override
  void didUpdateWidget(covariant FinalResponseBlock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.isStreaming) {
      return;
    }
    if (oldWidget.text != widget.text ||
        oldWidget.streamTraceId != widget.streamTraceId ||
        oldWidget.streamTurnId != widget.streamTurnId) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _reportVisibilityStages();
      });
    }
  }

  @override
  void dispose() {
    _copiedResetTimer?.cancel();
    super.dispose();
  }

  void _reportVisibilityStages() {
    if (!mounted) {
      return;
    }
    final traceId = widget.streamTraceId?.trim();
    final turnId = widget.streamTurnId?.trim();
    final text = widget.text.trim();
    if (traceId == null ||
        traceId.isEmpty ||
        turnId == null ||
        turnId.isEmpty ||
        text.isEmpty) {
      return;
    }
    final recorder = ref.read(selectedStreamingTraceNotifierProvider);
    final now = DateTime.now();
    if (!_hasReportedFirstVisible) {
      _hasReportedFirstVisible = true;
      _lastReportedText = widget.text;
      recorder.recordStage(
        traceId: traceId,
        turnId: turnId,
        stage: StreamingTraceStage.uiFirstVisible,
        timestamp: now,
        details: {
          'source': 'final_response_text',
          'textLength': widget.text.length,
          'previewText': widget.text,
        },
      );
      return;
    }
    if (_lastReportedText != widget.text) {
      _lastReportedText = widget.text;
      recorder.recordStage(
        traceId: traceId,
        turnId: turnId,
        stage: StreamingTraceStage.uiUpdated,
        timestamp: now,
        details: {
          'source': 'final_response_text',
          'textLength': widget.text.length,
          'previewText': widget.text,
        },
      );
    }
  }

  Future<void> _copyAnswerBody() async {
    final text = widget.components ? readableAnswer(widget.text) : widget.text;
    await Clipboard.setData(ClipboardData(text: text));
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
    final motion = Theme.of(context).extension<AppMotion>()!;
    final spacing = Theme.of(context).extension<AppSpacing>()!;

    final hasReasoning = (widget.reasoningText ?? '').trim().isNotEmpty;
    final showTitle = widget.title.trim().isNotEmpty && widget.title != '最终回答';
    final showCopyButton = !widget.isStreaming && widget.text.trim().isNotEmpty;

    // Streaming and completed phases render the exact same Markdown subtree
    // so takeover is a pure text update with no visual transition. The
    // active-turn status bar already conveys "is streaming" elsewhere, so
    // no inline cursor is needed here.
    final stableMarkdown = StableMarkdownBlock(
      cacheKey: widget.markdownCacheKey ??
          'final:${widget.title.trim()}:${widget.text.hashCode}',
      child: ComponentPhase(
        streaming: widget.isStreaming,
        child: FlutterMarkdownImpl(
          data: widget.text,
          selectable: true,
          components: widget.components,
        ),
      ),
    );

    return AnimatedOpacity(
      duration: motion.quick,
      curve: motion.easeOut,
      opacity: 1,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          spacing.sm,
          0,
          spacing.sm,
          spacing.xxs,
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
                    fontSize: 14.8,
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
              stableMarkdown,
              if (showCopyButton) ...[
                SizedBox(height: spacing.xs),
                Wrap(
                  spacing: spacing.xs,
                  children: [
                    _FinalResponseAction(
                      tooltip: '复制全文',
                      isCopied: _isCopied,
                      onPressed: _copyAnswerBody,
                    ),
                    if (widget.onQuote != null)
                      _FinalResponseAction(
                        label: '引用追问',
                        icon: Icons.format_quote_rounded,
                        onPressed: widget.onQuote!,
                      ),
                    if (widget.onEditPrompt != null)
                      _FinalResponseAction(
                        label: '重新编辑问题',
                        icon: Icons.edit_outlined,
                        onPressed: widget.onEditPrompt!,
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _FinalResponseAction extends StatelessWidget {
  const _FinalResponseAction({
    this.label = '复制',
    this.icon = Icons.copy_outlined,
    this.tooltip,
    this.isCopied = false,
    required this.onPressed,
  });

  final String label;
  final IconData icon;
  final String? tooltip;
  final bool isCopied;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).extension<AppThemeSpec>()!;

    return Tooltip(
      message: tooltip ?? label,
      child: TextButton.icon(
        onPressed: onPressed,
        style: TextButton.styleFrom(
          padding: EdgeInsets.symmetric(horizontal: colors.core.spacing.xxs),
          minimumSize: const Size(44, 44),
          foregroundColor: isCopied
              ? colors.markdown.copySuccessAccent
              : colors.secondaryText.withValues(alpha: 0.8),
        ),
        icon: AnimatedSwitcher(
          duration: context.motionDuration(colors.core.motion.quick),
          child: Icon(
            isCopied ? Icons.check : icon,
            key: ValueKey<bool>(isCopied),
            size: 16,
          ),
        ),
        label: Text(
          isCopied ? '已复制' : label,
          style: AppTypography.uiStyle(
            color: isCopied
                ? colors.markdown.copySuccessAccent
                : colors.secondaryText.withValues(alpha: 0.8),
            fontSize: 13,
            fontWeight: FontWeight.w500,
            height: 1.0,
          ),
        ),
        iconAlignment: IconAlignment.start,
      ),
    );
  }
}
