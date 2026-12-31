import 'dart:convert';

import 'package:answer_ui/answer_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:markdown/markdown.dart' as md;

import '../../models/chat/answer_math_block_syntax.dart';
import '../../models/chat/answer_media.dart';
import '../../models/chat/answer_ui_fence_syntax.dart';
import '../../theme/app_theme_context.dart';
import '../../theme/app_typography.dart';
import '../../services/answer_ui/host_answer_ui_engine.dart';
import '../animations/action_mark.dart';
import '../chat_blocks/answer_media_block.dart';
import '../chat_blocks/artifact_block.dart';
import '../markdown/callout_block_syntax.dart';
import '../markdown/reader_link.dart';

export '../../models/chat/answer_ui_fence_syntax.dart';

/// Carries streaming phase, stable answer identity, and explicit draft callback
/// into Markdown subtrees without breaking [MarkdownBody] caching.
class AnswerUiPhase extends InheritedWidget {
  const AnswerUiPhase({
    super.key,
    required this.streaming,
    this.answerId = '',
    this.engine,
    this.sessionStore,
    this.visualizationClaims,
    this.onInsertDraft,
    required super.child,
  });

  final bool streaming;
  final String answerId;
  final AnswerUiEngine? engine;
  final AnswerUiSessionStore? sessionStore;
  final Map<String, String>? visualizationClaims;
  final ValueChanged<String>? onInsertDraft;

  @override
  bool updateShouldNotify(AnswerUiPhase oldWidget) =>
      streaming != oldWidget.streaming ||
      answerId != oldWidget.answerId ||
      engine != oldWidget.engine ||
      sessionStore != oldWidget.sessionStore ||
      visualizationClaims != oldWidget.visualizationClaims ||
      onInsertDraft != oldWidget.onInsertDraft;
}

/// Shared indicator for a streamed `answer-media` fence still awaiting closure.
class PendingAnswerBlock extends StatelessWidget {
  const PendingAnswerBlock({super.key});

  @override
  Widget build(BuildContext context) {
    final phase = context.dependOnInheritedWidgetOfExactType<AnswerUiPhase>();
    if (phase?.streaming != true) return const Text('内容未生成完整');
    return const Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        ActionMark(glyph: ActionGlyph.write, running: true),
        SizedBox(width: 8),
        Flexible(child: Text('正在生成…')),
      ],
    );
  }
}

/// Port 3: Renders `answer-ui` elements through the active [AnswerUiEngine].
class AnswerUiMarkdownBuilder extends MarkdownElementBuilder {
  AnswerUiMarkdownBuilder({
    required this.markdown,
    this.lineOffset = 0,
    AnswerUiEngine? engine,
  }) : _engine = engine ?? defaultHostAnswerUiEngine;

  final Widget Function(BuildContext context, String text) markdown;
  final int lineOffset;
  final AnswerUiEngine _engine;

  @override
  bool isBlockElement() => true;

  @override
  Widget visitElementAfter(md.Element element, TextStyle? preferredStyle) {
    final source = element.attributes['source'] ?? '';
    final closed = element.attributes['closed'] == 'true';
    final localLine = int.tryParse(element.attributes['line'] ?? '0') ?? 0;
    final absoluteLine = localLine + lineOffset;
    return _AnswerUiSlot(
      key: ValueKey('answer-ui-slot:$absoluteLine'),
      absoluteLine: absoluteLine,
      source: source,
      fenceClosed: closed,
      engine: _engine,
      markdown: markdown,
    );
  }
}

class _AnswerUiSlot extends StatelessWidget {
  const _AnswerUiSlot({
    super.key,
    required this.absoluteLine,
    required this.source,
    required this.fenceClosed,
    required this.engine,
    required this.markdown,
  });

  final int absoluteLine;
  final String source;
  final bool fenceClosed;
  final AnswerUiEngine engine;
  final Widget Function(BuildContext context, String text) markdown;

  @override
  Widget build(BuildContext context) {
    final phase = context.dependOnInheritedWidgetOfExactType<AnswerUiPhase>();
    final mediaScope =
        context.dependOnInheritedWidgetOfExactType<AnswerMediaScope>();
    final isStreaming = (phase?.streaming ?? false) && !fenceClosed;
    final activeEngine = phase?.engine ?? engine;
    final blockKey = '${phase?.answerId ?? ''}:$absoluteLine';

    return AnswerUiTheme(
      data: answerUiThemeFromAppSpec(context),
      child: activeEngine.buildBlock(
        blockKey: blockKey,
        source: source,
        streaming: isStreaming,
        host: AnswerUiHostServices(
          media: HostAnswerUiMediaPort(
            mediaScope?.byId ?? const {},
            claimedVisualizations: phase?.visualizationClaims,
          ),
          actions: HostAnswerUiActionPort(onInsertDraft: phase?.onInsertDraft),
          markdownBuilder: markdown,
          sessionStore: phase?.sessionStore,
        ),
      ),
    );
  }
}

/// Port 4: Bridges host turn-verified media receipts into [AnswerUiMediaPort].
///
/// Tracks visualization ownership by `(artifactId -> slotKey)` across the whole
/// answer so the owning node survives interactive rebuilds (`$state` / local UI
/// updates) while duplicate `EmbedVisualization(id)` calls in the same or
/// another `ui` block cannot mount a second `ArtifactBlock` with the same
/// process-global `GlobalKey`.
class HostAnswerUiMediaPort implements AnswerUiMediaPort {
  HostAnswerUiMediaPort(
    this._mediaById, {
    Map<String, String>? claimedVisualizations,
  }) : _claimedVisualizations = claimedVisualizations ?? <String, String>{};

  final Map<String, ResolvedAnswerMedia> _mediaById;
  final Map<String, String> _claimedVisualizations;

  @override
  AnswerUiPhotoAsset? resolvePhoto(String photoId) {
    final item = _mediaById[photoId];
    if (item is! ResolvedAnswerPhoto) return null;
    final uri = readerWebDestination(item.url);
    if (uri == null) return null;
    return AnswerUiPhotoAsset(
      id: photoId,
      url: item.url,
      description: item.description,
      sourceLabel: uri.host,
    );
  }

  @override
  AnswerUiVisualizationAsset? resolveVisualization(
    String artifactId, {
    String? slotKey,
  }) {
    final item = _mediaById[artifactId];
    if (item is! ResolvedAnswerVisualization) return null;
    final effectiveOwner = slotKey ?? artifactId;
    final existingOwner = _claimedVisualizations[artifactId];
    if (existingOwner != null && existingOwner != effectiveOwner) {
      return null;
    }
    _claimedVisualizations[artifactId] = effectiveOwner;
    return AnswerUiVisualizationAsset(
      id: artifactId,
      title: item.projection.title,
      builder: (_) => ArtifactBlock(
        projection: item.projection,
        logicalId: item.logicalId,
      ),
    );
  }
}

/// Port 5: Handles explicit user actions from Answer UI blocks safely.
class HostAnswerUiActionPort implements AnswerUiActionPort {
  const HostAnswerUiActionPort({this.onInsertDraft});

  final ValueChanged<String>? onInsertDraft;

  @override
  void handleAction(BuildContext context, AnswerUiHostAction action) {
    switch (action) {
      case AnswerUiCopyAction(:final text):
        _copyText(context, text);
      case AnswerUiInsertDraftAction(:final text):
        final insert = onInsertDraft;
        if (insert != null) {
          insert(text);
        } else {
          _copyText(context, text);
        }
      case AnswerUiOpenPhotoAction(:final photo):
        final uri = readerWebDestination(photo.url);
        if (uri != null) {
          _showPhotoDialog(context, photo, uri);
        }
      case AnswerUiOpenLinkAction(:final uri):
        openReaderLink(context, uri);
    }
  }

  void _copyText(BuildContext context, String text) {
    Clipboard.setData(ClipboardData(text: text)).then((_) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(
            content: Text('已复制到剪贴板'),
            behavior: SnackBarBehavior.floating,
            duration: Duration(milliseconds: 1400),
          ),
        );
    }).catchError((_) {});
  }

  void _showPhotoDialog(
    BuildContext context,
    AnswerUiPhotoAsset photo,
    Uri uri,
  ) {
    showDialog<void>(
      context: context,
      builder: (dialogContext) {
        final spec = dialogContext.appThemeSpec;
        return Dialog(
          backgroundColor: spec.paper,
          insetPadding: const EdgeInsets.all(16),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(spec.core.radius.lg),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(spec.core.radius.lg),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.sizeOf(dialogContext).height * 0.65,
                  ),
                  child: InteractiveViewer(
                    child: Image.network(
                      photo.url,
                      fit: BoxFit.contain,
                      gaplessPlayback: true,
                      webHtmlElementStrategy: WebHtmlElementStrategy.fallback,
                      cacheWidth: (MediaQuery.sizeOf(dialogContext).width *
                              MediaQuery.devicePixelRatioOf(dialogContext))
                          .ceil()
                          .clamp(1, 1600),
                      semanticLabel: photo.description,
                      loadingBuilder: (_, child, progress) {
                        if (progress == null) return child;
                        return const SizedBox(
                          height: 180,
                          child: Center(child: CircularProgressIndicator()),
                        );
                      },
                      errorBuilder: (_, __, ___) => SizedBox(
                        height: 140,
                        child: Center(
                          child: Text(
                            '图片暂不可用',
                            style: TextStyle(
                              fontSize: 13,
                              color: spec.secondaryText,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          photo.description.isNotEmpty
                              ? photo.description
                              : '图片来源 · ${uri.host}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            color: spec.secondaryText,
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: () {
                          Navigator.of(dialogContext).pop();
                          if (context.mounted) {
                            openReaderLink(context, uri);
                          }
                        },
                        child: const Text('查看来源'),
                      ),
                      IconButton(
                        tooltip: '关闭',
                        onPressed: () => Navigator.of(dialogContext).pop(),
                        icon: const Icon(LucideIcons.x),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Theme Bridge: maps host [AppThemeSpec] 1:1 into [AnswerUiThemeData].
AnswerUiThemeData answerUiThemeFromAppSpec(BuildContext context) {
  final spec = context.appThemeSpec;
  final s = spec.semantic;
  final c = spec.core;
  return AnswerUiThemeData(
    brightness: spec.brightness,
    paper: s.surfaces.panelBackground,
    surfaceSubtle: s.surfaces.structuralSurface,
    surfaceMuted: s.surfaces.toolResultSurface,
    textPrimary: s.text.primary,
    textSecondary: s.text.secondary,
    textTertiary: s.text.tertiary,
    textInverse: s.text.inverse,
    border: s.interaction.border,
    subtleBorder: s.interaction.subtleBorder,
    accent: s.interaction.focus,
    positive: s.state.success,
    warning: s.state.warning,
    danger: s.state.error,
    info: s.state.info,
    chartPalette: [
      s.chart.series1,
      s.chart.series2,
      s.chart.series3,
      s.chart.series4,
      s.chart.series5,
    ],
    chartGrid: s.chart.grid,
    chartAxis: s.chart.axis,
    spacingXs: c.spacing.xs,
    spacingSm: c.spacing.sm,
    spacingMd: c.spacing.md,
    spacingLg: c.spacing.lg,
    spacingXl: c.spacing.xl,
    radiusSm: c.radius.sm,
    radiusMd: c.radius.md,
    radiusLg: c.radius.lg,
    motionInstant: c.motion.instant,
    motionQuick: c.motion.quick,
    motionStandard: c.motion.standard,
    uiFontFamily: c.typography.uiFontFamily,
    documentFontFamily: c.typography.documentFontFamily,
    codeFontFamily: c.typography.codeFontFamily,
    fontFallback: AppTypography.documentFontFallback,
  );
}

/// Port 6: Replaces rendered Answer UI and answer-media blocks with readable text.
String readableAnswer(
  String text, {
  bool components = true,
  Map<int, ResolvedAnswerMedia>? mediaByLine,
  Map<String, ResolvedAnswerMedia>? mediaById,
  AnswerUiEngine? engine,
}) {
  final activeEngine = engine ?? defaultHostAnswerUiEngine;
  final hasUi = components && activeEngine.mayContainBlock(text);
  final hasMedia = mediaByLine != null && text.contains(answerMediaFence);
  if (!hasUi && !hasMedia) {
    return text;
  }
  final lines = const LineSplitter().convert(text);
  final document = md.Document(
    extensionSet: md.ExtensionSet.gitHubFlavored,
    blockSyntaxes: [
      if (components) AnswerUiFenceSyntax(fenceTag: activeEngine.fenceTag),
      if (hasMedia) const AnswerMediaSyntax(),
      const MathBlockSyntax(),
      const CalloutBlockSyntax(),
    ],
  );
  final nodes = document.parseLines(lines);
  var changed = false;
  final mediaPort = mediaById == null ? null : HostAnswerUiMediaPort(mediaById);
  for (final node in nodes.reversed.whereType<md.Element>()) {
    if (node.tag != 'answer-ui' && node.tag != answerMediaFence) {
      continue;
    }
    final start = int.parse(node.attributes['line']!);
    final length = int.parse(node.attributes['length']!);
    final source = node.attributes['source']!;
    final closed = node.attributes['closed'] == 'true';
    final description = node.tag == answerMediaFence
        ? _readableMedia(
            closed ? AnswerMediaReference.parse(source) : null,
            closed ? (mediaByLine?[start]) : null,
          )
        : activeEngine.projectReadableText(source, media: mediaPort);
    lines.replaceRange(start, start + length, [description]);
    changed = true;
  }
  return changed ? lines.join('\n') : text;
}

String _readableMedia(
  AnswerMediaReference? reference,
  ResolvedAnswerMedia? media,
) {
  if (reference == null) return '媒体内容不可用';
  final caption = reference.caption;
  return switch (media) {
    ResolvedAnswerPhoto(:final url) =>
      '$caption\n图片来源：[${Uri.parse(url).host}](<$url>)',
    _ => caption,
  };
}
