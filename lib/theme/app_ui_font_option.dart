import 'package:flutter/foundation.dart';

import 'app_typography.dart';

/// User-selectable Latin/UI font family option persisted across sessions.
@immutable
class AppUiFontOption {
  const AppUiFontOption({
    required this.id,
    required this.label,
    required this.description,
    required this.fontFamily,
  });

  final String id;
  final String label;
  final String description;
  final String fontFamily;

  static const String defaultId = 'anthropic-sans';

  /// Ordered options exposed in Appearance settings.
  static const List<AppUiFontOption> builtInOptions = <AppUiFontOption>[
    AppUiFontOption(
      id: defaultId,
      label: '默认',
      description: '当前内置默认西文字体（Anthropic Sans）',
      fontFamily: AppTypography.uiFontFamily,
    ),
    AppUiFontOption(
      id: 'aichat-sans-hybrid',
      label: '混编高定',
      description: 'Host Grotesk 字母搭配 Manrope 雕塑感数字与百分号',
      fontFamily: 'AIChatSansHybrid',
    ),
    AppUiFontOption(
      id: 'aichat-sans-manrope',
      label: '温润雕塑',
      description: 'Manrope 加权人文弧线与开放字怀，贴合中文阅读比例',
      fontFamily: 'AIChatSansManrope',
    ),
    AppUiFontOption(
      id: 'aichat-sans-bricolage',
      label: '书卷人文',
      description: 'Bricolage 出版编辑气质，与暖纸主题和衬线问候呼应',
      fontFamily: 'AIChatSansBricolage',
    ),
  ];

  static AppUiFontOption get defaultOption => builtInOptions.first;

  static AppUiFontOption? resolveById(String id) {
    final normalized = id.trim();
    if (normalized.isEmpty) {
      return null;
    }
    for (final option in builtInOptions) {
      if (option.id == normalized) {
        return option;
      }
    }
    return null;
  }

  static AppUiFontOption resolveByFontFamily(String fontFamily) {
    for (final option in builtInOptions) {
      if (option.fontFamily == fontFamily) {
        return option;
      }
    }
    return defaultOption;
  }
}
