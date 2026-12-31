import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/assistant_task_providers.dart';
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
    final assistantSettings = widget.onAssistantSettingsPressed;
    final assistantName = assistantSettings == null
        ? null
        : ref.watch(assistantDisplayNameProvider);
    final trailingAction = assistantSettings == null
        ? AppChatIcon.newChat
        : AppChatIcon.assistantSettings;
    final hasTrailing =
        assistantSettings != null || widget.onNewChatPressed != null;
    final trailingGap = nativeGlass ? gap.xs : gap.xxs;
    const leftWidth = ChatTopBarButton.extent;
    final rightWidth = (files != null ? ChatTopBarButton.extent : 0.0) +
        (files != null && hasTrailing ? trailingGap : 0.0) +
        (hasTrailing ? ChatTopBarButton.extent : 0.0);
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
                        start: gap.sm + extraStart,
                        end: gap.sm + extraEnd,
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
