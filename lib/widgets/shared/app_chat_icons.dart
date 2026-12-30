import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart' show IconData, Icons;

import '../../models/assistant_display_name.dart';

/// One semantic glyph per chat action. Keep the 44-point target independent
/// of the optical size. Only the production navigation uses native SF Symbols.
enum AppChatIcon {
  menu(CupertinoIcons.line_horizontal_3, '会话列表',
      sfSymbol: 'line.3.horizontal', sfSize: 16),
  newChat(CupertinoIcons.square_pencil, '新建对话',
      sfSymbol: 'square.and.pencil', sfSize: 16),
  assistantSettings(
      CupertinoIcons.slider_horizontal_3, '$defaultAssistantDisplayName的设置',
      sfSymbol: 'slider.horizontal.3', sfSize: 16),
  model(CupertinoIcons.chevron_down, '选择模型',
      size: 12, sfSymbol: 'chevron.down', sfSize: 10),
  settings(CupertinoIcons.gear_alt, '设置'),
  library(CupertinoIcons.square_grid_2x2, '作品与小应用'),
  conversationFiles(CupertinoIcons.folder, '对话文件',
      sfSymbol: 'folder', sfSize: 16),
  latest(CupertinoIcons.arrow_down, '滑动到底部',
      sfSymbol: 'arrow.down', sfSize: 16),
  attach(CupertinoIcons.plus, '添加附件'),
  mic(CupertinoIcons.mic, '开始听写'),
  waveform(CupertinoIcons.waveform, '停止听写'),
  send(CupertinoIcons.arrow_up, '发送消息'),
  // The rounded square remains solid at small sizes, distinct from sending.
  stop(Icons.stop_rounded, '停止生成'),
  pending(CupertinoIcons.question_circle, '待处理', size: 17),
  queued(CupertinoIcons.clock, '已排到下一轮', size: 16),
  promote(CupertinoIcons.arrow_up_to_line, '立即引导', size: 16),
  undo(CupertinoIcons.arrow_uturn_left, '撤回追加', size: 16),
  copy(CupertinoIcons.doc_on_doc, '复制全文'),
  copied(CupertinoIcons.checkmark, '已复制全文'),
  quote(CupertinoIcons.quote_bubble, '引用追问'),
  read(CupertinoIcons.speaker_2, '朗读回答'),
  more(CupertinoIcons.ellipsis, '更多操作'),
  expand(CupertinoIcons.chevron_up, '展开较早消息', size: 16);

  const AppChatIcon(this.icon, this.label,
      {this.size = 18, this.sfSymbol, this.sfSize});

  /// Shared Flutter glyph, including the fallback for native navigation.
  final IconData icon;

  /// Default tooltip and accessible action name. Context can add a count.
  final String label;

  /// Optical icon size in logical pixels.
  final double size;

  /// Native navigation symbol and size in points, when supported.
  final String? sfSymbol;
  final double? sfSize;
}
