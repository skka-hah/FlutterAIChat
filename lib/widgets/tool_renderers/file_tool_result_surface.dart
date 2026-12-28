import 'package:flutter/material.dart';

import '../../services/workspace/workspace_display_path.dart';
import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import '../animations/action_mark.dart';
import '../animations/tool_action_glyph.dart';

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
    final motion = colors.core.motion;
    final duration = context.motionDuration(motion.quick);
    return Material(
      color: colors.toolOutcomeSurface.withValues(alpha: 0.34),
      borderRadius: corners,
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            expanded: _expanded,
            button: true,
            child: Tooltip(
              message: _expanded ? '收起文件更改' : '展开文件更改',
              child: InkWell(
                onTap: () => setState(() => _expanded = !_expanded),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 44),
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: spacing.sm,
                      vertical: spacing.xs,
                    ),
                    child: Row(
                      children: [
                        ActionMark(
                          glyph: toolActionGlyph(widget.toolName),
                          running: false,
                        ),
                        SizedBox(width: spacing.xs),
                        Text(
                          widget.statusText,
                          style: context.uiType(
                            13,
                            color: colors.secondaryText,
                            weight: FontWeight.w600,
                          ),
                        ),
                        SizedBox(width: spacing.xs),
                        Expanded(
                          child: Text(
                            workspaceDisplayPath(widget.filePath),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: context.uiType(13),
                          ),
                        ),
                        SizedBox(width: spacing.xxs),
                        AnimatedRotation(
                          turns: _expanded ? .5 : 0,
                          duration: duration,
                          curve: motion.easeOut,
                          child: Icon(
                            Icons.expand_more_rounded,
                            size: 18,
                            color: colors.secondaryText,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          AnimatedSize(
            duration: duration,
            curve: motion.easeOut,
            alignment: Alignment.topLeft,
            child: _expanded
                ? Padding(
                    padding: EdgeInsets.fromLTRB(
                      spacing.xs,
                      0,
                      spacing.xs,
                      spacing.xs,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        widget.child,
                        if (widget.footer != null) ...[
                          SizedBox(height: spacing.xs),
                          widget.footer!,
                        ],
                      ],
                    ),
                  )
                : const SizedBox.shrink(),
          ),
        ],
      ),
    );
  }
}
