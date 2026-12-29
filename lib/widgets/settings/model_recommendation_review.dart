import 'package:flutter/material.dart';

import '../../models/llm/llm_provider_model.dart';
import '../../services/model_recommendation_service.dart';
import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import 'settings_activity.dart';

/// Reviews catalog additions inside the recommendation sheet before applying.
class ModelRecommendationReview extends StatelessWidget {
  const ModelRecommendationReview({
    super.key,
    required this.models,
    required this.report,
    required this.onBack,
    required this.onConfirm,
    required this.isSaving,
    this.error,
  });

  /// Newly selected model records from the provider catalog.
  final List<LlmProviderModel> models;

  /// Carries the analyst's observations for the same catalog revision.
  final ModelRecommendationReport report;

  /// Returns to the catalog without changing the selection.
  final VoidCallback? onBack;

  /// Applies the previewed additions after explicit confirmation.
  final VoidCallback? onConfirm;

  /// Locks the review actions while settings are being written.
  final bool isSaving;

  /// Feedback supplied by the sheet when applying the preview fails.
  final String? error;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final observationsByModel = _webObservations(report);
    return Column(
      children: [
        Expanded(
          child: ListView.builder(
            padding: EdgeInsets.all(gap.lg),
            itemCount: models.length + 1,
            itemBuilder: (context, index) {
              if (index == 0) {
                return Padding(
                  padding: EdgeInsets.only(bottom: gap.md),
                  child: Semantics(
                    header: true,
                    child: Text(
                      '将新增 ${models.length} 个模型',
                      style: context.uiType(15, weight: FontWeight.w600),
                    ),
                  ),
                );
              }
              final model = models[index - 1];
              return _ModelReviewEntry(
                key: ValueKey(model.id),
                model: model,
                observations: observationsByModel[model.id] ?? const [],
                separated: index > 1,
              );
            },
          ),
        ),
        const Divider(height: 1),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: gap.lg, vertical: gap.sm),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: gap.xs,
            children: [
              if (error case final message?)
                Semantics(
                  liveRegion: true,
                  child: Text(message,
                      style: context.captionStyle
                          .copyWith(color: spec.semantic.state.error)),
                ),
              OverflowBar(
                alignment: MainAxisAlignment.spaceBetween,
                overflowAlignment: OverflowBarAlignment.end,
                spacing: gap.sm,
                overflowSpacing: gap.xs,
                children: [
                  OutlinedButton(
                    onPressed: isSaving ? null : onBack,
                    child: const Text('返回选择'),
                  ),
                  FilledButton(
                    onPressed: isSaving || models.isEmpty ? null : onConfirm,
                    child: isSaving
                        ? const SettingsActivity(label: '正在更新')
                        : const Text('确认更新'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _ModelReviewEntry extends StatelessWidget {
  const _ModelReviewEntry({
    super.key,
    required this.model,
    required this.observations,
    required this.separated,
  });

  final LlmProviderModel model;
  final List<String> observations;
  final bool separated;

  @override
  Widget build(BuildContext context) {
    final gap = context.appThemeSpec.core.spacing;
    final catalog = _catalogFields(model);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: gap.xs,
      children: [
        if (separated) Divider(height: gap.lg),
        Semantics(
          header: true,
          child: Text(model.displayName,
              style: context.uiType(15, weight: FontWeight.w600)),
        ),
        if (model.displayName != model.id)
          Text(model.id, style: context.captionStyle),
        if (catalog.isEmpty)
          Text('目录未提供参数', style: context.captionStyle)
        else ...[
          Text('将保存的目录参数', style: context.uiType(13, weight: FontWeight.w500)),
          for (final (field, value) in catalog)
            Text('${_fieldLabel(field)} · ${_fieldValue(field, value)}',
                style: context.captionStyle),
        ],
        if (observations.isNotEmpty) ...[
          SizedBox(height: gap.xxs),
          Text('AI 网页观察 · 待核实',
              style: context.uiType(13, weight: FontWeight.w500)),
          for (final observation in observations)
            Text(observation, style: context.captionStyle),
        ],
      ],
    );
  }
}

// Read the same catalog metadata that follows the model into the settings draft.
List<(String, Object?)> _catalogFields(LlmProviderModel model) {
  final catalog = model.discoveredMetadata;
  return [
    if (catalog?.contextWindowTotal case final value?)
      ('contextWindowTotal', value),
    if (catalog?.maxInputTokens case final value?) ('maxInputTokens', value),
    if (catalog?.maxOutputTokens case final value?) ('maxOutputTokens', value),
    for (final entry in (catalog?.features?.toJson() ?? const {}).entries)
      if (entry.key != 'image') (entry.key, entry.value),
    for (final entry
        in (catalog?.features?.image?.toJson() ?? const {}).entries)
      ('image.${entry.key}', entry.value),
  ];
}

Map<String, List<String>> _webObservations(ModelRecommendationReport report) {
  final results = <String, List<String>>{};
  final raw = report.toJson()['observations'];
  if (raw is! List) return results;
  for (final entry in raw) {
    if (entry
        case {
          'modelId': final String modelId,
          'field': final String field,
          'value': final bool value,
          'source': 'modelInterpretation',
        }) {
      (results[modelId] ??= []).add([
        _fieldLabel(field),
        _fieldValue(field, value),
        if (entry['conflictsWithCatalog'] == true) '与目录声明冲突',
        if (entry['conflictingSources'] == true) '网页资料存在冲突',
      ].join(' · '));
    }
  }
  return results;
}

const _tokenLabels = {
  'contextWindowTotal': '总上下文上限',
  'maxInputTokens': '输入上限',
  'maxOutputTokens': '输出上限',
};

const _capabilityLabels = {
  'inputModalities': '输入模态',
  'outputModalities': '输出模态',
  'tools': '工具调用',
  'parallelTools': '并行工具调用',
  'structuredOutput': '结构化输出',
  'streaming': '流式输出',
  'reasoningLevels': '推理档位',
  'canDisableThinking': '关闭推理',
  'chatThinkingToggle': '思考开关',
  'adaptiveThinking': '自适应思考',
  'temperature': 'Temperature 参数',
  'topP': 'Top P 参数',
  'image.generation': '生图',
  'image.editing': '图像编辑',
  'image.referenceImages': '参考图数量',
  'image.sizes': '图像尺寸',
  'image.flexibleSizes': '灵活尺寸',
  'image.qualities': '图像质量',
  'image.formats': '图像格式',
  'image.backgrounds': '图像背景',
};

String _modalityLabel(Object? value) => switch (value) {
      'text' => '文本',
      'image' => '图片',
      'audio' => '音频',
      'video' => '视频',
      'document' => '文档',
      _ => value.toString(),
    };

String _fieldLabel(String field) {
  final parts = field.split('.');
  if (parts.length == 2) {
    if (parts.first == 'inputModalities') {
      return '${_modalityLabel(parts.last)}输入';
    }
    if (parts.first == 'outputModalities') {
      return '${_modalityLabel(parts.last)}输出';
    }
  }
  return _tokenLabels[field] ?? _capabilityLabels[field] ?? field;
}

String _fieldValue(String field, Object? value) => switch (value) {
      final bool supported => supported ? '支持' : '不支持',
      final int tokens when _tokenLabels.containsKey(field) => '$tokens tokens',
      final List values when values.isEmpty => '无',
      final List values
          when field == 'inputModalities' || field == 'outputModalities' =>
        values.map(_modalityLabel).join('、'),
      final List values => values.join('、'),
      _ => value.toString(),
    };
