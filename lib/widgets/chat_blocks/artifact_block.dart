import 'package:ai_chat/models/artifact/application_display.dart';
import 'package:ai_chat/models/artifact/artifact_turn_projection.dart';
import 'package:ai_chat/models/artifact/artifact_type.dart';
import 'package:ai_chat/pages/application_page.dart';
import 'package:ai_chat/pages/artifact_detail_page.dart';
import 'package:ai_chat/providers/conversation_files_provider.dart';
import 'package:ai_chat/services/artifact/runtime_artifact_preview_parser.dart';
import 'package:ai_chat/theme/app_control_style.dart';
import 'package:ai_chat/theme/app_theme_context.dart';
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:ai_chat/widgets/chat_blocks/answer_action_button.dart';
import 'package:ai_chat/widgets/chat_blocks/artifact_preview_surface.dart';
import 'package:ai_chat/widgets/chat_blocks/operation_elapsed.dart';
import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../shared/app_press_feedback.dart';

final Map<String, GlobalKey> _artifactPreviewSurfaceKeys =
    <String, GlobalKey>{};

GlobalKey _artifactPreviewSurfaceKeyFor(String cacheKey) {
  return _artifactPreviewSurfaceKeys.putIfAbsent(
    cacheKey,
    () => GlobalKey(debugLabel: 'artifact-preview:$cacheKey'),
  );
}

/// Keeps chart gestures separate from the title and full-screen action.
class ArtifactBlock extends StatelessWidget {
  const ArtifactBlock({
    super.key,
    required this.projection,
    this.logicalId,
    this.onLongPressTitle,
    this.statusAnchorKey,
    this.hideInlineStatus = false,
    this.verifyApplicationHistory = false,
    this.lastProgressAt,
  });

  /// Runtime or persisted visual shown in the conversation.
  final ArtifactTurnProjection? projection;

  /// Timeline identity shared across the streaming and final projections.
  final String? logicalId;

  /// Lets the timeline measure the visible loading label instead of the
  /// bottom of a potentially multi-screen document.
  final Key? statusAnchorKey;

  /// The floating status now owns the animation and clock. Keep the
  /// original label's geometry for viewport measurements.
  final bool hideInlineStatus;

  /// Timeline actions require the authoritative application entry across pages.
  final bool verifyApplicationHistory;

  /// Raw argument progress includes script bytes not yet safe to preview.
  final DateTime? lastProgressAt;

  /// Opens the surrounding message actions without intercepting the WebView.
  final VoidCallback? onLongPressTitle;

  @override
  Widget build(BuildContext context) {
    final artifact = projection;
    if (artifact == null) {
      return const SizedBox.shrink();
    }

    if (artifact.isApplication) {
      return _ApplicationCard(
        artifact,
        onLongPressTitle,
        verifyHistory: verifyApplicationHistory,
      );
    }

    final spacing = context.appThemeSpec.core.spacing;
    return Padding(
      padding: EdgeInsets.only(bottom: spacing.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          LayoutBuilder(builder: (context, constraints) {
            // Keep the timer and preview independently measurable when the
            // title needs a full line at large accessibility text sizes.
            final stacked = artifact.isRuntimePreview &&
                constraints.maxWidth <
                    MediaQuery.textScalerOf(context).scale(13) * 22;
            final heading = Row(
              children: [
                ActionMark(
                  glyph: ActionGlyph.artifact,
                  running: artifact.isRuntimePreview && !hideInlineStatus,
                ),
                SizedBox(width: spacing.xs),
                Expanded(
                  child: AppPressFeedback(
                    enabled: onLongPressTitle != null,
                    pressedScale: 1,
                    longPressOnly: true,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onLongPress: onLongPressTitle,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 44),
                        child: Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: Text(
                            artifact.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: context.sectionTitle,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                if (artifact.isRuntimePreview && !stacked) ...[
                  SizedBox(width: spacing.xs),
                  _buildProgress(context, artifact),
                ] else if (!artifact.isRuntimePreview &&
                    (artifact.source?.trim().isNotEmpty ?? false))
                  AnswerActionButton(
                    tooltip: '展开可视化',
                    icon: LucideIcons.maximize2,
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) =>
                            ArtifactDetailPage(projection: artifact),
                      ),
                    ),
                  ),
              ],
            );
            if (!stacked) return heading;
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [heading, _buildProgress(context, artifact)],
            );
          }),
          _StableArtifactPreview(
            key: _artifactPreviewSurfaceKeyFor(
                _buildArtifactPreviewCacheKey(artifact)),
            artifact: artifact,
            lastProgressAt: lastProgressAt ?? artifact.updatedAt,
            loadingAnimationEnabled: !hideInlineStatus,
          ),
        ],
      ),
    );
  }

  Widget _buildProgress(BuildContext context, ArtifactTurnProjection artifact) {
    final spec = context.appThemeSpec;
    return ConstrainedBox(
      key: statusAnchorKey,
      constraints: const BoxConstraints(minHeight: 44),
      child: TickerMode(
        enabled: !hideInlineStatus,
        child: Opacity(
          opacity: hideInlineStatus ? 0 : 1,
          child: Wrap(
            spacing: spec.core.spacing.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            runAlignment: WrapAlignment.center,
            children: [
              Text('生成中', style: context.uiType(13, color: spec.secondaryText)),
              OperationElapsed(startedAt: artifact.createdAt),
            ],
          ),
        ),
      ),
    );
  }

  String _buildArtifactPreviewCacheKey(ArtifactTurnProjection artifact) {
    final trimmedLogicalId = logicalId?.trim();
    if (trimmedLogicalId != null && trimmedLogicalId.isNotEmpty) {
      return trimmedLogicalId;
    }
    final providerCallId = artifact.providerCallId?.trim();
    if (providerCallId != null && providerCallId.isNotEmpty) {
      return 'artifact:$providerCallId';
    }
    return 'artifact:${artifact.turnId}:${artifact.artifactId}';
  }
}

// This branch never mounts a preview or registers a platform-view key.
class _ApplicationCard extends ConsumerWidget {
  const _ApplicationCard(this.application, this.onLongPress,
      {required this.verifyHistory});

  final ArtifactTurnProjection application;
  final VoidCallback? onLongPress;
  final bool verifyHistory;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final owner = application.groupId;
    final historyProvider = verifyHistory && owner != null
        ? applicationLifecycleProvider(owner)
        : null;
    final history = historyProvider == null ? null : ref.watch(historyProvider);
    final checking = history?.isLoading == true;
    final failed = !checking && history?.hasError == true;
    // Pending history may change what can be opened. Keep the last known
    // presentation visible while the action waits for a current result.
    final displayed = history == null
        ? application
        : checking
            ? history.valueOrNull?.entries[application.sourceMessageId] ??
                application
            : history.asData?.value?.entries[application.sourceMessageId];
    final state = displayed?.applicationState;
    final compact = state != ApplicationEntryState.current;
    final target = switch (state) {
      ApplicationEntryState.replaced => displayed?.replacement,
      ApplicationEntryState.current ||
      ApplicationEntryState.earlier =>
        displayed,
      _ => null,
    };
    final status = switch ((failed, state)) {
      (true, _) => '无法检查应用状态 · 重试',
      (_, null) => '应用记录已不可用',
      (_, ApplicationEntryState.current) =>
        displayed!.isApplicationUpdate ? '已更新' : null,
      (_, ApplicationEntryState.earlier) => '较早记录 · 查看最新',
      (_, ApplicationEntryState.replaced) =>
        target == null ? '已被替代' : '已被替代 · 查看新版',
      (_, ApplicationEntryState.unavailable) => '源文件已移除',
    };
    final description = displayed?.description;
    final appMeta = displayed ?? application;
    final icon = appMeta.applicationRuntime.usesThree
        ? LucideIcons.box
        : appMeta.applicationDisplayMode == ApplicationDisplayMode.immersive
            ? LucideIcons.circlePlay
            : LucideIcons.layoutGrid;
    final tags = <String>[
      if (appMeta.applicationRuntime.usesThree) '3D',
      if (appMeta.applicationRuntime.usesReact) 'React',
      if (appMeta.applicationDisplayMode == ApplicationDisplayMode.immersive)
        '沉浸',
    ];
    void open() {
      if (target == null) return;
      if (historyProvider != null && ref.read(historyProvider) != history) {
        return;
      }
      Navigator.of(context).push<void>(
        MaterialPageRoute(builder: (_) => ApplicationPage(projection: target)),
      );
    }

    final onTap = failed
        ? () => ref.invalidate(historyProvider!)
        : checking || target == null
            ? null
            : open;

    return Padding(
      padding: EdgeInsets.only(bottom: gap.sm),
      child: Semantics(
        button: onTap != null,
        hint: checking || target == null ? null : '打开应用',
        value: checking ? '正在检查应用状态' : null,
        liveRegion: checking || failed,
        child: Material(
          color: compact ? Colors.transparent : spec.toolWorkflowSurface,
          borderRadius: BorderRadius.circular(spec.core.radius.md),
          clipBehavior: Clip.antiAlias,
          child: AppPressFeedback(
              pressedScale: 1,
              enabled: onTap != null || onLongPress != null,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(spec.core.radius.md)),
              child: InkWell(
                highlightColor: Colors.transparent,
                onLongPress: onLongPress,
                onTap: onTap,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 44),
                  child: Padding(
                    padding: EdgeInsets.all(compact ? gap.xs : gap.md),
                    child: Row(
                      children: [
                        if (checking)
                          const ActionMark(
                              glyph: ActionGlyph.history,
                              running: true,
                              size: 24)
                        else
                          Icon(icon,
                              size: 24,
                              color: compact
                                  ? spec.secondaryText
                                  : spec.workflowRunning),
                        SizedBox(width: gap.md),
                        Expanded(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(application.title,
                                  maxLines: compact ? 1 : 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: context.uiType(16,
                                      weight: FontWeight.w600)),
                              if (!compact && tags.isNotEmpty) ...[
                                SizedBox(height: gap.xxs),
                                Wrap(
                                  spacing: gap.xs,
                                  runSpacing: gap.xxs,
                                  children: [
                                    for (final tag in tags)
                                      DecoratedBox(
                                        decoration: BoxDecoration(
                                          color: spec.paper
                                              .withValues(alpha: 0.72),
                                          borderRadius: BorderRadius.circular(
                                              spec.core.radius.sm),
                                          border: Border.all(
                                            color: spec.divider,
                                            width: spec.core.stroke.thin,
                                          ),
                                        ),
                                        child: Padding(
                                          padding: EdgeInsets.symmetric(
                                            horizontal: gap.xs,
                                            vertical: 1,
                                          ),
                                          child: Text(
                                            tag,
                                            style: context.uiType(
                                              12,
                                              color: spec.secondaryText,
                                              weight: FontWeight.w500,
                                            ),
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ],
                              if (status != null) ...[
                                SizedBox(height: gap.xxs),
                                Text(status,
                                    style: context.uiType(13,
                                        color: spec.secondaryText)),
                              ],
                              if (!compact &&
                                  description != null &&
                                  description.isNotEmpty) ...[
                                SizedBox(height: gap.xxs),
                                Text(description,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: context.uiType(13,
                                        color: spec.secondaryText)),
                              ],
                            ],
                          ),
                        ),
                        if (target != null) ...[
                          SizedBox(width: gap.xs),
                          Icon(LucideIcons.chevronRight,
                              color: checking
                                  ? Colors.transparent
                                  : spec.secondaryText),
                        ],
                      ],
                    ),
                  ),
                ),
              )),
        ),
      ),
    );
  }
}

// The global key moves the cache with the preview when the tail anchor moves
// to the next message. The title and its callbacks are always current.
class _StableArtifactPreview extends StatefulWidget {
  const _StableArtifactPreview(
      {required super.key,
      required this.artifact,
      required this.lastProgressAt,
      required this.loadingAnimationEnabled});
  final bool loadingAnimationEnabled;
  final DateTime lastProgressAt;
  final ArtifactTurnProjection artifact;

  @override
  State<_StableArtifactPreview> createState() => _StableArtifactPreviewState();
}

class _StableArtifactPreviewState extends State<_StableArtifactPreview> {
  ArtifactPreviewSurface? _surface;
  late final _progress = ValueNotifier(widget.lastProgressAt);
  @override
  void didUpdateWidget(_StableArtifactPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    _progress.value = widget.lastProgressAt;
  }

  @override
  void dispose() {
    _progress.dispose();
    super.dispose();
  }

  // Text and status updates elsewhere in the conversation must not rebuild
  // an unchanged platform view. Theme dependencies remain on the surface.
  @override
  Widget build(BuildContext context) {
    final artifact = widget.artifact;
    final interactive = artifact.type == ArtifactType.html;
    final source = interactive && artifact.isRuntimePreview
        ? RuntimeArtifactPreviewParser.previewMarkup(artifact.source)
        : artifact.source;
    final previous = _surface;
    if (previous != null &&
        previous.artifactId == artifact.artifactId &&
        previous.turnId == artifact.turnId &&
        previous.providerCallId == artifact.providerCallId &&
        previous.sourcePath == artifact.sourcePath &&
        previous.waitForInteractiveContent == interactive &&
        previous.isRuntimePreview == artifact.isRuntimePreview &&
        mapEquals(previous.photoUrls, artifact.photoUrls) &&
        previous.loadingAnimationEnabled == widget.loadingAnimationEnabled &&
        previous.source == source) {
      return previous;
    }
    return _surface = ArtifactPreviewSurface(
      artifactId: artifact.artifactId,
      authoringProgress: _progress,
      loadingAnimationEnabled: widget.loadingAnimationEnabled,
      source: source,
      photoUrls: artifact.photoUrls,
      waitForInteractiveContent: interactive,
      sourcePath: artifact.sourcePath,
      isRuntimePreview: artifact.isRuntimePreview,
      turnId: artifact.turnId,
      providerCallId: artifact.providerCallId,
    );
  }
}
