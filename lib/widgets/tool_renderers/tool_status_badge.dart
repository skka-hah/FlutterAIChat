import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../theme/app_control_style.dart';
import '../../theme/app_spacing.dart';
import '../../theme/app_theme_spec.dart';

/// 工具卡片右侧的状态徽标：小型状态 icon + 文字。
///
/// 与传统"彩色药丸"不同的是，这里不会用状态色填充背景；状态信息由
/// icon 形态 + 文字 label 承担，色彩只在 icon / label 上以低权重出现。
///
/// 运行时通过文字色传达状态，动态反馈由当前回合的状态行提供。
/// 完成态（默认）文字使用 `secondaryText` 灰，色彩仅在 icon 上出现。
class ToolStatusBadge extends StatelessWidget {
  const ToolStatusBadge({
    super.key,
    required this.label,
    this.statusColor,
    this.icon,
    this.isRunning = false,
  });

  /// 状态文字 (e.g. "完成"、"执行中"、"失败")。
  final String label;

  /// 与状态语义匹配的 token 色。
  /// - 完成态：仅作用于 icon
  /// - 执行中：同时作用于 icon 和 label
  final Color? statusColor;

  /// 状态 icon。null 时不渲染 icon，仅显示文字。
  final IconData? icon;

  /// 是否处于进行中/未终结状态。true 时启用呼吸动效 + 着色文字。
  final bool isRunning;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).extension<AppThemeSpec>()!;
    final spacing = Theme.of(context).extension<AppSpacing>()!;

    final labelColor =
        isRunning && statusColor != null ? statusColor! : colors.secondaryText;

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (icon != null) ...[
          Icon(icon, size: 14, color: statusColor),
          SizedBox(width: spacing.xxs),
        ],
        Text(label,
            style:
                context.uiType(12, color: labelColor, weight: FontWeight.w500)),
      ],
    );
  }
}

/// 给一个 token 状态色匹配 [ToolStatusBadge] 应该用的 icon。
///
/// success 用勾号，warning/failed 用空心警示号；running / 待确认这类
/// 没有终态语义的状态返回 null（badge 只出文字，由调用方左侧指示器
/// 表达"进行中"）。
IconData? toolStatusIconFor(BuildContext context, Color statusColor) {
  final colors = Theme.of(context).extension<AppThemeSpec>()!;
  if (statusColor == colors.workflowSuccess) {
    return LucideIcons.check;
  }
  if (statusColor == colors.workflowWarning) {
    return LucideIcons.circleAlert;
  }
  return null;
}
