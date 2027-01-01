import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../bootstrap/app_bootstrap_state.dart';
import '../providers/assistant_task_providers.dart';
import '../theme/app_control_style.dart';
import '../theme/app_layout.dart';
import '../theme/app_theme_context.dart';
import '../theme/app_theme_spec.dart';
import '../theme/app_spacing.dart';
import '../providers/chat_providers.dart';
import '../providers/chat_reading_position_providers.dart';
import '../providers/conversation_files_provider.dart';
import '../providers/pending_decision_providers.dart'
    show pendingDecisionHeightProvider;
import '../providers/personal_task_chat_delivery_provider.dart';
import '../providers/task_notifications.dart';
import '../widgets/animations/action_mark.dart';
import '../widgets/assistant_avatar.dart';
import '../widgets/assistant_settings_sheet.dart';
import '../widgets/assistant_tasks_panel.dart';
import '../widgets/chat_blocks/unified_turn_status_bar.dart';
import '../widgets/chat_message_list.dart';
import '../widgets/chat_message_list_skeleton.dart';
import '../widgets/chat_input.dart';
import '../widgets/interaction/pending_decisions.dart';
import '../widgets/chat_drawer.dart';
import '../widgets/chat_drawer_gestures.dart';
import '../widgets/chat_top_bar_button.dart';
import '../widgets/chat_top_navigation.dart';
import '../widgets/conversation_files_sheet.dart';
import '../widgets/debug/debug_test_case_sheet.dart';
import '../widgets/debug/streaming_trace_overlay_card.dart';
import '../widgets/debug/debug_turn_inspector_sheet.dart';
import '../widgets/shared/app_bottom_sheet.dart';
import '../widgets/shared/app_chat_icons.dart';
import '../widgets/task_notification_banner.dart';
import '../services/application/application_headless_inspector.dart';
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
  static _ChatPageState? _activeHostOverlayOwner;
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  bool _didScheduleBootstrapReadyLoad = false;
  bool _initialHistorySettled = false;
  bool _sidebarOpen = true;
  bool _openingAssistantSettings = false;
  VoidCallback? _releaseReaderSurface;
  late final AppLifecycleListener _noticeLifecycle;

  final _controlsOpacity = ValueNotifier<double>(1);
  late final _controls =
      Animation<double>.fromValueListenable(_controlsOpacity);
  bool _lastControlsFullyVisible = true;
  final _controlsFullyVisible = ValueNotifier<bool>(true);

  @override
  void initState() {
    super.initState();
    _controlsOpacity.addListener(_refreshAssistantAvatarVisibility);
    _activeHostOverlayOwner = this;
    ApplicationHeadlessInspector.registerHostOverlay(
      () => mounted ? Overlay.maybeOf(context) : null,
    );
    _noticeLifecycle = AppLifecycleListener(onResume: () {
      if (ref.read(isBootstrapReadyProvider)) {
        unawaited(_restoreTaskNotices());
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    _releaseReaderSurface?.call();
    _releaseReaderSurface = ref.read(chatReaderSurfaceProvider).attach(
          () =>
              mounted &&
              (route?.isCurrent ?? true) &&
              _controlsOpacity.value >= .999 &&
              _scaffoldKey.currentState?.isDrawerOpen != true &&
              !ref.read(isInitializingProvider),
        );
  }

  @override
  void dispose() {
    if (identical(_activeHostOverlayOwner, this)) {
      _activeHostOverlayOwner = null;
      ApplicationHeadlessInspector.registerHostOverlay(null);
    }
    _noticeLifecycle.dispose();
    _releaseReaderSurface?.call();
    _controlsOpacity.removeListener(_refreshAssistantAvatarVisibility);
    _controlsOpacity.dispose();
    _controlsFullyVisible.dispose();
    super.dispose();
  }

  void _openHistory() => _scaffoldKey.currentState?.openDrawer();

  void _refreshAssistantAvatarVisibility() {
    final next = _controlsOpacity.value >= .999;
    if (next == _lastControlsFullyVisible) return;
    _lastControlsFullyVisible = next;
    // The drawer changes opacity while mounting or unmounting its own subtree.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _controlsFullyVisible.value = _lastControlsFullyVisible;
    });
  }

  AssistantAvatarActivity _assistantActivity(int groupId) {
    final needsInput = ref.watch(activeAskUserQuestionMessageProvider
        .select((question) => question != null));
    if (needsInput) return AssistantAvatarActivity.needsInput;
    return ref.watch(chatSendStateForGroupProvider(groupId).select((state) {
      return switch ((state.phase, state.completedTurnId)) {
        (ChatSendPhase.idle, int()) => AssistantAvatarActivity.completed,
        (
          ChatSendPhase.preparing ||
              ChatSendPhase.executingTool ||
              ChatSendPhase.streamingResponse,
          _
        ) =>
          AssistantAvatarActivity.working,
        (
          ChatSendPhase.idle ||
              ChatSendPhase.queued ||
              ChatSendPhase.awaitingConfirmation,
          _
        ) =>
          AssistantAvatarActivity.idle,
      };
    }));
  }

  Future<void> _openAssistantSettings(int groupId) async {
    final store = ref.read(assistantProfileStoreProvider);
    if (store == null) return;
    await _openAssistantTaskSheet(
      groupId,
      (ownsSession) => showAssistantSettingsSheet(
        context,
        store: store,
        canWrite: ownsSession,
      ),
    );
  }

  Future<void> _openAssistantTasks(int groupId) async {
    await _openAssistantTaskSheet(
      groupId,
      (_) => showAssistantTasksPanel(context),
    );
  }

  Future<void> _openAssistantTaskSheet(
    int groupId,
    Future<int?> Function(bool Function() ownsSession) openSheet,
  ) async {
    final origin = ModalRoute.of(context);
    bool ownsSession() =>
        mounted &&
        ref.read(currentGroupProvider)?.id == groupId &&
        ref.read(assistantHomeGroupIdProvider) == groupId;
    if (_openingAssistantSettings ||
        origin?.isCurrent == false ||
        !ownsSession()) {
      return;
    }
    _openingAssistantSettings = true;
    final messenger = ScaffoldMessenger.of(context);
    final editor = ref.read(textControllerProvider);
    final draft = editor.value;
    final focus = ref.read(focusNodeProvider);
    final platform = Theme.of(context).platform;
    final mobile =
        platform == TargetPlatform.android || platform == TargetPlatform.iOS;
    final restoreFocus =
        focus.hasFocus && (!mobile || View.of(context).viewInsets.bottom > 0);
    if (focus.hasFocus) focus.unfocus();
    bool sameSurface() => ownsSession() && (origin?.isCurrent ?? true);
    try {
      final taskId = await openSheet(ownsSession);
      if (taskId == null || !sameSurface()) return;
      if (await ref.read(assistantTaskNavigatorProvider).openTask(taskId)) {
        return;
      }
    } catch (_) {
      // Leave the assistant open if the task target is unavailable.
    } finally {
      _openingAssistantSettings = false;
      if (restoreFocus &&
          sameSurface() &&
          identical(ref.read(textControllerProvider), editor) &&
          editor.text == draft.text) {
        if (draft.selection.isValid) editor.selection = draft.selection;
        focus.requestFocus();
      }
    }
    if (sameSurface() && messenger.mounted) {
      messenger.showSnackBar(const SnackBar(
        content: Text('暂时无法打开任务'),
        behavior: SnackBarBehavior.floating,
      ));
    }
  }

  Future<void> _restoreTaskNotices() async {
    await ref.read(inAppTaskNoticesProvider.notifier).reconcile();
    if (!mounted) return;
    await ref.read(personalTaskChatDeliveryProvider).restoreRecentResults();
  }

  Future<void> _openNotification(int groupId) async {
    if (!mounted) return;
    final group = await ref.read(databaseProvider).getGroupById(groupId);
    if (!mounted || group == null) return;
    // Only local tasks generate notifications. A stale reference may open an
    // unavailable catalog entry for explanation, never an external connection.
    if (!group.isLocal &&
        ref.read(sessionAvailabilityProvider(group)) ==
            ChatBackendAvailability.ready) {
      return;
    }
    Navigator.of(context).popUntil((route) => route.isFirst);
    if (group.isLocal) {
      ref.read(chatReadingPositionProvider).save(groupId, null);
    }
    await ref.read(chatControllerProvider).selectGroup(group);
    if (mounted && ref.read(currentGroupProvider)?.id == groupId) {
      ref.read(scrollToLatestRequestProvider.notifier).state++;
    }
  }

  @override
  Widget build(BuildContext context) {
    final bootstrapState = ref.watch(appBootstrapStateProvider);
    final isBootstrapReady = bootstrapState.isReady;
    final isInitializing = ref.watch(isInitializingProvider);
    final isLoadingMore = ref.watch(isLoadingMoreProvider);
    final wide = MediaQuery.sizeOf(context).width >= AppLayout.expandedMinWidth;
    final showingDecisions = ref.watch(pendingDecisionExpandedProvider);
    final selectedGroup = ref.watch(currentGroupProvider);
    final selectedGroupId = selectedGroup?.id;
    final isAssistantHome = selectedGroupId != null &&
        selectedGroup?.isLocal == true &&
        selectedGroupId == ref.watch(assistantHomeGroupIdProvider);
    final assistantActivity = isAssistantHome
        ? _assistantActivity(selectedGroupId)
        : AssistantAvatarActivity.idle;
    final baseReactToAssistantActivity = isAssistantHome &&
        isBootstrapReady &&
        !isInitializing &&
        ref.watch(chatReaderForegroundProvider) &&
        ModalRoute.isCurrentOf(context) != false;
    if (isAssistantHome) {
      ref.listen(modelPickerRequestProvider(selectedGroupId), (_, __) {
        unawaited(_openAssistantSettings(selectedGroupId));
      });
    }
    final groupWithFiles = !isInitializing &&
            selectedGroupId != null &&
            selectedGroup?.isLocal == true &&
            ref.watch(conversationFilesProvider(selectedGroupId).select(
              (files) => files.valueOrNull?.isNotEmpty ?? false,
            ))
        ? selectedGroupId
        : null;
    final unavailable = selectedGroup == null
        ? null
        : ref
            .watch(sessionAvailabilityProvider(selectedGroup))
            .unavailableReason;
    final unavailableWithoutHistory = unavailable != null &&
        ref.watch(messagesProvider.select((messages) => messages.isEmpty));
    final backendSessionError = selectedGroupId == null
        ? null
        : ref.watch(chatBackendSessionErrorProvider(selectedGroupId));
    final traceOverlayState = kDebugMode
        ? ref.watch(streamingTraceOverlayControllerProvider)
        : null;
    // Trace entries can arrive for every tool chunk. Keep recording them
    // without rebuilding the entire page while the inspector is closed.
    final traceSnapshot = kDebugMode && traceOverlayState?.isVisible == true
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
      _initialHistorySettled = !isInitializing;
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
        if (mounted) await _restoreTaskNotices();
      });
    }

    if (kDebugMode) {
      ref.listen(streamingTraceSnapshotProvider, (previous, next) {
        if (next == null) {
          ref
              .read(streamingTraceOverlayControllerProvider.notifier)
              .closeIfAnchorDisappeared();
        }
      });
    }

    final isDarkTheme = Theme.of(context).brightness == Brightness.dark;
    final page = AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness:
            isDarkTheme ? Brightness.light : Brightness.dark,
        statusBarBrightness: isDarkTheme ? Brightness.dark : Brightness.light,
      ),
      child: Scaffold(
        key: _scaffoldKey,
        drawerEdgeDragWidth: 40,
        drawer: wide
            ? null
            : ChatDrawerPresence(
                controlsOpacity: _controlsOpacity, child: const ChatDrawer()),
        onDrawerChanged: (opened) {
          if (opened) FocusManager.instance.primaryFocus?.unfocus();
        },
        body: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (wide && _sidebarOpen)
            const SizedBox(width: 310, child: ChatDrawer(persistent: true)),
          Expanded(
              key: const ValueKey('chat-content'),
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
                              if (bootstrapState.phase ==
                                  AppBootstrapPhase.failed)
                                const Center(child: Text('会话初始化失败，请重新打开应用'))
                              else if (unavailableWithoutHistory)
                                Center(
                                  child: _UnavailableSession(
                                    reason: unavailable,
                                    onNew: chatController.createLocalGroup,
                                  ),
                                )
                              else if (isBootstrapReady &&
                                  _initialHistorySettled)
                                ChatHistorySwipe(
                                  onOpen: wide ? null : _openHistory,
                                  child: ChatMessageList(
                                    isAssistantHome: isAssistantHome,
                                  ),
                                )
                              else
                                const ChatMessageListSkeleton(),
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
                          child: FadeTransition(
                            key: const ValueKey('chat-dock-visibility'),
                            opacity: _controls,
                            child: Stack(
                              clipBehavior: Clip.none,
                              children: [
                                Padding(
                                  padding: const EdgeInsets.only(
                                    top: _floatingBottomControlsReservedTop,
                                  ),
                                  child: _MeasuredBottomOverlayHost(
                                    child: SizedBox(
                                        width: double.infinity,
                                        child: Stack(
                                          alignment: Alignment.bottomCenter,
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
                                                  if (unavailable != null &&
                                                      !unavailableWithoutHistory)
                                                    _UnavailableSession(
                                                      reason: unavailable,
                                                      onNew: chatController
                                                          .createLocalGroup,
                                                    )
                                                  else if (unavailable ==
                                                          null &&
                                                      backendSessionError !=
                                                          null)
                                                    TextButton.icon(
                                                      onPressed: chatController
                                                          .loadMessages,
                                                      icon: const Icon(
                                                          LucideIcons.refreshCw),
                                                      label: Text(
                                                          backendSessionError),
                                                    ),
                                                  Flexible(
                                                      child: Visibility(
                                                    visible: !showingDecisions,
                                                    maintainSize: true,
                                                    maintainState: true,
                                                    maintainAnimation: true,
                                                    child: ConstrainedBox(
                                                      constraints:
                                                          const BoxConstraints(
                                                              maxWidth: kIsWeb
                                                                  ? AppLayout
                                                                      .chatReadingWebMaxWidth
                                                                  : AppLayout
                                                                      .chatReadingMaxWidth),
                                                      child: const ChatInput(),
                                                    ),
                                                  )),
                                                ],
                                              ),
                                            ),
                                          ],
                                        )),
                                  ),
                                ),
                                if (!showingDecisions &&
                                    ((activeTurnStatus != null &&
                                            activeTurnStatus.allowFloating &&
                                            shouldShowFloatingActiveStatus) ||
                                        shouldShowScrollToBottomButton))
                                  Positioned(
                                    left: 0,
                                    right: 0,
                                    top: _floatingBottomControlsOverlap,
                                    child: Center(
                                        child: ConstrainedBox(
                                            constraints: const BoxConstraints(
                                                maxWidth: kIsWeb
                                                    ? AppLayout
                                                        .chatReadingWebMaxWidth
                                                    : AppLayout
                                                        .chatReadingMaxWidth),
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
                                                  if (activeTurnStatus !=
                                                          null &&
                                                      activeTurnStatus
                                                          .allowFloating &&
                                                      shouldShowFloatingActiveStatus)
                                                    Expanded(
                                                      child: IgnorePointer(
                                                        child: Align(
                                                          alignment: Alignment
                                                              .centerLeft,
                                                          child: ConstrainedBox(
                                                            constraints:
                                                                const BoxConstraints(
                                                              maxWidth: 320,
                                                            ),
                                                            child: Transform
                                                                .translate(
                                                              offset:
                                                                  const Offset(
                                                                      0, -2),
                                                              child:
                                                                  KeyedSubtree(
                                                                key:
                                                                    const ValueKey(
                                                                  'floating-turn-status-bar',
                                                                ),
                                                                child:
                                                                    UnifiedTurnStatusBar(
                                                                  status:
                                                                      activeTurnStatus,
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
                                                        if (!scrollController
                                                            .hasClients) {
                                                          return;
                                                        }
                                                        ref
                                                            .read(
                                                                scrollToLatestRequestProvider
                                                                    .notifier)
                                                            .state++;
                                                        if (selectedGroupId !=
                                                            null) {
                                                          ref
                                                              .read(
                                                                  chatReadingPositionProvider)
                                                              .save(
                                                                  selectedGroupId,
                                                                  null);
                                                        }
                                                      },
                                                    ),
                                                ],
                                              ),
                                            ))),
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
                      child: FadeTransition(
                        key: const ValueKey('chat-navigation-visibility'),
                        opacity: _controls,
                        child: ValueListenableBuilder<bool>(
                          valueListenable: _controlsFullyVisible,
                          builder: (context, controlsFullyVisible, _) =>
                              ChatTopNavigation(
                            scrollController: scrollController,
                            onMenuPressed: () {
                              if (wide) {
                                setState(() => _sidebarOpen = !_sidebarOpen);
                              } else {
                                _openHistory();
                              }
                            },
                            onNewChatPressed: wide && _sidebarOpen
                                ? null
                                : ref
                                    .read(chatControllerProvider)
                                    .createNewGroup,
                            onAssistantTasksPressed: isAssistantHome
                                ? () => _openAssistantTasks(selectedGroupId)
                                : null,
                            onAssistantSettingsPressed: isAssistantHome
                                ? () => _openAssistantSettings(selectedGroupId)
                                : null,
                            assistantActivity: assistantActivity,
                            reactToAssistantActivity:
                                baseReactToAssistantActivity &&
                                    controlsFullyVisible,
                            onConversationFilesPressed: groupWithFiles == null
                                ? null
                                : () => showConversationFiles(
                                    context, groupWithFiles),
                            onDebugCasesPressed: kDebugMode
                                ? () => _showDebugTestCases(context)
                                : null,
                            onDebugInspectorPressed: kDebugMode
                                ? () => _showDebugTurnInspector(context)
                                : null,
                            onDebugInspectorLongPressed: kDebugMode
                                ? () => ref
                                    .read(
                                        streamingTraceOverlayControllerProvider
                                            .notifier)
                                    .show(
                                      anchorId: 'debug-turn-inspector-button',
                                      hasActiveTrace: ref.read(
                                              streamingTraceSnapshotProvider) !=
                                          null,
                                    )
                                : null,
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (isLoadingMore && _initialHistorySettled)
                    Positioned(
                      top: MediaQuery.paddingOf(context).top + kToolbarHeight,
                      left: 0,
                      right: 0,
                      child: IgnorePointer(
                        child: FadeTransition(
                          opacity: _controls,
                          child: const Center(child: _HistoryProgress()),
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
                  FadeTransition(
                    opacity: _controls,
                    child:
                        PendingDecisionPanel(controlsOpacity: _controlsOpacity),
                  ),
                  if (isBootstrapReady)
                    Positioned(
                      top: MediaQuery.paddingOf(context).top + spacing.xs,
                      left: spacing.md,
                      right: spacing.md,
                      child: TaskNotificationBanner(
                          controlsOpacity: _controlsOpacity),
                    ),
                ],
              )),
        ]),
      ),
    );
    final isMac = Theme.of(context).platform == TargetPlatform.macOS;
    return _ChatNoticeClearance(
      showingDecisions: showingDecisions,
      child: CallbackShortcuts(
        bindings: {
          SingleActivator(
            LogicalKeyboardKey.keyN,
            meta: isMac,
            control: !isMac,
          ): () {
            if (isBootstrapReady) {
              unawaited(ref.read(chatControllerProvider).createNewGroup());
            }
          },
          SingleActivator(
            LogicalKeyboardKey.keyK,
            meta: isMac,
            control: !isMac,
          ): () {
            if (wide) {
              if (!_sidebarOpen) setState(() => _sidebarOpen = true);
            } else {
              _openHistory();
            }
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) {
                ref.read(drawerSearchRequestProvider.notifier).state++;
              }
            });
          },
          SingleActivator(
            LogicalKeyboardKey.backslash,
            meta: isMac,
            control: !isMac,
          ): () {
            if (wide) {
              setState(() => _sidebarOpen = !_sidebarOpen);
            } else if (_scaffoldKey.currentState?.isDrawerOpen == true) {
              _scaffoldKey.currentState?.closeDrawer();
            } else {
              _openHistory();
            }
          },
        },
        child: Focus(autofocus: true, child: page),
      ),
    );
  }

  Future<void> _showDebugTestCases(BuildContext context) async {
    final groupId = ref.read(currentGroupProvider)?.id;
    final editor = ref.read(textControllerProvider);
    bool isCurrent() =>
        mounted &&
        groupId == ref.read(currentGroupProvider)?.id &&
        identical(editor, ref.read(textControllerProvider));
    final library = await ref.read(debugTestCaseLibraryProvider.future);
    if (!context.mounted ||
        !isCurrent() ||
        ModalRoute.isCurrentOf(context) == false) {
      return;
    }

    await showAppBottomSheet<void>(
      context: context,
      mode: AppBottomSheetMode.fixed80,
      body: Builder(builder: (sheet) {
        bool closePicker() {
          if (!sheet.mounted || ModalRoute.isCurrentOf(sheet) != true) {
            return false;
          }
          Navigator.of(sheet).pop();
          return isCurrent();
        }

        void showStatus(String? message) {
          if (!closePicker()) return;
          final state = ref.read(chatSendStateProvider);
          if (state.phase != ChatSendPhase.idle || state.isGenerating) return;
          ref.read(selectedChatSendNotifierProvider).setStatusText(message);
        }

        return DebugTestCaseSheet(
          cases: library.allCases,
          onShowIdleStatus: () => showStatus(_debugIdleStatusText),
          onClearIdleStatus: () => showStatus(null),
          onSelected: (item) {
            if (!closePicker()) return;
            editor.value = TextEditingValue(
              text: item.prompt,
              selection: TextSelection.collapsed(offset: item.prompt.length),
            );
            ref.read(focusNodeProvider).requestFocus();
          },
        );
      }),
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
    if (!context.mounted ||
        !mounted ||
        ref.read(currentGroupProvider)?.id != groupId ||
        ModalRoute.isCurrentOf(context) == false) {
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

/// The dock lives in the body, so the Scaffold only accounts for the keyboard.
class _ChatNoticeClearance extends ConsumerWidget {
  const _ChatNoticeClearance({
    required this.showingDecisions,
    required this.child,
  });

  final bool showingDecisions;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final gap = context.appThemeSpec.core.spacing;
    final inset = MediaQuery.paddingOf(context).bottom;
    final viewportHeight = MediaQuery.sizeOf(context).height -
        MediaQuery.viewInsetsOf(context).bottom;
    final overlayHeight = showingDecisions
        ? ref.watch(pendingDecisionHeightProvider)
        : ref.watch(chatBottomOverlayHeightProvider) +
            _floatingBottomControlsReservedTop +
            _MeasuredBottomOverlayHostState._timelineOverlapAllowance;
    final margin = (theme.snackBarTheme.insetPadding ??
            EdgeInsets.fromLTRB(gap.lg, gap.xxs, gap.lg, gap.lg))
        .resolve(Directionality.of(context));
    // Keep room for a wrapped notice in a short viewport.
    final noticeRoom = MediaQuery.textScalerOf(context).scale(76);
    final clearance = (margin.bottom + math.max(0, overlayHeight - inset))
        .clamp(0.0, math.max(0, viewportHeight - inset - noticeRoom))
        .toDouble();
    return Theme(
      data: theme.copyWith(
        snackBarTheme: theme.snackBarTheme
            .copyWith(insetPadding: margin.copyWith(bottom: clearance)),
      ),
      child: child,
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

/// Preserve the old conversation and draft. Starting over is an explicit action.
class _UnavailableSession extends StatelessWidget {
  const _UnavailableSession({required this.reason, required this.onNew});
  final String reason;
  final VoidCallback onNew;

  @override
  Widget build(BuildContext context) {
    final spacing = context.appThemeSpec.core.spacing;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: spacing.md),
      child: Wrap(
        alignment: WrapAlignment.center,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: spacing.xs,
        children: [
          Semantics(
            liveRegion: true,
            child: Text(reason,
                style: context.uiType(14), textAlign: TextAlign.center),
          ),
          TextButton(
            onPressed: onNew,
            style: TextButton.styleFrom(minimumSize: const Size(44, 44)),
            child: const Text('新建本地对话'),
          ),
        ],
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
        group?.isLocal == true &&
        (ref.watch(unreadConversationResultIdProvider(id)) != null ||
            ref
                .watch(chatReadingPositionProvider)
                .hasNewResult(id, ref.watch(messagesProvider)));
    final colors = AppThemeSpec.of(context);
    return Badge(
      key: const ValueKey('chat-new-result-indicator'),
      isLabelVisible: hasResult,
      backgroundColor: colors.workflowRunning,
      alignment: const AlignmentDirectional(0.78, -0.78),
      smallSize: 9,
      child: ChatTopBarButton(
        shellKey: const ValueKey('scroll-to-bottom-button-shell'),
        buttonKey: const ValueKey('scroll-to-bottom-button'),
        tooltip: hasResult ? '查看新回答' : AppChatIcon.latest.label,
        action: AppChatIcon.latest,
        nativeGlass: ref.watch(chatNavigationGlassProvider).valueOrNull == true,
        onPressed: onPressed,
      ),
    );
  }
}

/// One indicator for both paging directions, outside the scrolling rows.
class _HistoryProgress extends StatelessWidget {
  const _HistoryProgress();

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    return Semantics(
      liveRegion: true,
      label: '正在加载消息',
      excludeSemantics: true,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: spec.paper,
          borderRadius: BorderRadius.circular(spec.core.radius.pill),
          border: Border.all(color: spec.divider),
        ),
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: gap.sm, vertical: gap.xxs),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const ActionMark(
                  glyph: ActionGlyph.history, running: true, size: 16),
              SizedBox(width: gap.xxs),
              Text('正在加载消息', style: context.captionStyle),
            ],
          ),
        ),
      ),
    );
  }
}
