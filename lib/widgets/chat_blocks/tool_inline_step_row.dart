import 'package:ai_chat/models/chat/tool_card_presentation_model.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/theme/app_control_style.dart';
import 'package:ai_chat/theme/app_spacing.dart';
import 'package:ai_chat/widgets/tool_renderers/tool_status_badge.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../animations/action_mark.dart';
import '../animations/tool_action_glyph.dart';

/// Compact row used for low-noise context-gathering tool steps and results.
class ToolInlineStepRow extends StatelessWidget {
  final ToolCardPresentationModel model;

  const ToolInlineStepRow({
    super.key,
    required this.model,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).extension<AppThemeSpec>()!;
    final spacing = Theme.of(context).extension<AppSpacing>()!;
    return Padding(
      padding:
          EdgeInsets.symmetric(horizontal: spacing.sm, vertical: spacing.xs),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        ActionMark(
          glyph: toolActionGlyph(model.toolName),
          running: model.isRunning,
        ),
        SizedBox(width: spacing.xs),
        Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(model.title, style: context.uiType(13, weight: FontWeight.w500)),
          if (model.summary.isNotEmpty && model.title != model.summary) ...[
            SizedBox(height: spacing.xxs),
            Text(model.summary,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: context.uiType(13, color: colors.secondaryText)),
          ],
        ])),
        if ((model.statusLabel ?? '').isNotEmpty) ...[
          SizedBox(width: spacing.xs),
          ToolStatusBadge(
              label: model.statusLabel!,
              statusColor: model.statusLabel == '失败'
                  ? colors.semantic.state.error
                  : colors.workflowRunning,
              icon: model.statusLabel == '失败' ? LucideIcons.circleAlert : null,
              isRunning: model.isRunning),
        ],
      ]),
    );
  }
}
