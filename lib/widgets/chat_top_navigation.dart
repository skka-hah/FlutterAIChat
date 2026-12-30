import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../theme/app_theme_context.dart';
import 'chat_top_bar_button.dart';
import 'chat_top_chrome_motion.dart';
import 'chat_top_model_picker.dart';
import 'shared/app_bottom_sheet.dart';
import 'shared/app_chat_icons.dart';
import 'shared/app_toolbar_button.dart';

/// Floating controls keep the selected model centered independently of side actions.
class ChatTopNavigation extends ConsumerStatefulWidget {
  const ChatTopNavigation({
    super.key,
    required this.scrollController,
    required this.onMenuPressed,
    required this.onNewChatPressed,
    this.notificationEntry,
    this.onConversationFilesPressed,
    this.onDebugCasesPressed,
    this.onDebugInspectorPressed,
    this.onDebugInspectorLongPressed,
  });

  final ScrollController scrollController;
  final VoidCallback onMenuPressed;
  final VoidCallback onNewChatPressed;

  final Widget? notificationEntry;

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
          icon: Icons.science_outlined,
          secondary: true,
          tooltip: '测试案例',
          onPressed: action(widget.onDebugCasesPressed),
        ),
      if (widget.onDebugInspectorPressed != null)
        ChatTopBarButton(
          shellKey: const ValueKey('header-debug-inspector-button-shell'),
          buttonKey: const ValueKey('debug-turn-inspector-button'),
          icon: Icons.bug_report_outlined,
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
    final filesWidth = files == null ? 0.0 : ChatTopBarButton.extent + gap.xxs;
    final notification = widget.notificationEntry;
    final notificationWidth =
        notification == null ? 0.0 : AppToolbarButton.extent + gap.xxs;
    const transitionDistance = 40.0;
    Widget? settledHeader;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: gap.lg),
      child: SizedBox(
        key: const ValueKey('ghost-header'),
        height: 56,
        child: LayoutBuilder(builder: (context, constraints) {
          final inlineDebug = _hasDebugActions &&
              constraints.maxWidth - 2 * (filesWidth + notificationWidth) >=
                  660;
          return AnimatedBuilder(
            animation: widget.scrollController,
            child: Center(child: ChatTopModelPicker(nativeGlass: nativeGlass)),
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
                  if (notification != null) ...[
                    SizedBox(width: gap.xxs),
                    notification,
                  ],
                  Expanded(
                    child: Padding(
                      padding: EdgeInsetsDirectional.only(
                        start: gap.sm +
                            math.max(0.0, filesWidth - notificationWidth),
                        end: gap.sm +
                            math.max(0.0, notificationWidth - filesWidth),
                      ),
                      child: Stack(alignment: Alignment.center, children: [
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
                    SizedBox(width: gap.xxs),
                  ],
                  ChatTopBarButton(
                    shellKey: const ValueKey('header-new-chat-button-shell'),
                    buttonKey: const ValueKey('header-new-chat-button'),
                    action: AppChatIcon.newChat,
                    nativeGlass: nativeGlass,
                    tooltip: AppChatIcon.newChat.label,
                    onPressed: widget.onNewChatPressed,
                    motion: motion,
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
