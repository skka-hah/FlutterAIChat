import 'package:flutter/widgets.dart' show IconData;
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../models/assistant_display_name.dart';
import 'app_icon.dart';

/// One semantic glyph per chat action. Keep the 44-point target independent
/// of the optical slot. Production iOS 26+ navigation uses native SF Symbols;
/// all Flutter surfaces share unified Lucide 24px / 2px-stroke glyphs.
enum AppChatIcon {
  menu(LucideIcons.menu, '会话列表',
      sfSymbol: 'line.3.horizontal', sfSize: 16),
  newChat(LucideIcons.squarePen, '新建对话',
      sfSymbol: 'square.and.pencil', sfSize: 16),
  assistantSettings(
      LucideIcons.slidersHorizontal, '$defaultAssistantDisplayName的设置',
      sfSymbol: 'slider.horizontal.3', sfSize: 16),
  assistantTasks(LucideIcons.listTodo, '已交办的任务',
      sfSymbol: 'checklist', sfSize: 16),
  model(LucideIcons.chevronDown, '选择模型',
      size: AppIconSize.xs,
      optical: AppIconOptical.narrow,
      sfSymbol: 'chevron.down',
      sfSize: 10),
  settings(LucideIcons.settings, '设置'),
  library(LucideIcons.layoutGrid, '作品与小应用',
      optical: AppIconOptical.compact),
  conversationFiles(LucideIcons.folder, '对话文件',
      sfSymbol: 'folder', sfSize: 16),
  latest(LucideIcons.arrowDown, '滑动到底部',
      sfSymbol: 'arrow.down', sfSize: 16),
  attach(LucideIcons.plus, '添加附件', optical: AppIconOptical.narrow),
  mic(LucideIcons.mic, '开始听写'),
  waveform(LucideIcons.audioLines, '停止听写'),
  send(LucideIcons.arrowUp, '发送消息'),
  stop(LucideIcons.square, '停止生成', optical: AppIconOptical.compact),
  pending(LucideIcons.circleHelp, '待处理', size: AppIconSize.sm),
  queued(LucideIcons.clock, '已排到下一轮', size: AppIconSize.sm),
  promote(LucideIcons.arrowUpToLine, '立即引导', size: AppIconSize.sm),
  undo(LucideIcons.undo2, '撤回追加', size: AppIconSize.sm),
  copy(LucideIcons.copy, '复制全文'),
  copied(LucideIcons.check, '已复制全文', optical: AppIconOptical.narrow),
  quote(LucideIcons.quote, '引用追问'),
  read(LucideIcons.volume2, '朗读回答'),
  more(LucideIcons.ellipsis, '更多操作', optical: AppIconOptical.narrow),
  expand(LucideIcons.chevronUp, '展开较早消息',
      size: AppIconSize.sm, optical: AppIconOptical.narrow);

  const AppChatIcon(
    this.icon,
    this.label, {
    this.size = AppIconSize.md,
    this.optical = AppIconOptical.regular,
    this.sfSymbol,
    this.sfSize,
  });

  /// Shared Flutter glyph, including the fallback for native navigation.
  final IconData icon;

  /// Default tooltip and accessible action name. Context can add a count.
  final String label;

  /// Layout slot size in logical pixels (`AppIconSize`).
  final double size;

  /// Optical scale adjustment within the slot to match neighboring glyphs.
  final AppIconOptical optical;

  /// Native iOS 26+ Liquid Glass navigation symbol and point size.
  final String? sfSymbol;
  final double? sfSize;

  /// Optically calibrated glyph size for direct `Icon` callers.
  double get opticalSize => size * optical.scale;
}
