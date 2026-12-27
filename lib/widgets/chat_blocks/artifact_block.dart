import 'package:ai_chat/models/artifact/artifact_turn_projection.dart';
import 'package:ai_chat/models/artifact/artifact_type.dart';
import 'package:ai_chat/pages/application_page.dart';
import 'package:ai_chat/pages/artifact_detail_page.dart';
import 'package:ai_chat/services/artifact/runtime_artifact_preview_parser.dart';
import 'package:ai_chat/theme/app_control_style.dart';
import 'package:ai_chat/theme/app_theme_context.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/theme/app_typography.dart';
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:ai_chat/widgets/chat_blocks/artifact_preview_surface.dart';
import 'package:ai_chat/widgets/chat_blocks/operation_elapsed.dart';
import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter/material.dart';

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

  /// Opens the surrounding message actions without intercepting the WebView.
  final VoidCallback? onLongPressTitle;

  @override
  Widget build(BuildContext context) {
    final artifact = projection;
    if (artifact == null) {
      return const SizedBox.shrink();
    }

    if (artifact.isApplication) {
      return _ApplicationCard(artifact, onLongPressTitle);
    }

    final spec =
        Theme.of(context).extension<AppThemeSpec>() ?? AppThemeSpec.light();
    final spacing = spec.core.spacing;
    final hasSource = !artifact.isRuntimePreview &&
        (artifact.source?.trim().isNotEmpty ?? false);

    return Padding(
      padding: EdgeInsets.only(bottom: spacing.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              ActionMark(
                glyph: ActionGlyph.artifact,
                running: artifact.isRuntimePreview && !hideInlineStatus,
              ),
              SizedBox(width: spacing.xs),
              Expanded(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onLongPress: onLongPressTitle,
                  child: Text(
                    artifact.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypography.uiStyle(
                      context: context,
                      color: spec.semantic.text.primary,
                      fontSize: 16,
                      height: 1.4,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
              SizedBox(width: spacing.xs),
              if (artifact.isRuntimePreview)
                ConstrainedBox(
                  key: statusAnchorKey,
                  constraints: const BoxConstraints(
                    minHeight: kMinInteractiveDimension,
                  ),
                  child: TickerMode(
                    enabled: !hideInlineStatus,
                    child: Opacity(
                      opacity: hideInlineStatus ? 0 : 1,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            '生成中',
                            style: AppTypography.uiStyle(
                              context: context,
                              color: spec.semantic.text.secondary,
                              fontSize: 13,
                              height: 1.5,
                            ),
                          ),
                          SizedBox(width: spacing.xs),
                          OperationElapsed(startedAt: artifact.createdAt),
                        ],
                      ),
                    ),
                  ),
                )
              else if (hasSource)
                TextButton.icon(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => ArtifactDetailPage(projection: artifact),
                    ),
                  ),
                  style: TextButton.styleFrom(
                    foregroundColor: spec.semantic.text.secondary,
                    overlayColor: spec.semantic.interaction.focus,
                    padding: EdgeInsets.symmetric(horizontal: spacing.xs),
                    textStyle: AppTypography.uiStyle(
                      context: context,
                      color: spec.semantic.text.secondary,
                      fontSize: 14,
                      height: 1.4,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  icon: const Icon(Icons.open_in_full_rounded, size: 16),
                  label: const Text('展开'),
                ),
            ],
          ),
          _StableArtifactPreview(
            key: _artifactPreviewSurfaceKeyFor(
                _buildArtifactPreviewCacheKey(artifact)),
            artifact: artifact,
          ),
        ],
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
class _ApplicationCard extends StatelessWidget {
  const _ApplicationCard(this.application, this.onLongPress);

  final ArtifactTurnProjection application;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final description = application.description;
    return Padding(
      padding: EdgeInsets.only(bottom: gap.sm),
      child: Semantics(
        button: true,
        hint: '打开应用',
        child: Material(
          color: spec.toolWorkflowSurface,
          borderRadius: BorderRadius.circular(spec.core.radius.md),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onLongPress: onLongPress,
            onTap: () => Navigator.of(context).push<void>(
              MaterialPageRoute(
                builder: (_) => ApplicationPage(projection: application),
              ),
            ),
            child: Padding(
              padding: EdgeInsets.all(gap.md),
              child: Row(
                children: [
                  Icon(Icons.widgets_outlined, color: spec.workflowRunning),
                  SizedBox(width: gap.md),
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          application.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: context.uiType(16, weight: FontWeight.w600),
                        ),
                        if (description != null && description.isNotEmpty) ...[
                          SizedBox(height: gap.xxs),
                          Text(
                            description,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style:
                                context.uiType(13, color: spec.secondaryText),
                          ),
                        ],
                      ],
                    ),
                  ),
                  SizedBox(width: gap.xs),
                  Icon(Icons.chevron_right_rounded, color: spec.secondaryText),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// The global key moves the cache with the preview when the tail anchor moves
// to the next message. The title and its callbacks are always current.
class _StableArtifactPreview extends StatefulWidget {
  const _StableArtifactPreview({required super.key, required this.artifact});
  final ArtifactTurnProjection artifact;

  @override
  State<_StableArtifactPreview> createState() => _StableArtifactPreviewState();
}

class _StableArtifactPreviewState extends State<_StableArtifactPreview> {
  ArtifactPreviewSurface? _surface;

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
        previous.source == source) {
      return previous;
    }
    return _surface = ArtifactPreviewSurface(
      artifactId: artifact.artifactId,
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
