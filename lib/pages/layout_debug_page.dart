import 'package:ai_chat/debug/layout_debug_cases.dart';
import 'package:ai_chat/models/debug/layout_debug_font_option.dart';
import 'package:ai_chat/theme/app_control_style.dart';
import 'package:ai_chat/theme/app_theme_context.dart';
import 'package:ai_chat/theme/document_font_preview_scope.dart';
import 'package:ai_chat/widgets/chat_blocks/assistant_doc_block.dart';
import 'package:ai_chat/widgets/debug/debug_picker.dart';
import 'package:ai_chat/widgets/shared/app_choice_tile.dart';
import 'package:flutter/material.dart';

/// Stable page for debugging document-style assistant layout cases.
class LayoutDebugPage extends StatefulWidget {
  const LayoutDebugPage({super.key});

  @override
  State<LayoutDebugPage> createState() => _LayoutDebugPageState();
}

class _LayoutDebugPageState extends State<LayoutDebugPage> {
  var _selectedCase = kLayoutDebugCases.first;
  var _selectedFont = kLayoutDebugFontOptions.first;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final fontPicker = DebugPicker(
      key: const ValueKey('layout-debug-font-picker'),
      label: '预览字体',
      value: _selectedFont,
      options: {for (final font in kLayoutDebugFontOptions) font: font.label},
      onChanged: (value) => setState(() => _selectedFont = value),
    );
    return Scaffold(
      appBar: AppBar(title: const Text('文档排版调试')),
      body: SafeArea(
        top: false,
        child: LayoutBuilder(builder: (context, constraints) {
          if (constraints.maxWidth >= 920) {
            return Row(children: [
              SizedBox(
                width: 280,
                child: ListView(
                  primary: false,
                  padding: EdgeInsets.all(gap.lg),
                  children: [
                    Text('预览字体', style: context.sectionTitle),
                    SizedBox(height: gap.xs),
                    fontPicker,
                    SizedBox(height: gap.xs),
                    Text(_selectedFont.note, style: context.captionStyle),
                    SizedBox(height: gap.lg),
                    Text('固定案例', style: context.sectionTitle),
                    for (final item in kLayoutDebugCases) ...[
                      SizedBox(height: gap.xs),
                      AppChoiceTile(
                        title: item.title,
                        detail: item.description,
                        selected: item == _selectedCase,
                        onSelect: () => setState(() => _selectedCase = item),
                      ),
                    ]
                  ],
                ),
              ),
              VerticalDivider(width: 1, thickness: 1, color: spec.divider),
              Expanded(child: _buildPreview(wide: true)),
            ]);
          }
          final casePicker = DebugPicker(
            key: const ValueKey('layout-debug-case-picker'),
            label: '固定案例',
            value: _selectedCase,
            options: {for (final item in kLayoutDebugCases) item: item.title},
            onChanged: (value) => setState(() => _selectedCase = value),
          );
          final stackPickers = constraints.maxWidth <
              MediaQuery.textScalerOf(context).scale(240);
          return Column(children: [
            Padding(
              padding:
                  EdgeInsets.symmetric(horizontal: gap.lg, vertical: gap.xs),
              child: stackPickers
                  ? Column(children: [
                      casePicker,
                      SizedBox(height: gap.xs),
                      fontPicker,
                    ])
                  : Row(children: [
                      Expanded(child: casePicker),
                      SizedBox(width: gap.xs),
                      Expanded(child: fontPicker),
                    ]),
            ),
            Expanded(child: _buildPreview(wide: false)),
          ]);
        }),
      ),
    );
  }

  Widget _buildPreview({required bool wide}) {
    final gap = context.appThemeSpec.core.spacing;
    return SingleChildScrollView(
      // A new document starts at the top. Changing fonts preserves the offset.
      key: ValueKey(_selectedCase.id),
      padding: EdgeInsets.all(gap.lg),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 840),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (!wide) ...[
                Text(_selectedCase.description, style: context.captionStyle),
                SizedBox(height: gap.xxs),
                Text(_selectedFont.note, style: context.captionStyle),
                SizedBox(height: gap.lg),
              ],
              DocumentFontPreviewScope(
                config: _selectedFont.previewConfig,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final entry
                        in _selectedCase.blocks.asMap().entries) ...[
                      AssistantDocBlock(
                        text: entry.value.markdownText,
                        label: entry.value.label,
                        reasoningText: entry.value.reasoningText,
                        markdownCacheKey: entry.value.markdownCacheKey ??
                            '${_selectedCase.id}:doc:${entry.key}',
                      ),
                      SizedBox(height: gap.lg),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
