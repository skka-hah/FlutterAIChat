import 'package:ai_chat/theme/app_typography.dart';
import 'package:ai_chat/theme/document_font_preview_scope.dart';
import 'package:flutter/foundation.dart';

/// Fixed document-font option exposed by the layout debug page.
@immutable
class LayoutDebugFontOption {
  final String id;
  final String label;
  final String note;
  final DocumentFontPreviewConfig previewConfig;

  const LayoutDebugFontOption({
    required this.id,
    required this.label,
    required this.note,
    required this.previewConfig,
  });
}

const List<LayoutDebugFontOption> kLayoutDebugFontOptions =
    <LayoutDebugFontOption>[
  LayoutDebugFontOption(
    id: 'default',
    label: '默认对照',
    note: '沿用当前应用文档链路：Anthropic Sans + Noto Sans CJK SC fallback。',
    previewConfig: DocumentFontPreviewConfig(
      uiFontFamily: AppTypography.uiFontFamily,
      documentFontFamily: AppTypography.uiFontFamily,
      documentFontFallback: AppTypography.documentFontFallback,
    ),
  ),
  LayoutDebugFontOption(
    id: 'aichat-sans-hybrid',
    label: '混编高定 (Host×Manrope)',
    note: 'Host Grotesk 字母搭配 Manrope 雕塑数字与百分号（SIL OFL 1.1）。',
    previewConfig: DocumentFontPreviewConfig(
      uiFontFamily: 'AIChatSansHybrid',
      documentFontFamily: 'AIChatSansHybrid',
      documentFontFallback: AppTypography.documentFontFallback,
    ),
  ),
  LayoutDebugFontOption(
    id: 'aichat-sans-manrope',
    label: '温润雕塑 (Manrope)',
    note: 'Manrope 加权人文弧线与开放字怀，小写 x 高贴合中文（SIL OFL 1.1）。',
    previewConfig: DocumentFontPreviewConfig(
      uiFontFamily: 'AIChatSansManrope',
      documentFontFamily: 'AIChatSansManrope',
      documentFontFallback: AppTypography.documentFontFallback,
    ),
  ),
  LayoutDebugFontOption(
    id: 'aichat-sans-bricolage',
    label: '书卷人文 (Bricolage)',
    note: 'Bricolage 出版编辑气质，与暖纸主题和衬线问候呼应（SIL OFL 1.1）。',
    previewConfig: DocumentFontPreviewConfig(
      uiFontFamily: 'AIChatSansBricolage',
      documentFontFamily: 'AIChatSansBricolage',
      documentFontFallback: AppTypography.documentFontFallback,
    ),
  ),
  LayoutDebugFontOption(
    id: 'noto-sans-cjk',
    label: 'Noto Sans CJK SC',
    note: '直接使用随包内置的开源 Noto Sans CJK SC，便于对比中西文混排节奏。',
    previewConfig: DocumentFontPreviewConfig(
      uiFontFamily: AppTypography.documentPackagedCjkFamily,
      documentFontFamily: AppTypography.documentPackagedCjkFamily,
      documentFontFallback: <String>[
        AppTypography.documentPackagedCjkFamily,
        'Noto Sans SC',
        'PingFang SC',
        'sans-serif',
      ],
    ),
  ),
  LayoutDebugFontOption(
    id: 'system-sans',
    label: '系统无衬线',
    note: '跳过内置字体，仅使用当前设备系统默认无衬线回退链路。',
    previewConfig: DocumentFontPreviewConfig(
      uiFontFamily: 'sans-serif',
      documentFontFamily: 'sans-serif',
      documentFontFallback: <String>[
        'PingFang SC',
        'Noto Sans SC',
        'Hiragino Sans GB',
        'Microsoft YaHei',
        'sans-serif',
      ],
    ),
  ),
];
