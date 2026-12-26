import 'package:ai_chat/models/artifact/artifact_turn_projection.dart';
import 'package:ai_chat/services/workspace/workspace_display_path.dart';
import 'package:ai_chat/theme/app_theme_context.dart';
import 'package:ai_chat/theme/app_typography.dart';
import 'package:ai_chat/widgets/chat_blocks/artifact_preview_surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Expanded preview with a separate source inspection mode.
class ArtifactDetailPage extends StatefulWidget {
  const ArtifactDetailPage({
    super.key,
    required this.projection,
  });

  /// Final visual selected in the conversation.
  final ArtifactTurnProjection projection;

  @override
  State<ArtifactDetailPage> createState() => _ArtifactDetailPageState();
}

class _ArtifactDetailPageState extends State<ArtifactDetailPage> {
  bool _showSource = false;

  Future<void> _copySource() async {
    final source = widget.projection.source;
    if (source == null || source.trim().isEmpty) return;
    await Clipboard.setData(ClipboardData(text: source));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已复制源码')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final projection = widget.projection;
    final spec = context.appThemeSpec;
    final spacing = spec.core.spacing;
    return Scaffold(
      appBar: AppBar(
        titleSpacing: spacing.xxs,
        title: Text(
          projection.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: AppTypography.uiStyle(
            context: context,
            color: spec.semantic.text.primary,
            fontSize: 17,
            height: 1.4,
            fontWeight: FontWeight.w600,
          ),
        ),
        actions: [
          if (_showSource && (projection.source?.trim().isNotEmpty ?? false))
            IconButton(
              tooltip: '复制源码',
              onPressed: _copySource,
              icon: const Icon(Icons.copy_all_outlined),
            ),
          TextButton.icon(
            onPressed: () => setState(() => _showSource = !_showSource),
            style: TextButton.styleFrom(
              foregroundColor: spec.semantic.text.secondary,
              overlayColor: spec.semantic.interaction.focus,
            ),
            icon: Icon(
              _showSource ? Icons.visibility_outlined : Icons.code_rounded,
              size: 18,
            ),
            label: Text(_showSource ? '预览' : '源码'),
          ),
          SizedBox(width: spacing.xxs),
        ],
      ),
      body: SafeArea(
        minimum: EdgeInsets.all(spacing.md),
        // Keep the live document mounted while the user inspects its source.
        child: IndexedStack(
          sizing: StackFit.expand,
          index: _showSource ? 1 : 0,
          children: [
            ArtifactPreviewSurface(
              artifactId: projection.artifactId,
              source: projection.source,
              sourcePath: projection.sourcePath,
              enableInternalScroll: true,
              isRuntimePreview: projection.isRuntimePreview,
              turnId: projection.turnId,
              providerCallId: projection.providerCallId,
            ),
            if (_showSource) _ArtifactSourceView(projection: projection),
          ],
        ),
      ),
    );
  }
}

class _ArtifactSourceView extends StatelessWidget {
  const _ArtifactSourceView({required this.projection});

  final ArtifactTurnProjection projection;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final spacing = spec.core.spacing;
    final source = projection.source;
    if (source == null || source.trim().isEmpty) {
      return const Center(child: Text('当前没有可展示的 artifact 源码。'));
    }

    return SingleChildScrollView(
      padding: EdgeInsets.all(spacing.xs),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            workspaceDisplayPath(projection.sourcePath),
            style: AppTypography.codeStyle(
              color: spec.semantic.text.secondary,
              fontSize: 13,
              height: 1.5,
            ),
          ),
          SizedBox(height: spacing.lg),
          SelectableText(
            source,
            style: AppTypography.codeStyle(
              color: spec.semantic.text.primary,
              fontSize: 14,
              height: 1.5,
            ),
          ),
        ],
      ),
    );
  }
}
