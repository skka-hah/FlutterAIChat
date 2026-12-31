import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../models/chat/tool_phase_visibility.dart';
import '../../models/chat/tool_presentation_event.dart';
import '../../models/chat/tool_workflow_step.dart';
import '../../models/chat_message.dart';
import '../../models/tool/tool_result.dart';
import '../../services/tool_ui_renderer_registry.dart';
import '../../theme/app_spacing.dart';
import '../../theme/app_theme_context.dart';
import '../../theme/app_control_style.dart';
import '../animations/action_mark.dart';
import '../chat_message_image_attachments.dart';
import 'research_tool_card_shell.dart';
import '../shared/app_press_feedback.dart';

class GenerateImageToolWorkflowCard extends StatelessWidget {
  const GenerateImageToolWorkflowCard({
    super.key,
    required this.steps,
    required this.isExpanded,
    this.onTap,
  });

  final List<ToolWorkflowStep> steps;
  final bool isExpanded;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final step = steps.isEmpty ? null : steps.last;
    final details = step?.details ?? const <String, dynamic>{};
    final running = step?.status == ToolWorkflowStepStatus.running;
    final parameters = GenerateImageParameterDetails(
      data: details,
      emptyPromptFallback: '未提供 prompt',
    );
    if (running) {
      final spec = context.appThemeSpec;
      final gap = spec.core.spacing;
      return Padding(
        padding: EdgeInsets.symmetric(horizontal: gap.sm),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _GenerationCanvas(
              size: _readString(details['size']),
              onTap: onTap,
              expanded: isExpanded),
          AnimatedSize(
            alignment: Alignment.topLeft,
            duration: context.motionDuration(spec.core.motion.standard),
            curve: spec.core.motion.easeOut,
            child: isExpanded
                ? Padding(
                    padding: EdgeInsets.only(top: gap.sm), child: parameters)
                : const SizedBox.shrink(),
          ),
        ]),
      );
    }
    return ResearchToolCardShell(
      toolName: step?.toolName ?? 'generate_image',
      actionLabel: '生成图片',
      primaryText: '生成图片',
      statusLabel: workflowStatusLabel(step),
      statusColor: workflowStatusColor(context, step),
      expanded: isExpanded,
      onTap: onTap,
      expandedChild: parameters,
    );
  }
}

class GenerateImageToolResultCard extends StatefulWidget {
  const GenerateImageToolResultCard({
    super.key,
    required this.result,
  });

  final ToolResult result;

  @override
  State<GenerateImageToolResultCard> createState() =>
      _GenerateImageToolResultCardState();
}

class _GenerateImageToolResultCardState
    extends State<GenerateImageToolResultCard> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final data = widget.result.data;
    final success = widget.result.status == ToolExecutionStatus.success;
    final count = _generatedImageCount(data);
    return ResearchToolCardShell(
      toolName: widget.result.toolName,
      actionLabel: '',
      primaryText: success
          ? (count != null && count > 1 ? '已生成 $count 张图片' : '已生成图片')
          : '生成图片失败',
      statusLabel: widget.result.statusLabel,
      statusColor: resultStatusColor(context, widget.result),
      compactSuccess: success,
      expanded: _expanded,
      onTap: () {
        setState(() {
          _expanded = !_expanded;
        });
      },
      body: success
          ? null
          : Text(widget.result.summary,
              style: context.uiType(14,
                  color: context.appThemeSpec.secondaryText)),
      expandedChild: GenerateImageParameterDetails(
        data: data,
        emptyPromptFallback: '未记录 prompt',
      ),
    );
  }
}

// Keep the requested shape in the reading column while the provider works.
class _GenerationCanvas extends StatelessWidget {
  const _GenerationCanvas(
      {required this.size,
      required this.expanded,
      this.onTap,
      this.loading = false});
  final bool loading;
  final bool expanded;
  final VoidCallback? onTap;
  final String size;
  @override
  Widget build(BuildContext context) {
    final dims = size.toLowerCase().split('x');
    final w = double.tryParse(dims.first) ?? 0;
    final h = double.tryParse(dims.last) ?? 0;
    final ratio = w > 0 && h > 0 ? (w / h).clamp(.65, 2.4) : 1.0;
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final motion = spec.core.motion;
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: (MediaQuery.sizeOf(context).height * .72).clamp(300.0, 520.0),
        maxHeight: 620,
      ),
      child: AspectRatio(
        key: ValueKey(
            loading ? 'image-decoding-canvas' : 'image-generation-canvas'),
        aspectRatio: ratio,
        child: Semantics(
          button: onTap != null,
          expanded: expanded,
          liveRegion: !loading,
          child: Material(
            color: spec.userBubbleSurface,
            borderRadius: BorderRadius.circular(spec.core.radius.lg),
            clipBehavior: Clip.antiAlias,
            child: AppPressFeedback(
                pressedScale: 1,
                enabled: onTap != null,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(spec.core.radius.lg)),
                child: InkWell(
                  highlightColor: Colors.transparent,
                  onTap: onTap,
                  child: Stack(alignment: Alignment.center, children: [
                    Positioned.fill(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: RadialGradient(
                            colors: [
                              spec.workflowRunning.withValues(alpha: .12),
                              spec.paper.withValues(alpha: .12),
                            ],
                          ),
                        ),
                        child: Center(
                          child: Padding(
                            padding: EdgeInsets.only(bottom: gap.xl),
                            child: ActionMark(
                              glyph: loading
                                  ? ActionGlyph.imageSearch
                                  : ActionGlyph.imageGeneration,
                              running: true,
                              size: 40,
                            ),
                          ),
                        ),
                      ),
                    ),
                    Padding(
                      padding: EdgeInsets.only(top: gap.xl * 2),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        Flexible(
                            child: Text(loading ? '正在载入' : '正在绘制',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: context.uiType(13,
                                    color: spec.secondaryText))),
                        if (onTap != null)
                          AnimatedRotation(
                            turns: expanded ? .5 : 0,
                            duration: context.motionDuration(motion.quick),
                            curve: motion.easeOut,
                            child: Icon(LucideIcons.chevronDown,
                                size: 16, color: spec.secondaryText),
                          ),
                      ]),
                    ),
                  ]),
                )),
          ),
        ),
      ),
    );
  }
}

class GenerateImageParameterDetails extends StatelessWidget {
  const GenerateImageParameterDetails({
    super.key,
    required this.data,
    required this.emptyPromptFallback,
  });

  final Map<String, dynamic> data;
  final String emptyPromptFallback;

  @override
  Widget build(BuildContext context) {
    final sections = _buildParameterEntries(data);
    final spacing = Theme.of(context).extension<AppSpacing>()!;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _ParameterSection(
          title: 'Prompt',
          child: Text(
            _readString(data['prompt']).isEmpty
                ? emptyPromptFallback
                : _readString(data['prompt']),
            style: context.uiType(14),
          ),
        ),
        if (sections.isNotEmpty) ...[
          SizedBox(height: spacing.sm),
          _ParameterSection(
            title: '输入参数',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: sections
                  .map(
                    (entry) => Padding(
                      padding: EdgeInsets.only(bottom: spacing.xs),
                      child: _ParameterLine(
                        label: entry.label,
                        value: entry.value,
                      ),
                    ),
                  )
                  .toList(growable: false),
            ),
          ),
        ],
      ],
    );
  }
}

class GenerateImageToolUiRenderer extends ToolUiRenderer
    implements ToolDeliveryRenderer {
  const GenerateImageToolUiRenderer();

  @override
  Widget? buildResult(
    BuildContext context, {
    required ToolResult result,
    required ChatMessage? sourceMessage,
  }) {
    final photos = sourceMessage?.attachments;
    if (result.status == ToolExecutionStatus.success &&
        photos != null &&
        photos.isNotEmpty) {
      return ChatMessageImageAttachments(
        alignment: Alignment.centerLeft,
        attachments: photos,
        loadingPlaceholder: _GenerationCanvas(
            size: _readString(result.data['size']),
            expanded: false,
            loading: true),
        generationDetails: GenerateImageParameterDetails(
          data: result.data,
          emptyPromptFallback: '未记录 prompt',
        ),
      );
    }
    return GenerateImageToolResultCard(result: result);
  }

  @override
  Widget? buildWorkflowStep(
    BuildContext context, {
    required List<ToolWorkflowStep> steps,
    required ChatMessage? sourceMessage,
    required bool isExpanded,
    required VoidCallback? onTap,
  }) {
    return GenerateImageToolWorkflowCard(
      steps: steps,
      isExpanded: isExpanded,
      onTap: onTap,
    );
  }

  @override
  bool supportsResult(String toolName) => toolName.trim() == 'generate_image';

  @override
  bool supportsWorkflowStep(String toolName) =>
      toolName.trim() == 'generate_image';

  @override
  ToolPhaseVisibility visibilityForPhase(
    String toolName,
    ToolPresentationEventPhase phase,
  ) {
    if (toolName.trim() == 'generate_image' &&
        phase == ToolPresentationEventPhase.proposed) {
      return ToolPhaseVisibility.hidden;
    }
    return ToolPhaseVisibility.visible;
  }
}

class _ParameterSection extends StatelessWidget {
  const _ParameterSection({
    required this.title,
    required this.child,
  });

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final spacing = Theme.of(context).extension<AppSpacing>()!;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: context.uiType(13, weight: FontWeight.w600),
        ),
        SizedBox(height: spacing.xs),
        child,
      ],
    );
  }
}

class _ParameterLine extends StatelessWidget {
  const _ParameterLine({
    required this.label,
    required this.value,
  });

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Text.rich(
      TextSpan(
        style: context.uiType(13, color: context.appThemeSpec.secondaryText),
        children: [
          TextSpan(
            text: '$label：',
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          TextSpan(text: value),
        ],
      ),
    );
  }
}

class _ParameterEntry {
  const _ParameterEntry({
    required this.label,
    required this.value,
  });

  final String label;
  final String value;
}

List<_ParameterEntry> _buildParameterEntries(Map<String, dynamic> data) {
  final entries = <_ParameterEntry>[];
  void add(String label, Object? value) {
    final text = _normalizeParameterValue(value);
    if (text == null) {
      return;
    }
    entries.add(_ParameterEntry(label: label, value: text));
  }

  add('Model', _buildModelLine(data));
  add('Size', data['size']);
  add('Quality', data['quality']);
  add('Background', data['background']);
  add('Output Format', data['outputFormat'] ?? data['output_format']);
  add('Count', data['count'] ?? data['n'] ?? _generatedImageCount(data));
  add('Style', data['style']);
  add('Moderation', data['moderation']);

  final seenKeys = <String>{
    'prompt',
    'model',
    'provider',
    'size',
    'quality',
    'background',
    'outputFormat',
    'output_format',
    'count',
    'n',
    'style',
    'moderation',
    'generatedImages',
  };
  for (final entry in data.entries) {
    if (seenKeys.contains(entry.key)) {
      continue;
    }
    final text = _normalizeParameterValue(entry.value);
    if (text == null) {
      continue;
    }
    entries.add(
      _ParameterEntry(
        label: _humanizeKey(entry.key),
        value: text,
      ),
    );
  }
  return entries;
}

int? _generatedImageCount(Map<String, dynamic> data) {
  final images = _normalizeGeneratedImages(data['generatedImages']);
  return images.isEmpty ? null : images.length;
}

List<Map<String, dynamic>> _normalizeGeneratedImages(Object? value) {
  if (value is! List) {
    return const [];
  }
  return value.whereType<Map>().map(Map<String, dynamic>.from).toList();
}

String _buildModelLine(Map<String, dynamic> data) {
  final model = _readString(data['model']);
  final provider = _readString(data['provider']);
  if (model.isEmpty) {
    return provider.isEmpty ? '' : provider;
  }
  if (provider.isEmpty) {
    return model;
  }
  return '$model ($provider)';
}

String _readString(Object? value) {
  if (value is! String) {
    return '';
  }
  return value.trim();
}

String? _normalizeParameterValue(Object? value) {
  if (value == null) {
    return null;
  }
  if (value is String) {
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }
  if (value is num || value is bool) {
    return '$value';
  }
  return null;
}

String _humanizeKey(String key) {
  final normalized = key.replaceAll('_', ' ');
  if (normalized.isEmpty) {
    return key;
  }
  return normalized
      .split(' ')
      .where((part) => part.isNotEmpty)
      .map((part) => '${part[0].toUpperCase()}${part.substring(1)}')
      .join(' ');
}
