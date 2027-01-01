import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/assistant_task_providers.dart';
import '../theme/app_control_style.dart';
import '../theme/app_theme_context.dart';
import 'assistant_avatar.dart';
import 'chat_top_bar_button.dart';
import 'chat_top_chrome_motion.dart';
import 'chat_top_model_picker.dart';
import 'shared/app_bottom_sheet.dart';
import 'shared/app_chat_icons.dart';

/// Floating controls keep the selected model centered independently of side actions.
class ChatTopNavigation extends ConsumerStatefulWidget {
  const ChatTopNavigation({
    super.key,
    required this.scrollController,
    required this.onMenuPressed,
    this.onNewChatPressed,
    this.onAssistantTasksPressed,
    this.onAssistantSettingsPressed,
    this.assistantActivity = AssistantAvatarActivity.idle,
    this.reactToAssistantActivity = true,
    this.onConversationFilesPressed,
    this.onDebugCasesPressed,
    this.onDebugInspectorPressed,
    this.onDebugInspectorLongPressed,
  });

  final ScrollController scrollController;
  final VoidCallback onMenuPressed;
  final VoidCallback? onNewChatPressed;

  /// Opens the assistant's delegated task activity sheet from the home bar.
  final VoidCallback? onAssistantTasksPressed;

  /// Replaces the new-chat action in the personal assistant conversation.
  final VoidCallback? onAssistantSettingsPressed;

  /// Live work status owned by the selected personal assistant conversation.
  final AssistantAvatarActivity assistantActivity;

  /// Whether to play automatic reactions on the exposed chat surface.
  final bool reactToAssistantActivity;

  /// Opens files belonging to the selected, persisted local conversation.
  final VoidCallback? onConversationFilesPressed;
  final VoidCallback? onDebugCasesPressed;
  final VoidCallback? onDebugInspectorPressed;
  final VoidCallback? onDebugInspectorLongPressed;

  @override
  ConsumerState<ChatTopNavigation> createState() => _ChatTopNavigationState();
}

class _ChatTopNavigationState extends ConsumerState<ChatTopNavigation> {
  bool get _hasDebugActions =>
      widget.onDebugCasesPressed != null ||
      widget.onDebugInspectorPressed != null;

  /// Keep the full development tools off the narrow production layout.
  Widget _debugActions({BuildContext? sheet}) {
    VoidCallback? action(VoidCallback? callback) => callback == null
        ? null
        : () {
            if (sheet != null) Navigator.of(sheet).pop();
            callback();
          };
    return Row(mainAxisSize: MainAxisSize.min, children: [
      if (widget.onDebugCasesPressed != null)
        ChatTopBarButton(
          shellKey: const ValueKey('header-debug-cases-button-shell'),
          buttonKey: const ValueKey('debug-test-cases-button'),
          icon: LucideIcons.flaskConical,
          secondary: true,
          tooltip: '测试案例',
          onPressed: action(widget.onDebugCasesPressed),
        ),
      if (widget.onDebugInspectorPressed != null)
        ChatTopBarButton(
          shellKey: const ValueKey('header-debug-inspector-button-shell'),
          buttonKey: const ValueKey('debug-turn-inspector-button'),
          icon: LucideIcons.bug,
          secondary: true,
          tooltip: '调试检查器',
          onPressed: action(widget.onDebugInspectorPressed),
          onLongPress: action(widget.onDebugInspectorLongPressed),
        ),
    ]);
  }

  void _showDebugActions() {
    showAppBottomSheet<void>(
      context: context,
      mode: AppBottomSheetMode.adaptive,
      title: '调试工具',
      bodyPadding:
          EdgeInsets.only(bottom: context.appThemeSpec.core.spacing.lg),
      body: Builder(builder: (sheet) => _debugActions(sheet: sheet)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final nativeGlass =
        ref.watch(chatNavigationGlassProvider).valueOrNull == true;
    final gap = context.appThemeSpec.core.spacing;
    final files = widget.onConversationFilesPressed;
    final assistantTasks = widget.onAssistantTasksPressed;
    final assistantSettings = widget.onAssistantSettingsPressed;
    final assistantName = assistantSettings == null
        ? null
        : ref.watch(assistantDisplayNameProvider);
    final activeTasks = assistantTasks == null
        ? null
        : ref.watch(assistantActiveTaskSummaryProvider);
    final trailingAction = assistantSettings == null
        ? AppChatIcon.newChat
        : AppChatIcon.assistantSettings;
    final hasTrailing =
        assistantSettings != null || widget.onNewChatPressed != null;
    final trailingGap = nativeGlass ? gap.xs : gap.xxs;
    final rightCount = (files != null ? 1 : 0) +
        (assistantTasks != null ? 1 : 0) +
        (hasTrailing ? 1 : 0);
    const leftWidth = ChatTopBarButton.extent;
    final rightWidth = rightCount * ChatTopBarButton.extent +
        (rightCount > 1 ? (rightCount - 1) * trailingGap : 0.0);
    final extraStart = rightWidth > leftWidth ? rightWidth - leftWidth : 0.0;
    final extraEnd = leftWidth > rightWidth ? leftWidth - rightWidth : 0.0;
    final balancePadding = extraStart > extraEnd ? extraStart : extraEnd;
    const transitionDistance = 40.0;
    Widget? settledHeader;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: gap.lg),
      child: SizedBox(
        key: const ValueKey('ghost-header'),
        height: 56,
        child: LayoutBuilder(builder: (context, constraints) {
          final inlineDebug = _hasDebugActions &&
              constraints.maxWidth - 2 * balancePadding >= 660;
          final availableCenter =
              constraints.maxWidth - leftWidth - rightWidth - 2 * gap.sm;
          final maxExtra =
              (availableCenter - 52.0).clamp(0.0, double.infinity);
          final clampedStart = extraStart.clamp(0.0, maxExtra);
          final clampedEnd = extraEnd.clamp(0.0, maxExtra);
          return AnimatedBuilder(
            animation: widget.scrollController,
            child: Center(
              child: assistantName == null
                  ? ChatTopModelPicker(nativeGlass: nativeGlass)
                  : AssistantAvatarButton(
                      key: const ValueKey('header-assistant-avatar'),
                      size: 46,
                      assistantName: assistantName,
                      activity: widget.assistantActivity,
                      reactToActivity: widget.reactToAssistantActivity,
                    ),
            ),
            builder: (context, picker) {
              final controller = widget.scrollController;
              final offset = controller.hasClients ? controller.offset : 0.0;
              if (offset >= transitionDistance && settledHeader != null) {
                return settledHeader!;
              }
              final motion = ChatTopChromeMotion.fromScrollOffset(
                offset: offset,
                transitionDistance: transitionDistance,
              );
              final header = Row(
                key: const ValueKey('ghost-header-motion-host'),
                children: [
                  ChatTopBarButton(
                    shellKey: const ValueKey('header-menu-button-shell'),
                    buttonKey: const ValueKey('header-menu-button'),
                    action: AppChatIcon.menu,
                    nativeGlass: nativeGlass,
                    tooltip: AppChatIcon.menu.label,
                    onPressed: widget.onMenuPressed,
                    onLongPress: _hasDebugActions && !inlineDebug
                        ? _showDebugActions
                        : null,
                    motion: motion,
                  ),
                  Expanded(
                    child: Padding(
                      padding: EdgeInsetsDirectional.only(
                        start: gap.sm + clampedStart,
                        end: gap.sm + clampedEnd,
                      ),
                      child: Stack(
                          clipBehavior: Clip.none,
                          alignment: Alignment.center,
                          children: [
                        picker!,
                        if (inlineDebug)
                          Align(
                            alignment: Alignment.centerRight,
                            child: _debugActions(),
                          ),
                      ]),
                    ),
                  ),
                  if (files != null) ...[
                    ChatTopBarButton(
                      buttonKey: const ValueKey('header-conversation-files'),
                      action: AppChatIcon.conversationFiles,
                      nativeGlass: nativeGlass,
                      tooltip: AppChatIcon.conversationFiles.label,
                      onPressed: files,
                      motion: motion,
                    ),
                    if (assistantTasks != null || hasTrailing)
                      SizedBox(width: trailingGap),
                  ],
                  if (assistantTasks != null) ...[
                    TextFieldTapRegion(
                      child: _AssistantTasksTopButton(
                        summary: activeTasks!,
                        nativeGlass: nativeGlass,
                        motion: motion,
                        onPressed: assistantTasks,
                      ),
                    ),
                    if (hasTrailing) SizedBox(width: trailingGap),
                  ],
                  if (hasTrailing)
                    TextFieldTapRegion(
                      enabled: assistantSettings != null,
                      child: ChatTopBarButton(
                        shellKey: assistantSettings == null
                            ? const ValueKey('header-new-chat-button-shell')
                            : const ValueKey(
                                'header-assistant-settings-button-shell'),
                        buttonKey: assistantSettings == null
                            ? const ValueKey('header-new-chat-button')
                            : const ValueKey(
                                'header-assistant-settings-button'),
                        action: trailingAction,
                        nativeGlass: nativeGlass,
                        tooltip: assistantName == null
                            ? trailingAction.label
                            : '$assistantName的设置',
                        onPressed:
                            assistantSettings ?? widget.onNewChatPressed!,
                        motion: motion,
                      ),
                    ),
                ],
              );
              if (offset >= transitionDistance) settledHeader = header;
              return header;
            },
          );
        }),
      ),
    );
  }
}

class _AssistantTasksTopButton extends StatelessWidget {
  const _AssistantTasksTopButton({
    required this.summary,
    required this.nativeGlass,
    required this.motion,
    required this.onPressed,
  });

  final AssistantActiveTaskSummary summary;
  final bool nativeGlass;
  final ChatTopChromeMotion motion;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final total =
        summary.runningCount + summary.queuedCount + summary.awaitingUserCount;
    final awaiting = summary.awaitingUserCount;
    final tooltip = awaiting > 0
        ? total > awaiting
            ? '${AppChatIcon.assistantTasks.label}，$total 项活跃，$awaiting 项待处理'
            : '${AppChatIcon.assistantTasks.label}，$awaiting 项待处理'
        : total > 0
            ? '${AppChatIcon.assistantTasks.label}，$total 项进行中'
            : AppChatIcon.assistantTasks.label;
    final badgeColor =
        awaiting > 0 ? spec.workflowWarning : spec.workflowRunning;
    final badgeText = total > 99 ? '99+' : '$total';
    return Stack(
      clipBehavior: Clip.none,
      children: [
        ChatTopBarButton(
          shellKey: const ValueKey('header-assistant-tasks-button-shell'),
          buttonKey: const ValueKey('header-assistant-tasks-button'),
          action: AppChatIcon.assistantTasks,
          nativeGlass: nativeGlass,
          tooltip: tooltip,
          onPressed: onPressed,
          motion: motion,
        ),
        if (total > 0)
          PositionedDirectional(
            top: -2,
            end: -2,
            child: IgnorePointer(
              child: ExcludeSemantics(
                child: AnimatedContainer(
                  key: const ValueKey('header-assistant-tasks-badge'),
                  duration: context.motionDuration(spec.core.motion.quick),
                  curve: spec.core.motion.easeOut,
                  constraints: const BoxConstraints(minWidth: 18, minHeight: 18),
                  padding: EdgeInsets.symmetric(horizontal: gap.xxs),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: badgeColor,
                    borderRadius: BorderRadius.circular(spec.core.radius.pill),
                    border: Border.all(
                      color: spec.paper,
                      width: 1.5,
                    ),
                  ),
                  child: MediaQuery.withClampedTextScaling(
                    maxScaleFactor: 1.2,
                    child: Text(
                      badgeText,
                      style: context
                          .uiText(
                            AppTextRole.micro,
                            color: spec.semantic.text.inverse,
                            weight: FontWeight.w600,
                          )
                          .copyWith(
                            height: 1.0,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
