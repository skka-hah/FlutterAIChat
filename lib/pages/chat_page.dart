import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../bootstrap/app_bootstrap_state.dart';
import '../models/chat_group.dart';
import '../theme/app_theme_spec.dart';
import '../theme/app_spacing.dart';
import '../providers/chat_providers.dart';
import '../providers/chat_reading_position_providers.dart';
import '../providers/task_notifications.dart';
import '../widgets/chat_blocks/unified_turn_status_bar.dart';
import '../widgets/chat_message_list.dart';
import '../widgets/chat_message_list_skeleton.dart';
import '../widgets/chat_input.dart';
import '../widgets/chat_backend_interaction_bottom_bar.dart';
import '../widgets/chat_drawer.dart';
import '../widgets/chat_top_bar_button.dart';
import '../widgets/chat_top_chrome_motion.dart';
import '../widgets/debug/debug_test_case_sheet.dart';
import '../widgets/debug/streaming_trace_overlay_card.dart';
import '../widgets/debug/debug_turn_inspector_sheet.dart';
import '../widgets/context_window/context_window_bottom_sheet.dart';
import '../widgets/shared/app_bottom_sheet.dart';
import '../widgets/shared/app_toolbar_button.dart';
import '../widgets/tool_confirmation/tool_confirmation_bottom_bar.dart';
import '../services/debug/debug_turn_inspector_projection_service.dart';
import '../providers/streaming_trace_providers.dart';

const double _bottomOverlayVeilHeadroom = 30;
const double _floatingBottomControlsReservedTop = 18;
const double _floatingBottomControlsOverlap = -1;

class ChatPage extends ConsumerStatefulWidget {
  const ChatPage({super.key, required this.title});

  final String title;

  @override
  ConsumerState<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends ConsumerState<ChatPage> {
  static const String _debugIdleStatusText = '测试边界状态';
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  bool _didScheduleBootstrapReadyLoad = false;
  bool _initialHistorySettled = false;

  @override
  void initState() {
    super.initState();
  }

  Future<void> _openNotification(int groupId) async {
    if (!mounted) return;
    final group = await ref.read(databaseProvider).getGroupById(groupId);
    if (!mounted || group == null || group.backendId != localAgentBackendId) {
      return;
    }
    Navigator.of(context).popUntil((route) => route.isFirst);
    ref.read(chatReadingPositionProvider).save(groupId, null);
    await ref.read(chatControllerProvider).selectGroup(group);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || ref.read(currentGroupProvider)?.id != groupId) return;
      final scroll = ref.read(scrollControllerProvider);
      if (scroll.hasClients) scroll.jumpTo(scroll.position.maxScrollExtent);
    });
  }

  @override
  Widget build(BuildContext context) {
    final bootstrapState = ref.watch(appBootstrapStateProvider);
    final isBootstrapReady = bootstrapState.isReady;
    final isLoadingMore = ref.watch(isLoadingMoreProvider);
    final pendingConfirmation =
        ref.watch(activePendingToolConfirmationProvider);
    final pendingBackendInteraction =
        ref.watch(activeChatBackendPendingInteractionProvider);
    final backendCapabilities = ref.watch(chatBackendCapabilitiesProvider);
    final selectedGroupId =
        ref.watch(currentGroupProvider.select((group) => group?.id));
    final backendSessionError = selectedGroupId == null
        ? null
        : ref.watch(chatBackendSessionErrorProvider(selectedGroupId));
    final traceOverlayState =
        ref.watch(streamingTraceOverlayControllerProvider);
    // Trace entries can arrive for every tool chunk. Keep recording them
    // without rebuilding the entire page while the inspector is closed.
    final traceSnapshot = traceOverlayState.isVisible
        ? ref.watch(streamingTraceSnapshotProvider)
        : null;
    final activeTurnStatus = ref.watch(activeTurnStatusPresentationProvider);
    final shouldShowFloatingActiveStatus =
        ref.watch(activeTurnStatusFloatingVisibilityProvider);
    final shouldShowScrollToBottomButton =
        ref.watch(scrollToBottomButtonVisibleProvider);
    final spacing = Theme.of(context).extension<AppSpacing>()!;
    final colors = Theme.of(context).extension<AppThemeSpec>()!;
    final chatController = ref.read(chatControllerProvider);
    final scrollController = ref.read(scrollControllerProvider);

    // A selection can supersede the initial catalog read. Wait for its own
    // history, then keep the timeline mounted through subsequent reloads.
    if (isBootstrapReady && !_initialHistorySettled) {
      _initialHistorySettled = !ref.watch(isInitializingProvider);
    }
    if (isBootstrapReady && !_didScheduleBootstrapReadyLoad) {
      _didScheduleBootstrapReadyLoad = true;
      Future.microtask(() async {
        if (!mounted) return;
        await ref.read(chatControllerProvider).loadGroups();
        if (!mounted) return;
        if (!_initialHistorySettled && ref.read(currentGroupProvider) == null) {
          setState(() => _initialHistorySettled = true);
        }
        await ref
            .read(taskNotificationsProvider.notifier)
            .listenForTaps(_openNotification);
      });
    }

    ref.listen(streamingTraceSnapshotProvider, (previous, next) {
      if (next == null) {
        ref
            .read(streamingTraceOverlayControllerProvider.notifier)
            .closeIfAnchorDisappeared();
      }
    });

    final isDarkTheme = Theme.of(context).brightness == Brightness.dark;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness:
            isDarkTheme ? Brightness.light : Brightness.dark,
        statusBarBrightness: isDarkTheme ? Brightness.dark : Brightness.light,
      ),
      child: Scaffold(
        key: _scaffoldKey,
        drawer: const ChatDrawer(),
        body: GestureDetector(
          onHorizontalDragEnd: (details) {
            if (details.primaryVelocity! > 0) {
              _scaffoldKey.currentState?.openDrawer();
            }
          },
          child: Stack(
            children: [
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: colors.chatBackground,
                  ),
                ),
              ),
              Positioned.fill(
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: Stack(
                        children: [
                          if (bootstrapState.phase == AppBootstrapPhase.failed)
                            const Center(child: Text('会话初始化失败，请重新打开应用'))
                          else if (isBootstrapReady && _initialHistorySettled)
                            const ChatMessageList()
                          else
                            const ChatMessageListSkeleton(),
                          if (isLoadingMore)
                            Positioned(
                              top: MediaQuery.of(context).padding.top,
                              left: spacing.lg,
                              right: spacing.lg,
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(999),
                                child: LinearProgressIndicator(
                                  minHeight: 3,
                                  backgroundColor: Colors.transparent,
                                  valueColor: AlwaysStoppedAnimation<Color>(
                                    Theme.of(context).colorScheme.primary,
                                  ),
                                ),
                              ),
                            ),
                          if (traceSnapshot != null)
                            Positioned.fill(
                              child: GestureDetector(
                                behavior: HitTestBehavior.translucent,
                                onTap: () => ref
                                    .read(
                                      streamingTraceOverlayControllerProvider
                                          .notifier,
                                    )
                                    .close(),
                              ),
                            ),
                        ],
                      ),
                    ),
                    Align(
                      alignment: Alignment.bottomCenter,
                      child: SizedBox(
                        width: double.infinity,
                        child: Stack(
                          clipBehavior: Clip.none,
                          children: [
                            Padding(
                              padding: const EdgeInsets.only(
                                top: _floatingBottomControlsReservedTop,
                              ),
                              child: _MeasuredBottomOverlayHost(
                                child: Stack(
                                  children: [
                                    const Positioned.fill(
                                      child: IgnorePointer(
                                        child: _BottomOverlayVeil(),
                                      ),
                                    ),
                                    Padding(
                                      padding: const EdgeInsets.only(
                                        top: _bottomOverlayVeilHeadroom,
                                      ),
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          if (backendSessionError != null)
                                            TextButton.icon(
                                              onPressed:
                                                  chatController.loadMessages,
                                              icon: const Icon(Icons.refresh),
                                              label: Text(backendSessionError),
                                            ),
                                          if (pendingBackendInteraction != null)
                                            ChatBackendInteractionBottomBar(
                                              interaction:
                                                  pendingBackendInteraction,
                                              onAction: (action, payload) =>
                                                  chatController
                                                      .resolveBackendPendingInteraction(
                                                pendingBackendInteraction,
                                                action: action,
                                                payload: payload,
                                              ),
                                            ),
                                          if (pendingConfirmation != null &&
                                              backendCapabilities
                                                  .canConfirmTools)
                                            ToolConfirmationBottomBar(
                                              message:
                                                  pendingConfirmation.message,
                                              invocation: pendingConfirmation
                                                  .invocation,
                                              onContinue: () => chatController
                                                  .confirmToolInvocation(
                                                pendingConfirmation.message,
                                              ),
                                              onCancel: () => chatController
                                                  .cancelToolInvocation(
                                                pendingConfirmation.message,
                                              ),
                                              onContinueAndTrust: () =>
                                                  chatController
                                                      .confirmToolInvocation(
                                                pendingConfirmation.message,
                                                trustTool: true,
                                              ),
                                            ),
                                          ChatInput(
                                            onContextWindowPressed: () {
                                              unawaited(
                                                _showContextWindowSheet(
                                                  context,
                                                ),
                                              );
                                            },
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            if ((activeTurnStatus != null &&
                                    activeTurnStatus.allowFloating &&
                                    shouldShowFloatingActiveStatus) ||
                                shouldShowScrollToBottomButton)
                              Positioned(
                                left: 0,
                                right: 0,
                                top: _floatingBottomControlsOverlap,
                                child: Padding(
                                  key: const ValueKey(
                                    'chat-bottom-floating-controls-row',
                                  ),
                                  padding: EdgeInsets.fromLTRB(
                                    spacing.md,
                                    0,
                                    spacing.md,
                                    spacing.xs,
                                  ),
                                  child: Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.center,
                                    children: [
                                      if (activeTurnStatus != null &&
                                          activeTurnStatus.allowFloating &&
                                          shouldShowFloatingActiveStatus)
                                        Expanded(
                                          child: IgnorePointer(
                                            child: Align(
                                              alignment: Alignment.centerLeft,
                                              child: ConstrainedBox(
                                                constraints:
                                                    const BoxConstraints(
                                                  maxWidth: 320,
                                                ),
                                                child: Transform.translate(
                                                  offset: const Offset(0, -2),
                                                  child: KeyedSubtree(
                                                    key: const ValueKey(
                                                      'floating-turn-status-bar',
                                                    ),
                                                    child: UnifiedTurnStatusBar(
                                                      status: activeTurnStatus,
                                                      variant:
                                                          UnifiedTurnStatusBarVariant
                                                              .floating,
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ),
                                        )
                                      else
                                        const Spacer(),
                                      if (shouldShowScrollToBottomButton)
                                        _ScrollToBottomButton(
                                          onPressed: () {
                                            if (!scrollController.hasClients) {
                                              return;
                                            }
                                            if (selectedGroupId != null) {
                                              ref
                                                  .read(chatReadingPositionProvider)
                                                  .save(selectedGroupId, null);
                                            }
                                            scrollController.jumpTo(
                                              scrollController
                                                  .position.maxScrollExtent,
                                            );
                                            WidgetsBinding.instance
                                                .addPostFrameCallback((_) {
                                              if (!mounted ||
                                                  ref.read(currentGroupProvider)?.id !=
                                                      selectedGroupId ||
                                                  !scrollController.hasClients) {
                                                return;
                                              }
                                              scrollController.jumpTo(
                                                scrollController
                                                    .position.maxScrollExtent,
                                              );
                                            });
                                          },
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: IgnorePointer(
                  child: _TopOverlayVeil(),
                ),
              ),
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: SafeArea(
                  bottom: false,
                  child: _GhostHeader(
                    scrollController: scrollController,
                    onMenuPressed: () =>
                        _scaffoldKey.currentState?.openDrawer(),
                    onNewChatPressed:
                        ref.read(chatControllerProvider).createNewGroup,
                    onDebugCasesPressed:
                        kDebugMode ? () => _showDebugTestCases(context) : null,
                    onDebugInspectorPressed: kDebugMode
                        ? () => _showDebugTurnInspector(context)
                        : null,
                    onDebugInspectorLongPressed: kDebugMode
                        ? () => ref
                            .read(streamingTraceOverlayControllerProvider
                                .notifier)
                            .show(
                              anchorId: 'debug-turn-inspector-button',
                              hasActiveTrace:
                                  ref.read(streamingTraceSnapshotProvider) !=
                                      null,
                            )
                        : null,
                  ),
                ),
              ),
              if (traceSnapshot != null)
                Positioned(
                  top: 44,
                  right: spacing.lg,
                  child: SafeArea(
                    bottom: false,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 320),
                      child: StreamingTraceOverlayCard(
                        snapshot: traceSnapshot,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showDebugTestCases(BuildContext context) async {
    final library = await ref.read(debugTestCaseLibraryProvider.future);
    if (!context.mounted) {
      return;
    }

    await showAppBottomSheet<void>(
      context: context,
      mode: AppBottomSheetMode.fixed80,
      body: DebugTestCaseSheet(
        cases: library.allCases,
        onShowIdleStatus: () {
          ref.read(selectedChatSendNotifierProvider).update(
                phase: ChatSendPhase.idle,
                isGenerating: false,
                statusText: _debugIdleStatusText,
              );
          Navigator.of(context).pop();
        },
        onClearIdleStatus: () {
          ref.read(selectedChatSendNotifierProvider).update(
                phase: ChatSendPhase.idle,
                isGenerating: false,
                clearStatusText: true,
              );
          Navigator.of(context).pop();
        },
        onSelected: (item) {
          final textController = ref.read(textControllerProvider);
          final focusNode = ref.read(focusNodeProvider);
          textController.value = TextEditingValue(
            text: item.prompt,
            selection: TextSelection.collapsed(offset: item.prompt.length),
          );
          Navigator.of(context).pop();
          focusNode.requestFocus();
        },
      ),
    );
  }

  Future<void> _showContextWindowSheet(BuildContext context) async {
    final snapshot = await ref.read(contextWindowSnapshotProvider.future);
    if (!context.mounted || snapshot == null) {
      return;
    }

    await showAppBottomSheet<void>(
      context: context,
      mode: AppBottomSheetMode.fixed80,
      body: ContextWindowBottomSheet(snapshot: snapshot),
    );
  }

  Future<void> _showDebugTurnInspector(BuildContext context) async {
    final currentGroup = ref.read(currentGroupProvider);
    final groupId = currentGroup?.id;
    if (groupId == null || !context.mounted) {
      return;
    }
    final service = DebugTurnInspectorProjectionService(
      chatTurnRepository: ref.read(chatTurnRepositoryProvider),
      chatEventRepository: ref.read(chatEventRepositoryProvider),
      sessionContextService: ref.read(sessionContextServiceProvider),
      traceRecorder: ref.read(traceRecorderProvider),
      runtimeAssistantDraft: ref.read(runtimeAssistantDraftProvider),
      runtimePreviewState: ref.read(runtimeStreamingPreviewStateProvider),
      toolPresentationEvents:
          ref.read(chatTimelineProjectionProvider).toolPresentationEvents,
      sendPhase: ref.read(chatSendStateProvider).phase,
      activeAskUserQuestionMessage:
          ref.read(activeAskUserQuestionMessageProvider),
    );
    final projection = await service.build(groupId: groupId);
    if (!context.mounted) {
      return;
    }
    await showAppBottomSheet<void>(
      context: context,
      mode: AppBottomSheetMode.fixed80,
      useSafeArea: true,
      body: DebugTurnInspectorSheet(
        groupId: groupId,
        initialProjection: projection,
      ),
    );
  }
}

class _TopOverlayVeil extends StatelessWidget {
  const _TopOverlayVeil();

  // header 视觉区域高度（不含状态栏），用于决定遮罩淡出位置
  static const double _headerRegionHeight = 76;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).extension<AppThemeSpec>()!;
    final statusBarHeight = MediaQuery.of(context).padding.top;
    final totalHeight = statusBarHeight + _headerRegionHeight;
    // 状态栏 + header 顶部保持高不透明度遮挡，越往下越透明
    final headerBottomFraction =
        ((statusBarHeight + 56) / totalHeight).clamp(0.0, 1.0);

    return SizedBox(
      height: totalHeight,
      child: DecoratedBox(
        key: const ValueKey('chat-top-overlay-veil'),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              colors.chatBackground.withValues(alpha: 0.96),
              colors.chatBackground.withValues(alpha: 0.98),
              colors.chatBackground.withValues(alpha: 0.18),
              colors.chatBackground.withValues(alpha: 0),
            ],
            stops: [
              0,
              headerBottomFraction * 0.89,
              0.96,
              1,
            ],
          ),
        ),
        child: const SizedBox.expand(),
      ),
    );
  }
}

class _BottomOverlayVeil extends StatelessWidget {
  const _BottomOverlayVeil();

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).extension<AppThemeSpec>()!;

    return DecoratedBox(
      key: const ValueKey('chat-bottom-overlay-veil'),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            colors.chatBackground.withValues(alpha: 0),
            colors.assistantSurface.withValues(alpha: 0.32),
            colors.assistantSurface.withValues(alpha: 0.5),
            colors.assistantSurface.withValues(alpha: 0.5),
          ],
          stops: const [0, 0.08, 0.18, 1],
        ),
      ),
      child: const SizedBox.expand(),
    );
  }
}

class _GhostHeader extends StatelessWidget {
  final ScrollController scrollController;
  final VoidCallback onMenuPressed;
  final VoidCallback onNewChatPressed;
  final VoidCallback? onDebugCasesPressed;
  final VoidCallback? onDebugInspectorPressed;
  final VoidCallback? onDebugInspectorLongPressed;

  const _GhostHeader({
    required this.scrollController,
    required this.onMenuPressed,
    required this.onNewChatPressed,
    required this.onDebugCasesPressed,
    required this.onDebugInspectorPressed,
    required this.onDebugInspectorLongPressed,
  });

  @override
  Widget build(BuildContext context) {
    final spacing = Theme.of(context).extension<AppSpacing>()!;

    // Cache only for this configuration. A new theme or set of
    // actions rebuilds the header, but scrolling past the transition does not.
    const transitionDistance = 40.0;
    Widget? settledHeader;
    return AnimatedBuilder(
      animation: scrollController,
      builder: (context, child) {
        final offset =
            scrollController.hasClients ? scrollController.offset : 0.0;
        if (offset >= transitionDistance && settledHeader != null) {
          return settledHeader!;
        }
        final motion = ChatTopChromeMotion.fromScrollOffset(
          offset: offset,
          transitionDistance: transitionDistance,
        );

        final header = Padding(
          padding: EdgeInsets.fromLTRB(
            spacing.lg,
            spacing.xxs,
            spacing.lg,
            0,
          ),
          child: SizedBox(
            key: const ValueKey('ghost-header'),
            height: 56,
            child: Row(
              key: const ValueKey('ghost-header-motion-host'),
              children: [
                ChatTopBarButton(
                  shellKey: const ValueKey('header-menu-button-shell'),
                  buttonKey: const ValueKey('header-menu-button'),
                  icon: Icons.menu,
                  tooltip: '会话列表',
                  onPressed: onMenuPressed,
                  motion: motion,
                ),
                const Spacer(),
                ChatTopBarButton(
                  shellKey: const ValueKey('header-new-chat-button-shell'),
                  buttonKey: const ValueKey('header-new-chat-button'),
                  icon: Icons.add,
                  tooltip: '新建对话',
                  onPressed: onNewChatPressed,
                  motion: motion,
                ),
                if (onDebugCasesPressed != null ||
                    onDebugInspectorPressed != null)
                  SizedBox(
                      height: 18, child: VerticalDivider(width: spacing.sm)),
                if (onDebugCasesPressed != null)
                  ChatTopBarButton(
                    shellKey: const ValueKey('header-debug-cases-button-shell'),
                    buttonKey: const ValueKey('debug-test-cases-button'),
                    icon: Icons.science_outlined,
                    secondary: true,
                    tooltip: '测试案例',
                    onPressed: onDebugCasesPressed,
                    motion: motion,
                  ),
                if (onDebugInspectorPressed != null)
                  ChatTopBarButton(
                    shellKey:
                        const ValueKey('header-debug-inspector-button-shell'),
                    buttonKey: const ValueKey('debug-turn-inspector-button'),
                    icon: Icons.bug_report_outlined,
                    secondary: true,
                    tooltip: '调试检查器',
                    onPressed: onDebugInspectorPressed,
                    onLongPress: onDebugInspectorLongPressed,
                    motion: motion,
                  ),
              ],
            ),
          ),
        );
        if (offset >= transitionDistance) settledHeader = header;
        return header;
      },
    );
  }
}

class _MeasuredBottomOverlayHost extends ConsumerStatefulWidget {
  const _MeasuredBottomOverlayHost({required this.child});

  final Widget child;

  @override
  ConsumerState<_MeasuredBottomOverlayHost> createState() =>
      _MeasuredBottomOverlayHostState();
}

class _MeasuredBottomOverlayHostState
    extends ConsumerState<_MeasuredBottomOverlayHost> {
  static const double _timelineOverlapAllowance = 8;
  final GlobalKey _measurementKey = GlobalKey(
    debugLabel: 'chat-bottom-overlay-host',
  );
  double _lastReportedHeight = -1;
  bool _pendingMeasurement = false;

  @override
  void initState() {
    super.initState();
    _scheduleMeasurement();
  }

  void _scheduleMeasurement() {
    if (_pendingMeasurement) {
      return;
    }
    _pendingMeasurement = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pendingMeasurement = false;
      if (!mounted) {
        return;
      }
      final renderObject =
          _measurementKey.currentContext?.findRenderObject() as RenderBox?;
      final rawHeight = renderObject?.size.height ?? 0.0;
      final nextHeight = rawHeight <= _timelineOverlapAllowance
          ? 0.0
          : (rawHeight - _timelineOverlapAllowance).toDouble();
      if ((nextHeight - _lastReportedHeight).abs() < 0.5) {
        return;
      }
      _lastReportedHeight = nextHeight;
      ref.read(chatBottomOverlayHeightProvider.notifier).state = nextHeight;
    });
  }

  @override
  Widget build(BuildContext context) {
    _scheduleMeasurement();
    return NotificationListener<SizeChangedLayoutNotification>(
      onNotification: (_) {
        _scheduleMeasurement();
        return false;
      },
      child: SizeChangedLayoutNotifier(
        child: KeyedSubtree(
          key: _measurementKey,
          child: widget.child,
        ),
      ),
    );
  }
}

class _ScrollToBottomButton extends ConsumerWidget {
  const _ScrollToBottomButton({required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final group = ref.watch(currentGroupProvider);
    final id = group?.id;
    final hasResult = id != null &&
        group?.backendId == localAgentBackendId &&
        ref
            .watch(chatReadingPositionProvider)
            .hasNewResult(id, ref.watch(messagesProvider));
    final colors = AppThemeSpec.of(context);
    return Badge(
      key: const ValueKey('chat-new-result-indicator'),
      isLabelVisible: hasResult,
      backgroundColor: colors.workflowRunning,
      alignment: const AlignmentDirectional(0.78, -0.78),
      smallSize: 9,
      child: Material(
        key: const ValueKey('scroll-to-bottom-button-shell'),
        shape: const CircleBorder(),
        clipBehavior: Clip.antiAlias,
        color: colors.paper,
        elevation: 2,
        child: AppToolbarButton(
          buttonKey: const ValueKey('scroll-to-bottom-button'),
          tooltip: hasResult ? '查看新回答' : '滑动到底部',
          onPressed: onPressed,
          icon: Icons.keyboard_arrow_down_rounded,
        ),
      ),
    );
  }
}
