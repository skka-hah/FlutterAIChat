import 'package:ai_chat/models/artifact/artifact_turn_projection.dart';
import 'package:ai_chat/services/workspace/workspace_display_path.dart';
import 'package:ai_chat/theme/app_theme_context.dart';
import 'package:ai_chat/widgets/chat_blocks/artifact_preview_surface.dart';
import 'package:ai_chat/widgets/shared/app_chat_icons.dart';
import 'package:ai_chat/widgets/shared/app_page_scaffold.dart';
import 'package:ai_chat/widgets/shared/app_toolbar_button.dart';
import 'package:ai_chat/widgets/technical_content_surface.dart';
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
    var message = '已复制源码';
    try {
      await Clipboard.setData(ClipboardData(text: source));
    } on PlatformException {
      message = '复制失败，请选中源码后重试';
    }
    if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final projection = widget.projection;
    final spec = context.appThemeSpec;
    final spacing = spec.core.spacing;
    return AppPageScaffold(
      title: projection.title,
      headerStyle: AppPageHeaderStyle.nested,
      centerTitle: false,
      maxContentWidth: double.infinity,
      bodyPadding: EdgeInsets.fromLTRB(
        spacing.md,
        AppPageScaffold.contentStartPadding(
          context,
          headerStyle: AppPageHeaderStyle.nested,
        ),
        spacing.md,
        spacing.md + MediaQuery.paddingOf(context).bottom,
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_showSource && (projection.source?.trim().isNotEmpty ?? false)) ...[
            AppToolbarButton(
              tooltip: '复制源码',
              onPressed: _copySource,
              icon: AppChatIcon.copy.icon,
            ),
            SizedBox(width: spacing.xs),
          ],
          SourceViewToggle(
            showingSource: _showSource,
            returnLabel: '返回预览',
            onToggle: () => setState(() => _showSource = !_showSource),
          ),
        ],
      ),
      // Keep the live document mounted while the user inspects its source.
      body: IndexedStack(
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
          if (_showSource)
            SourceCodeView(
              source: projection.source ?? '',
              fileLabel: workspaceDisplayPath(projection.sourcePath),
            ),
        ],
      ),
    );
  }
}
