import 'package:flutter/material.dart';

import '../../services/workspace/workspace_display_path.dart';
import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import '../animations/action_mark.dart';
import '../animations/tool_action_glyph.dart';
import '../shared/app_collapsible.dart';

/// A compact file result with an on-demand preview.
class FileToolResultSurface extends StatefulWidget {
  const FileToolResultSurface({
    super.key,
    required this.toolName,
    required this.filePath,
    required this.statusText,
    required this.child,
    this.footer,
  });

  /// The completed operation that produced this file change.
  final String toolName;
  final String filePath;
  final String statusText;
  final Widget child;
  final Widget? footer;

  @override
  State<FileToolResultSurface> createState() => _FileToolResultSurfaceState();
}

class _FileToolResultSurfaceState extends State<FileToolResultSurface> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.appThemeSpec;
    final spacing = colors.core.spacing;
    final corners = BorderRadius.circular(colors.core.radius.md);
    return Material(
      color: colors.toolOutcomeSurface.withValues(alpha: 0.34),
      borderRadius: corners,
      clipBehavior: Clip.antiAlias,
      child: AppCollapsible(
        expanded: _expanded,
        onChanged: (value) => setState(() => _expanded = value),
        tooltip: _expanded ? '收起文件更改' : '展开文件更改',
        header: Row(
          spacing: spacing.xs,
          children: [
            ActionMark(glyph: toolActionGlyph(widget.toolName), running: false),
            Text(widget.statusText,
                style: context.uiType(13,
                    color: colors.secondaryText, weight: FontWeight.w600)),
            Expanded(
                child: Text(workspaceDisplayPath(widget.filePath),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.uiType(13))),
          ],
        ),
        child: Padding(
          padding: EdgeInsets.fromLTRB(spacing.xs, 0, spacing.xs, spacing.xs),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: spacing.xs,
            children: [widget.child, if (widget.footer != null) widget.footer!],
          ),
        ),
      ),
    );
  }
}
