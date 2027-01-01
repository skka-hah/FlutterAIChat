import 'package:ai_chat/theme/app_control_style.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/theme/app_spacing.dart';
import 'package:ai_chat/theme/app_typography.dart';
import 'package:flutter/material.dart';

import 'animations/welcome_art.dart';
import 'assistant_avatar.dart';
import 'shared/app_press_feedback.dart';
import 'shared/app_surface.dart';

// Editable sentence starters. No model, tool or backend is selected here.
const _starters = [
  (label: '解释', prompt: '用一个生活中的例子帮我理解'),
  (label: '润色', prompt: '帮我把这段话改得更自然，保留原意。\n'),
  (label: '比较', prompt: '帮我比较以下选项的优缺点。\n'),
  (label: '计划', prompt: '帮我制定一个分步计划，我的目标是'),
];
const _assistantStarters = [
  (label: '交办任务', prompt: '帮我安排一项任务：'),
  (label: '深度调研', prompt: '帮我交办一个深度调研任务，整理关键结论与来源：'),
  (label: '今日日程', prompt: '帮我梳理今天的日程安排和待办优先级：'),
  (label: '调整性格', prompt: '我想调整你的交流风格，希望你以后'),
];

/// Calm empty state shown before the conversation begins.
class ChatEmptyState extends StatefulWidget {
  /// Insets occupied by floating controls above and below the reading area.
  final EdgeInsets insets;

  /// Inserts a starter into an empty draft. Null hides the whole welcome group.
  final ValueChanged<String>? onSuggestionSelected;

  /// The display name when this conversation belongs to the assistant.
  final String? assistantName;

  /// Whether a local model must be configured before chatting.
  final bool showModelSetupCallout;

  /// Opens the existing model configuration screen.
  final VoidCallback? onConfigureModel;

  const ChatEmptyState({
    super.key,
    this.insets = EdgeInsets.zero,
    this.onSuggestionSelected,
    this.assistantName,
    this.showModelSetupCallout = false,
    this.onConfigureModel,
  });

  @override
  State<ChatEmptyState> createState() => _ChatEmptyStateState();
}

class _ChatEmptyStateState extends State<ChatEmptyState>
    with SingleTickerProviderStateMixin {
  static const _assistantAvatarSize = 152.0;

  // Capture local time once. Typing, rebuilding or passing noon should not
  // replace a scene while the user is thinking about the first message.
  final _scene = WelcomeScene.at(DateTime.now());
  bool _skipEntrance = false;
  bool get _visible => widget.onSuggestionSelected != null;
  late final AnimationController _opacity;

  @override
  void initState() {
    super.initState();
    _opacity = AnimationController(vsync: this, value: _visible ? 1 : 0)
      ..addStatusListener((status) {
        if (status == AnimationStatus.dismissed) setState(() {});
      });
  }

  @override
  void dispose() {
    _opacity.dispose();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _skipEntrance = true;
      _opacity.value = _visible ? 1 : 0;
    }
  }

  @override
  void didUpdateWidget(ChatEmptyState oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.showModelSetupCallout || oldWidget.showModelSetupCallout) {
      _skipEntrance = true;
      _opacity.value = _visible ? 1 : 0;
      return;
    }
    if (_visible == (oldWidget.onSuggestionSelected != null)) return;
    // Reverse from the current opacity if the draft changes mid-fade.
    final motion = Theme.of(context).extension<AppThemeSpec>()!.core.motion;
    if (_visible) {
      _skipEntrance = true;
      _opacity.duration = context.motionDuration(motion.quick);
      _opacity.animateTo(1, curve: motion.easeOut);
    } else {
      _opacity.duration = context.motionDuration(motion.instant);
      _opacity.animateBack(0, curve: motion.easeIn);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.showModelSetupCallout && !_visible && _opacity.isDismissed) {
      return const SizedBox.shrink();
    }
    final content = Padding(
      padding: widget.insets,
      child: LayoutBuilder(builder: _welcome),
    );
    if (widget.showModelSetupCallout) return content;
    return ExcludeFocus(
      excluding: !_visible,
      child: ExcludeSemantics(
        excluding: !_visible,
        child: IgnorePointer(
          ignoring: !_visible,
          child: FadeTransition(opacity: _opacity, child: content),
        ),
      ),
    );
  }

  Widget _welcome(BuildContext context, BoxConstraints available) {
    final colors = Theme.of(context).extension<AppThemeSpec>()!;
    final spacing = Theme.of(context).extension<AppSpacing>()!;

    final onSelect = widget.onSuggestionSelected;
    final assistantName = widget.assistantName;
    final starters =
        assistantName == null ? _starters : _assistantStarters;
    final titleStyle = AppTypography.welcomeStyle(
      context,
      color: colors.primaryText,
    );
    // Give the greeting and shortcuts priority when the keyboard takes space.
    final artHeight =
        assistantName == null ? WelcomeArt.extent.height : _assistantAvatarSize;
    final room = available.maxHeight >=
        artHeight +
            spacing.xs +
            2 * spacing.md +
            spacing.xl +
            48 +
            MediaQuery.textScalerOf(context).scale(titleStyle.fontSize!) *
                titleStyle.height!;
    return Align(
      alignment: const Alignment(0, -.10),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: SingleChildScrollView(
          primary: false,
          padding: EdgeInsets.symmetric(
            horizontal: spacing.lg,
            vertical: spacing.md,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.showModelSetupCallout)
                AppSurface(
                  child: Padding(
                    padding: EdgeInsets.all(spacing.xl),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '先配置 API Key 与模型',
                          style: Theme.of(context)
                              .textTheme
                              .headlineSmall
                              ?.copyWith(
                                color: colors.primaryText,
                                fontWeight: FontWeight.w600,
                                height: 1.12,
                              ),
                        ),
                        SizedBox(height: spacing.sm),
                        Text(
                          '选择服务商并添加模型，就可以开始对话。',
                          style:
                              Theme.of(context).textTheme.bodyMedium?.copyWith(
                                    color: colors.secondaryText,
                                    height: 1.55,
                                  ),
                        ),
                        SizedBox(height: spacing.lg),
                        Row(
                          children: [
                            Expanded(
                              child: FilledButton(
                                onPressed: widget.onConfigureModel,
                                child: const Text('去配置模型'),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                )
              else ...[
                if (room) ...[
                  _illustration(context, colors),
                  SizedBox(height: spacing.xs),
                ],
                Semantics(
                  header: true,
                  child: Text(
                    assistantName == null ? '今天想聊点什么？' : '我是$assistantName',
                    textAlign: TextAlign.center,
                    style: titleStyle,
                  ),
                ),
                SizedBox(height: spacing.xl),
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: spacing.xs,
                  runSpacing: spacing.xxs,
                  children: [
                    for (final starter in starters)
                      _SuggestionChip(
                        label: starter.label,
                        onTap: () => onSelect?.call(starter.prompt),
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _illustration(BuildContext context, AppThemeSpec colors) {
    final assistantName = widget.assistantName;
    final avatar = assistantName == null
        ? null
        : AssistantAvatarButton(
            size: _assistantAvatarSize, assistantName: assistantName);
    final duration = context.motionDuration(
      avatar == null
          ? colors.core.motion.sweep
          : const Duration(milliseconds: 560),
    );
    if (_skipEntrance || duration == Duration.zero) {
      return avatar ?? WelcomeArt(scene: _scene, progress: 1);
    }
    return TweenAnimationBuilder<double>(
      duration: duration,
      tween: Tween(begin: 0, end: 1),
      onEnd: () => _skipEntrance = true,
      child: avatar,
      builder: (_, progress, child) {
        if (child == null) return WelcomeArt(scene: _scene, progress: progress);
        final eased = colors.core.motion.easeOut.transform(progress);
        return Opacity(
          key: const ValueKey('assistant-avatar-entrance'),
          opacity: eased,
          child: Transform.translate(
            offset: Offset(0, 8 * (1 - eased)),
            child: Transform.scale(scale: .94 + .06 * eased, child: child),
          ),
        );
      },
    );
  }
}

class _SuggestionChip extends StatelessWidget {
  const _SuggestionChip({
    required this.label,
    required this.onTap,
  });

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final spec = Theme.of(context).extension<AppThemeSpec>()!;
    return AppPressFeedback(
      shape: const StadiumBorder(),
      // The padded tap target adds 6 above and below the 36px chip.
      tintInsets: const EdgeInsets.symmetric(vertical: 6),
      child: TextButton(
        onPressed: onTap,
        style: TextButton.styleFrom(
          backgroundColor: spec.userBubbleSurface,
          foregroundColor: spec.primaryText,
          textStyle: context.uiType(14),
          shape: const StadiumBorder(),
          minimumSize: const Size(56, 36),
          visualDensity: VisualDensity.standard,
          tapTargetSize: MaterialTapTargetSize.padded,
          padding: EdgeInsets.symmetric(horizontal: spec.core.spacing.md),
        ).copyWith(
            overlayColor: AppPressFeedback.inklessOverlay(spec.primaryText)),
        child: Text(label),
      ),
    );
  }
}
