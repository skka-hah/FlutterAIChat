import 'dart:async';

import 'package:ai_chat/controllers/chat_branch_controller.dart';
import 'package:ai_chat/models/chat/active_turn_status_presentation.dart';
import 'package:ai_chat/models/chat/assistant_turn_block.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/llm/llm_provider_config.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/models/tool/tool_invocation.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/pages/model_management_page.dart';
import 'package:ai_chat/providers/assistant_task_providers.dart';
import 'package:ai_chat/providers/chat_model_selection_provider.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/providers/chat_reading_position_providers.dart';
import 'package:ai_chat/providers/model_recommendation_provider.dart';
import 'package:ai_chat/providers/pending_decision_providers.dart';
import 'package:ai_chat/theme/app_control_style.dart';
import 'package:ai_chat/theme/app_theme_context.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/answer_ui/host_answer_ui_engine.dart';
import 'package:ai_chat/services/chat_block_builder.dart';
import 'package:ai_chat/services/presentation/turn_presentation_policy.dart';
import 'package:ai_chat/widgets/answer_ui/answer_ui_markdown_bridge.dart';
import 'package:ai_chat/theme/app_spacing.dart';
import 'package:ai_chat/widgets/chat_empty_state.dart';
import 'package:ai_chat/widgets/confirm_dialog.dart';
import 'package:ai_chat/widgets/chat_timeline/chat_branch_sheet.dart';
import 'package:ai_chat/widgets/chat_timeline/chat_timeline_item.dart';
import 'package:ai_chat/widgets/chat_timeline/chat_timeline_row.dart';
import 'package:ai_chat/widgets/chat_timeline/history_viewport.dart';
import 'package:ai_chat/widgets/chat_timeline/message_draft_actions.dart';
import 'package:ai_chat/widgets/shared/app_menu.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderSliverList;
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

enum _MessageAction { copy, edit, branch, delete }

final _emptyStateRequiresModelSetupProvider =
    FutureProvider.autoDispose<bool>((ref) async {
  final AppSettingsRepository repository;
  try {
    repository = ref.watch(appSettingsRepositoryProvider);
  } on UnimplementedError {
    return false;
  }
  // Re-evaluate when model selection changes (e.g. after returning from model
  // management) without triggering a redundant rebuild on initial AsyncLoading.
  ref.listen(chatModelSelectionProvider, (previous, next) {
    if (previous is AsyncData && next != previous) {
      ref.invalidateSelf();
    }
  });
  final providers = await repository.getProviders();
  final selection = await repository.getSelectionState();
  if (providers.isEmpty) {
    return true;
  }
  final selectedProviderId = selection.selectedProviderId;
  final selectedModelId = selection.selectedModelId;

  LlmProviderConfig? provider;
  if (selectedProviderId != null) {
    for (final item in providers) {
      if (item.id == selectedProviderId) {
        provider = item;
        break;
      }
    }
  }
  provider ??= providers.first;
  if (provider.models.isEmpty || selectedModelId == null) {
    return true;
  }
  for (final model in provider.models) {
    if (model.id == selectedModelId) {
      return false;
    }
  }
  return true;
});

class ChatMessageList extends ConsumerStatefulWidget {
  const ChatMessageList({
    super.key,
    this.onLongPressRunningTail,
    this.isAssistantHome = false,
  });

  final VoidCallback? onLongPressRunningTail;

  /// Uses the assistant's starter when its conversation has no messages.
  final bool isAssistantHome;

  @override
  ConsumerState<ChatMessageList> createState() => _ChatMessageListState();
}

class _ChatMessageListState extends ConsumerState<ChatMessageList> {
  final ChatBlockBuilder _blockBuilder = ChatBlockBuilder();
  static const double _anchorThreshold = 100;
  static const double _scrollToBottomVisibilityThreshold = 56;
  static const double _floatingEnterViewportMargin = 12;
  static const double _floatingExitViewportMargin = 4;
  static const Duration _floatingVisibilityExitGrace =
      Duration(milliseconds: 180);
  static const double _ghostHeaderHeight = 56;
  Object? _historyLoad;
  bool _wasReadingHistory = false;
  final _historySliverKey = GlobalKey(debugLabel: 'history-sliver');
  HistoryDestination? _destination;
  List<ChatTimelineItem> _items = const [];
  // The coordinator fills in the database ID on the same message object.
  // Hold its first key weakly so persistence cannot replace a mounted bubble.
  final _liveUserRowKeys = Expando<String>();
  ChatHistoryTarget? _positioning;
  ChatHistoryTarget? _highlight;
  double _headerInset = 0;
  late final ScrollController _scrollController;
  late final AppLifecycleListener _readingLifecycle;
  final GlobalKey _activeStatusAnchorKey = GlobalKey(
    debugLabel: 'active-turn-status-anchor',
  );
  final GlobalKey _latestUserRowAnchorKey = GlobalKey(
    debugLabel: 'latest-user-row-anchor',
  );
  final GlobalKey _latestTimelineTailAnchorKey = GlobalKey(
    debugLabel: 'latest-timeline-tail-anchor',
  );
  Timer? _floatingVisibilityGraceTimer;
  bool _layoutSyncScheduled = false;
  bool _pendingEmptyInsetReset = false;
  bool _refreshBottomButton = false;
  ActiveTurnStatusPresentation? _inlineStatus;
  ({String key, double top})? _pendingPin;
  double? _minInsetForGrowth;
  bool _hasPositionedInitialHistory = false;
  int? _pendingInitialHistoryGroupId;
  List<ChatMessage>? _groupSwitchStaleMessages;
  String? _lastPinnedLatestUserStableKey;

  @override
  void initState() {
    super.initState();
    _scrollController = ref.read(scrollControllerProvider);
    _scrollController.addListener(_scrollListener);
    _readingLifecycle =
        AppLifecycleListener(onStateChange: _readingStateChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final state = WidgetsBinding.instance.lifecycleState;
      if (state != null) _readingStateChanged(state);
    });
  }

  @override
  void dispose() {
    _scrollController.removeListener(_scrollListener);
    _readingLifecycle.dispose();
    _floatingVisibilityGraceTimer?.cancel();
    super.dispose();
  }

  void _readingStateChanged(AppLifecycleState state) {
    ref.read(chatReaderForegroundProvider.notifier).state =
        state == AppLifecycleState.resumed ||
            state == AppLifecycleState.inactive;
    if (state != AppLifecycleState.resumed) return;
    final owner = ref.read(currentGroupProvider)?.id;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          owner != null &&
          ref.read(currentGroupProvider)?.id == owner) {
        _acknowledgeVisibleResult(owner);
      }
    });
  }

  void _acknowledgeVisibleResult(int groupId) {
    final reading = ref.read(chatReadingPositionProvider);
    if (!_hasPositionedInitialHistory ||
        !_scrollController.hasClients ||
        _scrollController.position.extentAfter >
            _scrollToBottomVisibilityThreshold ||
        ref.read(readingWindowProvider) != null ||
        ref.read(chatHistoryTargetProvider) != null ||
        reading.get(groupId) != null ||
        ref.read(isInitializingProvider) ||
        !ref.read(chatReaderForegroundProvider) ||
        ModalRoute.isCurrentOf(context) == false ||
        Scaffold.maybeOf(context)?.isDrawerOpen == true) {
      return;
    }
    final unread = ref.read(unreadConversationResultIdProvider(groupId));
    if (unread != null &&
        ref.read(messagesProvider).any((row) => row.id == unread)) {
      reading.acknowledgeResult(groupId, unread);
    }
  }

  void _stopScrollActivity() {
    if (_scrollController.hasClients &&
        _scrollController.position.isScrollingNotifier.value) {
      _scrollController.jumpTo(_scrollController.offset);
    }
  }

  void _scrollListener() {
    if (!_scrollController.hasClients) {
      return;
    }

    _pageAtEdge();

    _syncScrollToBottomButtonVisibility();
    _scheduleLayoutSync();
  }

  void _syncScrollToBottomButtonVisibility() {
    if (!_scrollController.hasClients) {
      return;
    }
    final distanceToBottom = _scrollController.position.extentAfter;
    final shouldShow = ref.read(readingWindowProvider) != null ||
        distanceToBottom > _scrollToBottomVisibilityThreshold;
    final notifier = ref.read(scrollToBottomButtonVisibleProvider.notifier);
    if (notifier.state == shouldShow) {
      return;
    }
    notifier.state = shouldShow;
  }

  void _pageAtEdge({double? overscroll}) {
    if (_historyLoad != null ||
        !_scrollController.hasClients ||
        ref.read(chatHistoryTargetProvider) != null) {
      return;
    }
    final window = ref.read(readingWindowProvider);
    final position = _scrollController.position;
    if (window != null &&
        position.extentAfter <= _anchorThreshold &&
        (overscroll == null || overscroll > 0)) {
      unawaited(_loadPage(newer: true));
    } else if (position.extentBefore <= _anchorThreshold &&
        (overscroll == null || overscroll < 0) &&
        (window?.hasOlder ?? ref.read<bool>(hasMoreMessagesProvider))) {
      unawaited(_loadPage(newer: false));
    }
  }

  Future<void> _loadPage({required bool newer}) async {
    final load = _historyLoad = Object();
    try {
      await ref.read(chatControllerProvider).loadMoreMessages(newer: newer);
      // Until layout consumes the new rows, the previous top edge is stale.
      if (mounted && identical(_historyLoad, load)) {
        await WidgetsBinding.instance.endOfFrame;
      }
    } finally {
      if (identical(_historyLoad, load)) {
        _historyLoad = null;
        // A drag can end while the page is in flight. Layout corrections
        // produce no synthetic scroll-end event to save the settled row.
        if (mounted &&
            _scrollController.hasClients &&
            !_scrollController.position.isScrollingNotifier.value) {
          _saveReadingPosition();
        }
      }
    }
  }

  int? _messageId(ChatTimelineItem item) =>
      item.userMessage?.id ??
      item.sourceMessage?.id ??
      item.boundaryMessage?.id;

  void _saveReadingPosition() {
    final group = ref.read(currentGroupProvider);
    if (group?.id == null ||
        group?.isLocal != true ||
        !_scrollController.hasClients ||
        !_hasPositionedInitialHistory ||
        _historyLoad != null ||
        ref.read(chatHistoryTargetProvider) != null ||
        ref.read(isInitializingProvider)) {
      return;
    }
    final reading = ref.read(chatReadingPositionProvider);
    final position = _scrollController.position;
    if (ref.read(readingWindowProvider) == null &&
        position.extentAfter <= _scrollToBottomVisibilityThreshold) {
      final groupId = group!.id!;
      reading.save(groupId, null);
      _acknowledgeVisibleResult(groupId);
      return;
    }
    final list = _historySliverKey.currentContext?.findRenderObject();
    if (list is! RenderSliverList || !list.attached) return;
    for (final row in HistoryViewport.rows(list, _headerInset)) {
      if (row.index >= _items.length ||
          row.bottom <= position.pixels + _headerInset) {
        continue;
      }
      final item = _items[row.index];
      final id = _messageId(item) ?? item.sourceMessages.firstOrNull?.id;
      if (id == null) continue;
      reading.save(group!.id!, id);
      return;
    }
  }

  void _reveal(ChatHistoryTarget target) {
    _positioning = target;
    final index =
        _items.indexWhere((item) => _messageId(item) == target.messageId);
    if (index >= 0 && !target.restoring) _highlight = target;
    _destination = (request: target, slot: index < 0 ? null : index + 1);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !identical(target, ref.read(chatHistoryTargetProvider)) ||
          ref.read(currentGroupProvider)?.id != target.groupId) {
        return;
      }
      ref.read(chatHistoryTargetProvider.notifier).state = null;
      _saveReadingPosition();
    });
  }

  void _showLatest() {
    if (!_scrollController.hasClients) return;
    _stopScrollActivity();
    _historyLoad = null;
    setState(() => _destination = (request: Object(), slot: null));
  }

  void _resetInitialHistoryPosition({
    int? pendingGroupId,
    List<ChatMessage>? staleMessages,
  }) {
    _destination = null;
    _hasPositionedInitialHistory = false;
    _pendingInitialHistoryGroupId = pendingGroupId;
    _groupSwitchStaleMessages = staleMessages;
  }

  void _resetLocalDynamicInsetState() {
    _lastPinnedLatestUserStableKey = null;
    _inlineStatus = null;
    _pendingPin = null;
    _minInsetForGrowth = null;
  }

  void _resetDynamicInsetProviders() {
    final pinnedNotifier =
        ref.read(pendingPinnedUserMessageStableKeyProvider.notifier);
    if (pinnedNotifier.state != null) {
      pinnedNotifier.state = null;
    }
    final insetNotifier =
        ref.read(chatMessageListExtraBottomInsetProvider.notifier);
    if (insetNotifier.state != 0) {
      insetNotifier.state = 0;
    }
    final buttonNotifier =
        ref.read(scrollToBottomButtonVisibleProvider.notifier);
    if (buttonNotifier.state) {
      buttonNotifier.state = false;
    }
  }

  void _resetDynamicInsetState() {
    _resetLocalDynamicInsetState();
    _resetDynamicInsetProviders();
  }

  void _scheduleEmptyDynamicInsetReset() {
    _resetLocalDynamicInsetState();
    final needsReset =
        ref.read(pendingPinnedUserMessageStableKeyProvider) != null ||
            ref.read(chatMessageListExtraBottomInsetProvider) != 0 ||
            ref.read(scrollToBottomButtonVisibleProvider);
    if (!needsReset || _pendingEmptyInsetReset) {
      return;
    }
    _pendingEmptyInsetReset = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pendingEmptyInsetReset = false;
      if (!mounted) return;
      if (ref.read(visibleMessagesProvider).isEmpty && _items.isEmpty) {
        _resetDynamicInsetProviders();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<ChatGroup?>(currentGroupProvider, (previous, next) {
      if (previous?.id != next?.id) {
        _highlight = null;
        _historyLoad = null;
        _resetDynamicInsetState();
        _resetInitialHistoryPosition(
          pendingGroupId: next?.id,
          staleMessages: ref.read(visibleMessagesProvider),
        );
        // A cached session may replace the rows without detaching the list.
        // Stop the old fling before the newly selected history is painted.
        if (previous?.id != null) _stopScrollActivity();
      }
    });

    ref.listen(scrollToLatestRequestProvider, (_, __) => _showLatest());
    ref.listen(pendingPinnedUserMessageStableKeyProvider, (_, key) {
      // A newly sent question belongs at the live tail. Background updates
      // alone never pull a reader away from a historical page.
      if (key != null && _wasReadingHistory) _showLatest();
    });
    final window = ref.watch(readingWindowProvider);
    final returningToLatest = _wasReadingHistory && window == null;
    _wasReadingHistory = window != null;
    final messages = ref.watch(visibleMessagesProvider);
    final timelineProjection = ref.watch(visibleTimelineProjectionProvider);
    final activeTurnStatus = ref.watch(activeTurnStatusPresentationProvider);
    final shouldFloatActiveStatus =
        ref.watch(activeTurnStatusFloatingVisibilityProvider);
    final bottomOverlayHeight = ref.watch(pendingDecisionExpandedProvider)
        ? ref.watch(pendingDecisionHeightProvider)
        : ref.watch(chatBottomOverlayHeightProvider);
    final extraBottomInset = ref.watch(chatMessageListExtraBottomInsetProvider);
    final pendingPinnedUserStableKey =
        ref.watch(pendingPinnedUserMessageStableKeyProvider);
    final sendPhase = ref.watch(sendPhaseProvider);
    final spacing = Theme.of(context).extension<AppSpacing>()!;
    final topPinnedTargetInset =
        _ghostHeaderHeight + spacing.xxs + MediaQuery.of(context).padding.top;
    final minBottomInset = bottomOverlayHeight > 0
        ? bottomOverlayHeight + spacing.lg
        : spacing.xl * 4.2;
    final bottomTimelineInset = minBottomInset + extraBottomInset;

    final timelineItems = _buildTimelineItems(
      messages,
      timelineProjection.assistantBlocks,
      window == null ? activeTurnStatus : null,
      hideInlineActiveStatus: shouldFloatActiveStatus,
    );
    final group = ref.watch(currentGroupProvider);
    final latestUserStableKey =
        timelineItems.lastOrNull?.type == ChatTimelineItemType.userBubble
            ? _buildUserItemKey(timelineItems.last.userMessage!)
            : null;
    final itemCount = timelineItems.length + 1;
    // Maps each child's ValueKey to its index so the SliverList can relocate
    // (and reuse) a kept-alive child whose index shifted between builds — e.g.
    // the streaming assistant tail when earlier history is prepended.
    //
    // findChildIndexCallback resolves an element by key, so a duplicated key
    // would make the sliver reuse the wrong element and corrupt child ordering
    // (RenderSliverMultiBoxAdaptor child-integrity assertion). Stable keys are
    // expected to be unique, but we degrade safely if they are not: any key
    // that collides is dropped from the lookup so the callback returns null for
    // it and the sliver falls back to default index reconciliation.
    final childIndexByKey = <String, int>{
      'chat-message-list-load-older-slot': 0,
    };
    final collidingChildKeys = <String>{};
    for (var index = 0; index < timelineItems.length; index += 1) {
      final key = 'timeline-block-${timelineItems[index].stableKey}';
      if (childIndexByKey.containsKey(key)) {
        collidingChildKeys.add(key);
      } else {
        childIndexByKey[key] = index + 1;
      }
    }
    for (final key in collidingChildKeys) {
      childIndexByKey.remove(key);
    }
    final currentGroupId = ref.read(currentGroupProvider)?.id;
    final previousItems = _items;
    _items = timelineItems;
    _headerInset = topPinnedTargetInset;
    final target = ref.watch(chatHistoryTargetProvider);
    if (target != null &&
        target.ready &&
        target.groupId == currentGroupId &&
        !identical(_positioning, target)) {
      _reveal(target);
    }

    final pinningSend = latestUserStableKey != null &&
        latestUserStableKey == pendingPinnedUserStableKey &&
        sendPhase == ChatSendPhase.preparing &&
        latestUserStableKey != _lastPinnedLatestUserStableKey;
    // A new draft has no previous row. Only the coordinator's explicit pin
    // distinguishes its first send from a saved conversation opening.
    final firstSend =
        pinningSend && previousItems.isEmpty && timelineItems.length == 1;
    final appended = previousItems.isNotEmpty &&
        _hasPositionedInitialHistory &&
        timelineItems.length > previousItems.length &&
        timelineItems[previousItems.length - 1].stableKey ==
            previousItems.last.stableKey &&
        previousItems.last.stableKey != timelineItems.last.stableKey;
    var hasNewItems = _historyLoad == null &&
        window == null &&
        !returningToLatest &&
        target == null &&
        (firstSend || appended);
    if (hasNewItems) {
      // The sliver delegate can mount a previously offscreen row long after
      // this frame. A late mount should show the finished message directly.
      WidgetsBinding.instance.addPostFrameCallback((_) => hasNewItems = false);
    }
    final isWaitingForGroupMessageBatch =
        _pendingInitialHistoryGroupId == currentGroupId &&
            identical(messages, _groupSwitchStaleMessages);
    if (_pendingInitialHistoryGroupId != null &&
        _pendingInitialHistoryGroupId != currentGroupId) {
      _pendingInitialHistoryGroupId = null;
      _groupSwitchStaleMessages = null;
    }

    if (timelineItems.isNotEmpty &&
        (target == null || target.ready) &&
        !_hasPositionedInitialHistory &&
        !isWaitingForGroupMessageBatch) {
      _hasPositionedInitialHistory = true;
      _pendingInitialHistoryGroupId = null;
      _groupSwitchStaleMessages = null;
      // A live reply can be the first batch after a draft gets its group ID.
      // Consume that batch now so finishing the reply cannot move the reader.
      if (sendPhase == ChatSendPhase.idle && target == null) {
        _destination = (request: Object(), slot: null);
      }
    }

    // A scroll can queue a measurement before this build. Replace the whole
    // set of pending work so a completed turn cannot leave a stale anchor.
    _inlineStatus = messages.isEmpty ? null : activeTurnStatus;
    _pendingPin = pinningSend
        ? (key: latestUserStableKey, top: topPinnedTargetInset)
        : null;
    _minInsetForGrowth = extraBottomInset > 0 &&
            timelineItems.isNotEmpty &&
            latestUserStableKey == null
        ? minBottomInset
        : null;
    _scheduleLayoutSync(metricsChanged: true);

    if (messages.isEmpty && timelineItems.isEmpty) {
      _resetInitialHistoryPosition();
      _scheduleEmptyDynamicInsetReset();
      AppSettingsRepository? repository;
      if (group == null || group.isLocal) {
        try {
          repository = ref.read(appSettingsRepositoryProvider);
        } on UnimplementedError {
          repository = null;
        }
      }
      final textController = ref.watch(textControllerProvider);
      final document = ref.watch(composerDocumentControllerProvider);
      ref.watch(composerAttachmentsProvider.select((photos) => photos.isEmpty));
      final draft = MessageDraftActions(context, ref);
      final assistantName = widget.isAssistantHome
          ? ref.watch(assistantDisplayNameProvider)
          : null;
      final welcomeInsets = EdgeInsets.only(
        top: topPinnedTargetInset,
        bottom: minBottomInset,
      );
      final starters = ListenableBuilder(
        listenable: Listenable.merge([textController, document]),
        builder: (context, _) => ChatEmptyState(
          key: ObjectKey(textController),
          insets: welcomeInsets,
          assistantName: assistantName,
          // Sending clears the editor before the first row reaches the list.
          onSuggestionSelected: sendPhase != ChatSendPhase.idle ||
                  draft.hasDraft
              ? null
              : (prompt) {
                  // A send or session switch can win the race with a tap.
                  if (ref.read(sendPhaseProvider) == ChatSendPhase.idle &&
                      identical(
                          textController, ref.read(textControllerProvider))) {
                    draft.start(prompt);
                  }
                },
        ),
      );
      if (repository == null) return starters;
      final requiresSetup =
          ref.watch(_emptyStateRequiresModelSetupProvider).valueOrNull == true;
      if (!requiresSetup) return starters;
      return ChatEmptyState(
        insets: welcomeInsets,
        showModelSetupCallout: true,
        onConfigureModel: () async {
          await Navigator.of(context).push(
            MaterialPageRoute(
              builder: (_) => ModelManagementPage(
                repository: repository!,
                recommendations:
                    ref.read(modelRecommendationControllerProvider),
              ),
            ),
          );
          if (!mounted) return;
          ref.invalidate(chatModelSelectionProvider);
          ref.invalidate(_emptyStateRequiresModelSetupProvider);
        },
      );
    }

    return NotificationListener<SizeChangedLayoutNotification>(
      onNotification: (_) {
        _scheduleLayoutSync(metricsChanged: true);
        return false;
      },
      child: NotificationListener<ScrollNotification>(
        onNotification: (notification) {
          if (notification.depth != 0) return false;
          if (notification is ScrollEndNotification) _saveReadingPosition();
          if (notification is OverscrollNotification) {
            _pageAtEdge(overscroll: notification.overscroll);
          }
          return false;
        },
        child: CustomScrollView(
          controller: _scrollController,
          physics: const ClampingScrollPhysics(
              parent: AlwaysScrollableScrollPhysics()),
          slivers: [
            HistoryViewport(
                groupId: currentGroupId,
                rowKeys: [for (final item in timelineItems) item.stableKey],
                destination: _destination,
                followResizes: window == null &&
                    sendPhase == ChatSendPhase.idle &&
                    activeTurnStatus == null &&
                    extraBottomInset == 0 &&
                    target == null,
                sliver: SliverPadding(
                  padding: EdgeInsets.fromLTRB(
                    spacing.sm,
                    topPinnedTargetInset,
                    spacing.sm,
                    bottomTimelineInset,
                  ),
                  sliver: SliverList(
                    key: _historySliverKey,
                    delegate: SliverChildBuilderDelegate(
                      (context, index) {
                        if (index == 0) {
                          // HistoryViewport reserves slot zero. Pagination
                          // availability alone does not mean a request is active.
                          return const SizedBox.shrink(
                            key: ValueKey('chat-message-list-load-older-slot'),
                          );
                        }

                        final timelineIndex = index - 1;
                        final item = timelineItems[timelineIndex];
                        final isLastItem =
                            timelineIndex == timelineItems.length - 1;
                        final shouldAnimate = hasNewItems && isLastItem;

                        final highlight = _highlight;
                        final row = _buildRowWithOptionalAnchor(
                          item: item,
                          child: ChatTimelineRow(
                            item: item,
                            blockBuilder: _blockBuilder,
                            currentGroupId: currentGroupId,
                            onLongPressMessage: _showMessageOptionMenu,
                            shouldAnimate: shouldAnimate,
                            onActiveStatusLayoutChanged: _scheduleLayoutSync,
                          ),
                        );
                        // Moving a sliver child also builds a replacement at
                        // its old index. Only mount selection and WebViews for
                        // rows the sliver actually lays out, including cache.
                        return LayoutBuilder(
                            key: ValueKey('timeline-block-${item.stableKey}'),
                            builder: (context, constraints) => Align(
                                  alignment: Alignment.topCenter,
                                  child: ConstrainedBox(
                                    constraints: const BoxConstraints(
                                      maxWidth: kIsWeb ? 860 : 720,
                                    ),
                                    child: Padding(
                                      padding:
                                          EdgeInsets.only(bottom: spacing.sm),
                                      child: highlight != null &&
                                              _messageId(item) ==
                                                  highlight.messageId
                                          ? TweenAnimationBuilder<Color?>(
                                              key: ObjectKey(highlight),
                                              duration: context.motionDuration(
                                                  context.appThemeSpec.core
                                                      .motion.sweep),
                                              tween: ColorTween(
                                                begin: context.appThemeSpec
                                                    .workflowRunning
                                                    .withValues(alpha: .15),
                                                end: Colors.transparent,
                                              ),
                                              onEnd: () {
                                                if (identical(
                                                    _highlight, highlight)) {
                                                  _highlight = null;
                                                }
                                              },
                                              builder: (_, color, child) =>
                                                  ColoredBox(
                                                      color: color ??
                                                          Colors.transparent,
                                                      child: child),
                                              child: row)
                                          : row,
                                    ),
                                  ),
                                ));
                      },
                      findChildIndexCallback: (key) {
                        final keyValue = _stringValueKey(key);
                        if (keyValue == null) {
                          return null;
                        }
                        return childIndexByKey[keyValue];
                      },
                      childCount: itemCount,
                    ),
                  ),
                )),
          ],
        ),
      ),
    );
  }

  List<ChatTimelineItem> _buildTimelineItems(
      List<ChatMessage> messages,
      List<AssistantTurnBlock> projectedAssistantBlocks,
      ActiveTurnStatusPresentation? activeTurnStatus,
      {required bool hideInlineActiveStatus}) {
    if (messages.isEmpty) {
      return [];
    }

    final group = ref.read(currentGroupProvider);
    final groupId = group?.id;
    final sortedMessages = [...messages]..sort(compareChatMessagesForTimeline);
    final effectiveStatus = activeTurnStatus;
    final policy =
        TurnPresentationPolicy(ref.watch(toolUiRendererRegistryProvider));

    // Index once per projection. With long chats a scan per turn would
    // rescan the full block list on every streaming update.
    final byTurn = <String, List<AssistantTurnBlock>>{};
    // The visible history window is session-scoped. A steer starts a new
    // bubble segment, but leaves the local agent's turn identity intact.
    final resultsByTurn = <int, List<ChatMessage>>{};
    if (groupId != null && group?.isLocal == true) {
      for (final message in sortedMessages) {
        if (message.contentType != MessageContentType.toolResult ||
            !message.isAssistant) {
          continue;
        }
        final id = message.payloadJson?['agentTurnId'];
        if (id is int) (resultsByTurn[id] ??= []).add(message);
      }
    }
    final bySource = <int, List<AssistantTurnBlock>>{};
    final startsMidTurn = !sortedMessages.first.isUser;
    for (final block in projectedAssistantBlocks) {
      (byTurn[block.turnId] ??= []).add(block);
      if (startsMidTurn) {
        final id = block.payload?['sourceMessageId'];
        if (id is int) (bySource[id] ??= []).add(block);
      }
    }
    List<AssistantTurnBlock> blocksFor(
      List<ChatMessage> segment,
      int fallbackIndex,
    ) {
      final anchor = segment.first;
      if (!anchor.isUser) {
        final sourced = bySource[anchor.id];
        if (sourced != null) return sourced;
      }
      final turnId = '${groupId ?? 0}_${anchor.id ?? 'user_$fallbackIndex'}';
      final projected = byTurn[turnId];
      if (projected != null) return projected;
      if (segment.any(_isProjectionOwnedMessage)) return const [];
      return _blockBuilder.buildAssistantBlocks(
        messages: segment,
        groupId: groupId,
      );
    }

    final items = <ChatTimelineItem>[];
    var userIndex = 0;
    var cursor = 0;

    while (cursor < sortedMessages.length) {
      final current = sortedMessages[cursor];

      if (current.contentType == MessageContentType.contextBoundary) {
        items.add(
          ChatTimelineItem(
            stableKey:
                'boundary-${current.id ?? current.timestamp.microsecondsSinceEpoch}',
            type: ChatTimelineItemType.contextBoundary,
            boundaryMessage: current,
          ),
        );
        cursor += 1;
        continue;
      }

      if (current.isUser) {
        final segment = <ChatMessage>[current];
        var nextCursor = cursor + 1;
        while (nextCursor < sortedMessages.length &&
            !sortedMessages[nextCursor].isUser) {
          segment.add(sortedMessages[nextCursor]);
          nextCursor += 1;
        }

        final isLatestTurn = nextCursor >= sortedMessages.length;
        // Match the one-based fallback in ChatTimelineProjectionService.
        userIndex += 1;
        final blocks = blocksFor(segment, userIndex);
        final hasAssistantOutput = blocks.isNotEmpty;
        items.add(
          ChatTimelineItem(
            stableKey: _userRowKey(current),
            type: ChatTimelineItemType.userBubble,
            userMessage: current,
            sourceMessages: segment,
            rowAnchorKey: isLatestTurn ? _latestUserRowAnchorKey : null,
            activeStatus:
                isLatestTurn && !hasAssistantOutput && effectiveStatus != null
                    ? effectiveStatus
                    : null,
            statusAnchorKey:
                isLatestTurn && !hasAssistantOutput && effectiveStatus != null
                    ? _activeStatusAnchorKey
                    : null,
            hideInlineStatus:
                isLatestTurn && !hasAssistantOutput && effectiveStatus != null
                    ? hideInlineActiveStatus
                    : false,
          ),
        );
        items.addAll(
          _buildAssistantItems(
            sourceMessages: segment,
            resultsByTurn: resultsByTurn,
            blocks: blocks,
            policy: policy,
            activeStatus:
                isLatestTurn && hasAssistantOutput ? effectiveStatus : null,
            latestTurnHasAssistantOutput: isLatestTurn && hasAssistantOutput,
            hideInlineStatus:
                isLatestTurn && hasAssistantOutput && effectiveStatus != null
                    ? hideInlineActiveStatus
                    : false,
          ),
        );
        cursor = nextCursor;
        continue;
      }

      final orphan = [current];
      items.addAll(
        _buildAssistantItems(
          sourceMessages: orphan,
          resultsByTurn: resultsByTurn,
          blocks: blocksFor(orphan, cursor + 1),
          policy: policy,
          activeStatus:
              cursor == sortedMessages.length - 1 ? effectiveStatus : null,
          latestTurnHasAssistantOutput: cursor == sortedMessages.length - 1,
          hideInlineStatus:
              cursor == sortedMessages.length - 1 && effectiveStatus != null
                  ? hideInlineActiveStatus
                  : false,
        ),
      );
      cursor += 1;
    }

    return items;
  }

  List<ChatTimelineItem> _buildAssistantItems({
    required List<ChatMessage> sourceMessages,
    required Map<int, List<ChatMessage>> resultsByTurn,
    required List<AssistantTurnBlock> blocks,
    required TurnPresentationPolicy policy,
    required ActiveTurnStatusPresentation? activeStatus,
    required bool latestTurnHasAssistantOutput,
    required bool hideInlineStatus,
  }) {
    // Pagination can start midway through a turn. Do not combine orphan
    // tools or assume they belong to the next question.
    final unanchoredTool = !sourceMessages.first.isUser &&
        blocks.every((b) => b.toolResult != null || b.workflowSteps != null);
    final sections = unanchoredTool
        ? <TurnSection>[
            for (final block in blocks) (block: block, process: null)
          ]
        : policy.organize(
            blocks: blocks,
            active: activeStatus != null,
            sourceFor: (block) => resolveTimelineSource(sourceMessages, block),
          );
    final items = <ChatTimelineItem>[];
    var processIndex = 0;
    for (final section in sections) {
      final block = section.block;
      final process = section.process;
      final isTail = items.length == sections.length - 1;
      final status = isTail ? activeStatus : null;
      final first = process?.blocks.first;
      final processId = process == null
          ? null
          : 'process:${sourceMessages.first.id ?? sourceMessages.first.timestamp.microsecondsSinceEpoch}:${processIndex++}';
      // Retain the timeline identity of a standalone reasoning stream.
      final reasoningKey = first != null &&
              first.logicalId != null &&
              first.reasoningText?.isNotEmpty == true &&
              blocks.any((b) => identical(b, first))
          ? first.logicalId
          : null;
      items.add(ChatTimelineItem(
        stableKey: block == null
            ? reasoningKey ?? processId!
            : _buildAssistantItemKey(block),
        type: process == null
            ? ChatTimelineItemType.assistantBlock
            : ChatTimelineItemType.processGroup,
        sourceMessage:
            block == null ? null : resolveTimelineSource(sourceMessages, block),
        sourceMessages: sourceMessages,
        turnResults: resultsByTurn[block?.payload?['agentTurnId']],
        block: block,
        process: process,
        processId: processId,
        rowAnchorKey: latestTurnHasAssistantOutput && isTail
            ? _latestTimelineTailAnchorKey
            : null,
        activeStatus: status,
        statusAnchorKey: status != null ? _activeStatusAnchorKey : null,
        hideInlineStatus: status != null && hideInlineStatus,
      ));
    }
    return items;
  }

  bool _isProjectionOwnedMessage(ChatMessage message) {
    switch (message.contentType) {
      case MessageContentType.toolInvocation:
      case MessageContentType.actionConfirmation:
        return _canProjectToolInvocation(message.payloadJson);
      case MessageContentType.toolResult:
        return _canProjectToolResult(message.payloadJson);
      case MessageContentType.contextBoundary:
        return true;
      case MessageContentType.askUserQuestionPrompt:
      case MessageContentType.askUserQuestionResult:
        return true;
      case MessageContentType.plainText:
        return false;
    }
  }

  bool _canProjectToolInvocation(Map<String, dynamic>? payload) {
    if (payload == null) {
      return false;
    }
    try {
      ToolInvocation.fromJson(payload);
      return true;
    } catch (_) {
      return false;
    }
  }

  bool _canProjectToolResult(Map<String, dynamic>? payload) {
    if (payload == null) {
      return false;
    }
    try {
      final result = ToolResult.fromJson(payload);
      return result.toolName.trim().isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  String _buildUserItemKey(ChatMessage message) {
    return 'user-${message.timestamp.microsecondsSinceEpoch}';
  }

  String _userRowKey(ChatMessage message) {
    if (message.id == null) {
      return _liveUserRowKeys[message] ??= _buildUserItemKey(message);
    }
    return _liveUserRowKeys[message] ?? 'user-id-${message.id}';
  }

  String _buildAssistantItemKey(AssistantTurnBlock block) {
    final logicalId = block.logicalId?.trim();
    return logicalId != null && logicalId.isNotEmpty ? logicalId : block.id;
  }

  Widget _buildRowWithOptionalAnchor({
    required ChatTimelineItem item,
    required Widget child,
  }) {
    final anchorKey = item.rowAnchorKey;
    // Moving the tail anchor must not remount an answer the user is reading.
    if (anchorKey == null && item.process == null && item.block == null) {
      return child;
    }

    final alignment = item.type != ChatTimelineItemType.userBubble
        ? Alignment.bottomLeft
        : Alignment.topLeft;
    return Stack(
      fit: StackFit.passthrough,
      children: [
        child,
        if (anchorKey != null)
          Positioned.fill(
            child: IgnorePointer(
              child: Align(
                alignment: alignment,
                child: SizedBox(
                  key: anchorKey,
                  width: 0,
                  height: 0,
                ),
              ),
            ),
          ),
      ],
    );
  }

  String? _stringValueKey(Key key) {
    if (key is! ValueKey) {
      return null;
    }
    final value = key.value;
    return value is String ? value : null;
  }

  Future<void> _showMessageOptionMenu(
      ChatMessage message, Offset globalPosition) async {
    final group = ref.read(currentGroupProvider);
    final owner = ref.read(selectedMessagesNotifierProvider);
    final pair = owner.removablePair(message);
    final branches = ref.read(chatBranchControllerProvider);
    final source = pair == null ? null : branches.capture(message);
    bool current() =>
        mounted &&
        identical(ref.read(selectedMessagesNotifierProvider), owner) &&
        ref.read(currentGroupProvider)?.id == group?.id;
    final action = await showAppMenu<_MessageAction>(
      context: context,
      semanticLabel: '消息操作',
      globalPosition: globalPosition,
      items: [
        if (message.text.trim().isNotEmpty)
          const AppMenuItem(
              value: _MessageAction.copy,
              icon: LucideIcons.copy,
              label: '复制'),
        if (message.isUser)
          const AppMenuItem(
              value: _MessageAction.edit,
              icon: LucideIcons.pencil,
              label: '重新编辑'),
        if (message.isUser)
          AppMenuItem(
              value: _MessageAction.branch,
              icon: LucideIcons.gitBranch,
              label: '从这里新建分支',
              enabled: source != null,
              description: source == null ? branches.unavailableReason : null),
        if (group == null || group.isLocal)
          AppMenuItem(
              value: _MessageAction.delete,
              icon: LucideIcons.trash2,
              label: '删除',
              enabled: pair != null,
              destructive: true),
      ],
    );
    if (!mounted || action == null || !current()) {
      return;
    }
    if (action == _MessageAction.edit) {
      MessageDraftActions(context, ref).edit(message);
      return;
    }
    if (action == _MessageAction.branch) {
      if (source != null && branches.capture(message) == source) {
        await showChatBranchSheet(context, branches, source);
      }
      return;
    }
    if (action == _MessageAction.delete) {
      if (pair == null || owner.removablePair(message) != pair) return;
      final text = pair.question.text.trim().characters;
      final snippet = text.length > 36 ? '${text.take(36)}…' : text.toString();
      final subject = snippet.isEmpty ? '这条提问' : '“$snippet”';
      var confirmed = false;
      await showDialog<void>(
        context: context,
        builder: (_) => ConfirmDialog(
          title: '删除这组问答？',
          content: '$subject 和对应的回答会从聊天记录中一起删除，无法恢复。',
          confirmText: '删除',
          onConfirm: () => confirmed = true,
        ),
      );
      if (!confirmed || !current()) return;
      final removed = await owner.deleteMessagePair(pair);
      if (!removed && mounted && current()) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('未能删除这组问答，请重试')),
        );
      }
      return;
    }
    final answer =
        message.isAssistant && message.payloadJson?['isFinalAnswer'] == true;
    await Clipboard.setData(ClipboardData(
      text: answer
          ? readableAnswer(
              message.text,
              mediaByLine: group?.isLocal == true ? const {} : null,
              engine: ref.read(answerUiEngineProvider),
            )
          : message.text,
    ));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(
          content: Text('已复制到剪贴板'),
          duration: Duration(milliseconds: 1400),
        ),
      );
  }

  // Scrolling completed history needs no post-frame anchor measurements.
  // Coalesce active scrolling, row resizes and turn changes into one pass.
  void _scheduleLayoutSync({bool metricsChanged = false}) {
    if (metricsChanged) _refreshBottomButton = true;
    if (_layoutSyncScheduled ||
        (!_refreshBottomButton &&
            _inlineStatus == null &&
            _pendingPin == null &&
            _minInsetForGrowth == null)) {
      return;
    }
    _layoutSyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _layoutSyncScheduled = false;
      if (!mounted) return;
      if (_refreshBottomButton) {
        _refreshBottomButton = false;
        _syncScrollToBottomButtonVisibility();
      }
      _syncActiveStatusVisibility(_inlineStatus);
      final pin = _pendingPin;
      final minInset = _minInsetForGrowth;
      if (pin != null) {
        _initializePinnedLatestUserInset(
          latestUserStableKey: pin.key,
          topTargetInset: pin.top,
        );
      } else if (minInset != null && _scrollController.hasClients) {
        _shrinkDynamicInsetIfNeeded(minBottomInset: minInset);
      }
    });
  }

  void _initializePinnedLatestUserInset({
    required String latestUserStableKey,
    required double topTargetInset,
  }) {
    if (!_scrollController.hasClients) {
      return;
    }

    final rowContext = _latestUserRowAnchorKey.currentContext;
    if (rowContext == null) {
      final nextOffset = _scrollController.position.maxScrollExtent;
      if ((_scrollController.offset - nextOffset).abs() > 0.5) {
        _scrollController.jumpTo(nextOffset);
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) {
          return;
        }
        _scheduleLayoutSync();
      });
      return;
    }

    final listBox = context.findRenderObject() as RenderBox?;
    final userBox = rowContext.findRenderObject() as RenderBox?;
    if (listBox == null || userBox == null) {
      return;
    }

    final listTop = listBox.localToGlobal(Offset.zero).dy;
    final userTop = userBox.localToGlobal(Offset.zero).dy;
    final delta = userTop - (listTop + topTargetInset);
    _lastPinnedLatestUserStableKey = latestUserStableKey;
    _pendingPin = null;

    if (delta > 1) {
      ref.read(chatMessageListExtraBottomInsetProvider.notifier).state += delta;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted ||
            !_scrollController.hasClients ||
            _lastPinnedLatestUserStableKey != latestUserStableKey ||
            ref.read(pendingPinnedUserMessageStableKeyProvider) !=
                latestUserStableKey) {
          return;
        }
        final nextOffset = (_scrollController.offset + delta).clamp(
          _scrollController.position.minScrollExtent,
          _scrollController.position.maxScrollExtent,
        );
        _scrollController.jumpTo(nextOffset);
        ref.read(pendingPinnedUserMessageStableKeyProvider.notifier).state =
            null;
        _scheduleLayoutSync();
      });
      return;
    }

    ref.read(pendingPinnedUserMessageStableKeyProvider.notifier).state = null;
    _scheduleLayoutSync();
  }

  void _shrinkDynamicInsetIfNeeded({
    required double minBottomInset,
  }) {
    final listBox = context.findRenderObject() as RenderBox?;
    final tailObject =
        _latestTimelineTailAnchorKey.currentContext?.findRenderObject() ??
            _latestUserRowAnchorKey.currentContext?.findRenderObject();
    final tailBox = tailObject as RenderBox?;
    if (listBox == null || tailBox == null) {
      return;
    }

    final currentExtraInset = ref.read(chatMessageListExtraBottomInsetProvider);
    if (currentExtraInset <= 0) {
      return;
    }

    final listBottom = listBox.localToGlobal(Offset(0, listBox.size.height)).dy;
    final tailBottom = tailBox.localToGlobal(Offset(0, tailBox.size.height)).dy;
    final safeBottom = listBottom - minBottomInset;
    final allowedExtraInset =
        (safeBottom - tailBottom).clamp(0, double.infinity);
    if (allowedExtraInset >= currentExtraInset - 0.5) {
      return;
    }
    ref.read(chatMessageListExtraBottomInsetProvider.notifier).state =
        allowedExtraInset.toDouble();
  }

  void _syncActiveStatusVisibility(ActiveTurnStatusPresentation? activeStatus) {
    if (activeStatus == null) {
      _setActiveStatusFloatingState(
        const ActiveTurnStatusFloatingState(
          turnId: null,
          isFloating: false,
        ),
      );
      return;
    }

    final anchorContext = _activeStatusAnchorKey.currentContext;
    if (anchorContext == null) {
      _setActiveStatusFloatingState(
        ActiveTurnStatusFloatingState(
          turnId: activeStatus.turnId,
          isFloating: true,
        ),
      );
      return;
    }

    final listRenderObject = context.findRenderObject();
    final anchorRenderObject = anchorContext.findRenderObject();
    if (listRenderObject is! RenderBox || anchorRenderObject is! RenderBox) {
      return;
    }
    if (!listRenderObject.hasSize || !anchorRenderObject.hasSize) {
      return;
    }

    final isCurrentlyFloating =
        ref.read(activeTurnStatusFloatingStateProvider).isFloating;
    final viewportMargin = isCurrentlyFloating
        ? _floatingExitViewportMargin
        : _floatingEnterViewportMargin;
    final listRect = MatrixUtils.transformRect(
      listRenderObject.getTransformTo(null),
      Offset.zero & listRenderObject.size,
    );
    final anchorRect = MatrixUtils.transformRect(
      anchorRenderObject.getTransformTo(null),
      Offset.zero & anchorRenderObject.size,
    );
    final isFullyVisible = anchorRect.top >= listRect.top + viewportMargin &&
        anchorRect.bottom <= listRect.bottom - viewportMargin;

    _setActiveStatusFloatingState(
      ActiveTurnStatusFloatingState(
        turnId: activeStatus.turnId,
        isFloating: !isFullyVisible,
        isInVisibilityGrace: _shouldKeepFloatingVisibleDuringExit(
          isFloating: !isFullyVisible,
        ),
      ),
    );
  }

  void _setActiveStatusFloatingState(ActiveTurnStatusFloatingState nextState) {
    final notifier = ref.read(activeTurnStatusFloatingStateProvider.notifier);
    final previous = notifier.state;
    if (previous.turnId == nextState.turnId &&
        previous.isFloating == nextState.isFloating &&
        previous.isInVisibilityGrace == nextState.isInVisibilityGrace) {
      return;
    }
    notifier.state = nextState;
    _scheduleFloatingVisibilityGraceExpiry(nextState);
  }

  bool _shouldKeepFloatingVisibleDuringExit({required bool isFloating}) {
    if (isFloating) {
      return false;
    }
    final wasFloating =
        ref.read(activeTurnStatusFloatingStateProvider).isFloating;
    return wasFloating;
  }

  void _scheduleFloatingVisibilityGraceExpiry(
    ActiveTurnStatusFloatingState state,
  ) {
    _floatingVisibilityGraceTimer?.cancel();
    if (!state.isInVisibilityGrace) {
      _floatingVisibilityGraceTimer = null;
      return;
    }
    _floatingVisibilityGraceTimer = Timer(
      _floatingVisibilityExitGrace,
      () {
        if (!mounted) {
          return;
        }
        final notifier =
            ref.read(activeTurnStatusFloatingStateProvider.notifier);
        final current = notifier.state;
        if (current.turnId == state.turnId &&
            current.isInVisibilityGrace &&
            !current.isFloating) {
          notifier.state = ActiveTurnStatusFloatingState(
            turnId: current.turnId,
            isFloating: false,
          );
        } else {
          _scheduleLayoutSync();
        }
      },
    );
  }
}
