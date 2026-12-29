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
    id: 'harmonyos-sans-sc',
    label: 'HarmonyOS Sans SC',
    note: '更稳、更中性的中文系统感，适合看正文密度和多语言节奏。',
    previewConfig: DocumentFontPreviewConfig(
      uiFontFamily: 'HarmonyOSSansSC',
      documentFontFamily: 'HarmonyOSSansSC',
      documentFontFallback: <String>[
        'HarmonyOSSansSC',
        AppTypography.documentPackagedCjkFamily,
        'Noto Sans SC',
        'PingFang SC',
        'sans-serif',
      ],
    ),
  ),
  LayoutDebugFontOption(
    id: 'misans',
    label: 'MiSans',
    note: '更现代、克制，适合看正文密度和中文 UI 的整体平衡。',
    previewConfig: DocumentFontPreviewConfig(
      uiFontFamily: 'MiSans',
      documentFontFamily: 'MiSans',
      documentFontFallback: <String>[
        'MiSans',
        AppTypography.documentPackagedCjkFamily,
        'Noto Sans SC',
        'PingFang SC',
        'sans-serif',
      ],
    ),
  ),
  LayoutDebugFontOption(
    id: 'oppo-sans',
    label: 'OPPO Sans',
    note: '设计感更强一点，适合看标题和正文是否会显得过于“品牌化”。',
    previewConfig: DocumentFontPreviewConfig(
      uiFontFamily: 'OPPOSans',
      documentFontFamily: 'OPPOSans',
      documentFontFallback: <String>[
        'OPPOSans',
        AppTypography.documentPackagedCjkFamily,
        'Noto Sans SC',
        'PingFang SC',
        'sans-serif',
      ],
    ),
  ),
  LayoutDebugFontOption(
    id: 'alibaba-puhuiti',
    label: '阿里巴巴普惠体',
    note: '更偏产品化和业务感，适合看信息层级会不会显得更“实用派”。',
    previewConfig: DocumentFontPreviewConfig(
      uiFontFamily: 'AlibabaPuHuiTi',
      documentFontFamily: 'AlibabaPuHuiTi',
      documentFontFallback: <String>[
        'AlibabaPuHuiTi',
        AppTypography.documentPackagedCjkFamily,
        'Noto Sans SC',
        'PingFang SC',
        'sans-serif',
      ],
    ),
  ),
];
