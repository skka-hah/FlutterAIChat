import 'package:ai_chat/constants/route_constant.dart';
import 'package:ai_chat/theme/app_control_style.dart';
import 'package:ai_chat/theme/app_radius.dart';
import 'package:ai_chat/theme/app_spacing.dart';
import 'package:ai_chat/theme/app_theme_context.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/chat_group.dart';
import '../models/chat_message.dart';
import '../models/interaction/question_card_payload.dart';
import '../models/response/message_content_type.dart';
import '../pages/artifact_library_page.dart';
import '../providers/assistant_task_providers.dart';
import '../providers/chat_providers.dart';
import '../providers/chat_history_providers.dart';
import '../providers/chat_list_placement_provider.dart';
import '../providers/chat_reading_position_providers.dart';
import '../providers/memory_providers.dart';
import '../providers/pending_decision_providers.dart';
import '../services/agent_run_manager.dart';
import 'assistant_avatar.dart';
import 'conversation_actions_sheet.dart';
import 'shared/app_chat_icons.dart';
import 'shared/app_menu.dart';
import 'shared/app_press_feedback.dart';
import 'shared/app_toolbar_button.dart';
import 'task_notification_entry.dart';

/// Conversation titles and matching local user or final-answer excerpts.
class ChatDrawer extends ConsumerStatefulWidget {
  const ChatDrawer({super.key, this.persistent = false});

  /// A desktop sidebar stays mounted alongside the conversation.
  final bool persistent;

  @override
  ConsumerState<ChatDrawer> createState() => _ChatDrawerState();
}

enum _TaskFilter {
  recent('最近'),
  pending('待我处理'),
  running('进行中'),
  newResult('有新结果');

  const _TaskFilter(this.label);
  IconData get icon => switch (this) {
        recent => Icons.history_rounded,
        pending => AppChatIcon.pending.icon,
        running => Icons.timelapse_rounded,
        newResult => Icons.mark_unread_chat_alt_outlined,
      };
  final String label;

  bool includes(_DrawerActivity activity) => switch (this) {
        recent => true,
        pending => activity.pendingLabel != null,
        running => activity.operation != null,
        newResult => activity.resultId != null,
      };
}

class _ChatDrawerState extends ConsumerState<ChatDrawer> {
  final _search = TextEditingController();
  bool _showArchive = false;
  bool _openingAssistant = false;
  _TaskFilter _filter = _TaskFilter.recent;

  void _close() {
    if (!widget.persistent) Scaffold.maybeOf(context)?.closeDrawer();
  }

  Future<void> _openAssistant() async {
    if (_openingAssistant) return;
    _openingAssistant = true;
    final messenger = ScaffoldMessenger.of(context);
    final name = ref.read(assistantDisplayNameProvider);
    try {
      final navigator = ref.read(assistantTaskNavigatorProvider);
      _close();
      if (await navigator.openHome()) return;
    } catch (_) {
      // A failed selection leaves the current conversation available.
    } finally {
      _openingAssistant = false;
    }
    if (messenger.mounted) {
      messenger.showSnackBar(SnackBar(
        content: Text('暂时无法打开$name'),
        behavior: SnackBarBehavior.floating,
      ));
    }
  }

  Future<void> _openResult(ChatGroup group, int messageId) async {
    final locator = ref.read(chatHistoryLocatorProvider);
    final reading = ref.read(chatReadingPositionProvider);
    final messenger = ScaffoldMessenger.of(context);
    _close();
    var found = false;
    try {
      found = await locator.openMessage(group, messageId);
    } catch (_) {
      // Leave the result available for retry when its history cannot load.
    }
    if (found) {
      reading.acknowledgeResult(group.id!, messageId);
    } else if (messenger.mounted) {
      messenger.showSnackBar(const SnackBar(content: Text('这条结果已不可用')));
    }
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final allGroups = ref.watch(groupsProvider);
    final assistantAvailable = ref.watch(
        assistantTaskServiceProvider.select((service) => service != null));
    final assistantHomeId =
        assistantAvailable ? ref.watch(assistantHomeGroupIdProvider) : null;
    final groups = assistantHomeId == null
        ? allGroups
        : allGroups.where((group) => group.id != assistantHomeId).toList();
    final currentGroup = ref.watch(currentGroupProvider);
    final isLocalBackend = currentGroup?.isLocal == true;
    final currentRuntime = ref.watch(currentSessionRuntimeConfigProvider);

    final chatController = ref.read(chatControllerProvider);

    final ThemeData theme = Theme.of(context);
    final colors = theme.extension<AppThemeSpec>()!;
    final spacing = theme.extension<AppSpacing>()!;
    final radius = theme.extension<AppRadius>()!;
    final query = _search.text.trim().toLowerCase();
    final placements = ref.watch(chatListPlacementProvider);
    final archiveCount =
        groups.where((g) => placements[g.id] == ChatPlacement.archived).length;
    final archivedOnly = _showArchive && archiveCount > 0;
    final taskFilter = _filter != _TaskFilter.recent;
    final results = query.isEmpty || taskFilter
        ? null
        : ref.watch(archivedOnly
            ? archivedHistorySearchProvider(_search.text.trim())
            : chatHistorySearchProvider(_search.text.trim()));
    final hits = results?.valueOrNull ?? const [];
    final filterGroups = taskFilter
        ? groups.where((group) {
            final id = group.id;
            return id != null &&
                ref.watch(_drawerActivityProvider(id).select(_filter.includes));
          }).toList(growable: false)
        : groups;
    final visibleGroups = visibleConversations(filterGroups, placements,
        query: query, archivedOnly: archivedOnly, includeArchived: taskFilter);
    final showDraftGroup = !archivedOnly &&
        !taskFilter &&
        currentGroup != null &&
        currentGroup.id == null &&
        currentGroup.title.toLowerCase().contains(query);
    ref.listen(chatListPlacementProvider, (_, next) {
      if (_showArchive && !next.containsValue(ChatPlacement.archived)) {
        setState(() => _showArchive = false);
      }
    });
    final width = MediaQuery.sizeOf(context).width;
    final compact = MediaQuery.textScalerOf(context).scale(14) > 19;
    final content = SafeArea(
      child: Column(
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(
                spacing.xl, spacing.md, spacing.md, spacing.md),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: Semantics(
                header: true,
                onDismiss: widget.persistent ? null : _close,
                child: Text('对话',
                    style: context.uiType(22, weight: FontWeight.w600)),
              ),
            ),
          ),
          if (assistantAvailable)
            Padding(
              padding:
                  EdgeInsets.fromLTRB(spacing.md, 0, spacing.md, spacing.sm),
              child: _AssistantDrawerEntry(
                name: ref.watch(assistantDisplayNameProvider),
                selected: assistantHomeId != null &&
                    currentGroup?.id == assistantHomeId,
                onOpen: _openAssistant,
              ),
            ),
          Expanded(
            child: ListView(
              padding: EdgeInsets.fromLTRB(
                  spacing.md, spacing.xxs, spacing.md, spacing.md),
              children: [
                if (groups.isNotEmpty || _search.text.isNotEmpty) ...[
                  TextField(
                    key: const ValueKey('chat-drawer-search'),
                    controller: _search,
                    textInputAction: TextInputAction.search,
                    onChanged: (_) => setState(() {}),
                    style: context.uiType(14),
                    decoration: InputDecoration(
                      hintText: archivedOnly
                          ? '搜索已归档对话'
                          : taskFilter
                              ? '搜索会话标题'
                              : compact
                                  ? '搜索对话'
                                  : '搜索标题和本地消息',
                      hintStyle:
                          context.uiType(14, color: colors.secondaryText),
                      filled: true,
                      fillColor: colors.structuredSurface,
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(radius.pill),
                        borderSide: BorderSide.none,
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(radius.pill),
                        borderSide: BorderSide(
                            color: colors.semantic.interaction.focus),
                      ),
                      contentPadding:
                          EdgeInsets.symmetric(vertical: spacing.md),
                      prefixIcon: const Icon(Icons.search_rounded, size: 18),
                      suffixIcon: _search.text.isEmpty
                          ? null
                          : IconButton(
                              tooltip: '清除搜索',
                              icon: const Icon(Icons.close_rounded, size: 18),
                              onPressed: () => setState(_search.clear),
                            ),
                    ),
                  ),
                  SizedBox(height: spacing.xs),
                ],
                if (groups.isNotEmpty || showDraftGroup)
                  ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 40),
                    child: Row(children: [
                      Expanded(
                        child: Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: AppMenuButton<_TaskFilter>(
                            key: const ValueKey('drawer-task-filter'),
                            tooltip: '筛选任务会话',
                            selectedValue: archivedOnly ? null : _filter,
                            onSelected: (filter) => setState(() {
                              _filter = filter;
                              _showArchive = false;
                            }),
                            items: [
                              for (final filter in _TaskFilter.values)
                                AppMenuItem(
                                  key: ValueKey(
                                      'drawer-task-option-${filter.name}'),
                                  value: filter,
                                  icon: filter.icon,
                                  label: filter.label,
                                ),
                            ],
                            child: Padding(
                              padding:
                                  EdgeInsets.symmetric(horizontal: spacing.md),
                              child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Flexible(
                                      child: Text(
                                        archivedOnly
                                            ? '已归档'
                                            : !taskFilter && query.isNotEmpty
                                                ? '搜索结果'
                                                : _filter.label,
                                        style: context.uiType(14,
                                            weight: FontWeight.w600,
                                            color: taskFilter
                                                ? colors
                                                    .semantic.interaction.focus
                                                : colors.secondaryText),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                    SizedBox(width: spacing.xxs),
                                    Icon(Icons.keyboard_arrow_down_rounded,
                                        size: 16, color: colors.secondaryText),
                                  ]),
                            ),
                          ),
                        ),
                      ),
                      if (archiveCount > 0)
                        TextButton(
                          key: const ValueKey('drawer-archive-filter'),
                          onPressed: () => setState(() {
                            _filter = _TaskFilter.recent;
                            _showArchive = !archivedOnly;
                          }),
                          style: TextButton.styleFrom(
                            foregroundColor: colors.secondaryText,
                            textStyle:
                                context.uiType(13, weight: FontWeight.w500),
                          ),
                          child: Text(
                              archivedOnly ? '返回列表' : '已归档 · $archiveCount'),
                        ),
                    ]),
                  ),
                if ((query.isNotEmpty || taskFilter) &&
                    visibleGroups.isEmpty &&
                    hits.isEmpty &&
                    results?.isLoading != true &&
                    results?.hasError != true &&
                    !showDraftGroup)
                  Padding(
                    padding: EdgeInsets.all(spacing.md),
                    child: Text(
                      query.isNotEmpty
                          ? '没有匹配的对话'
                          : switch (_filter) {
                              _TaskFilter.pending => '暂无待处理的对话',
                              _TaskFilter.running => '暂无进行中的对话',
                              _TaskFilter.newResult => '暂无新结果',
                              _TaskFilter.recent => '没有匹配的对话',
                            },
                      style: context.captionStyle,
                    ),
                  ),
                ...List.generate(
                    visibleGroups.length + (showDraftGroup ? 1 : 0), (
                  index,
                ) {
                  if (index == 0 && showDraftGroup) {
                    return _DrawerGroupTile(
                      groupId: null,
                      title: currentGroup.title,
                      subtitle: '新对话',
                      providerLabel: isLocalBackend
                          ? _runtimeLabelFromProviderId(
                              currentRuntime?.providerId,
                            )
                          : currentGroup.backendId.toUpperCase(),
                      isSelected: true,
                      enabled: false,
                    );
                  }

                  final adjustedIndex = showDraftGroup ? index - 1 : index;
                  final group = visibleGroups[adjustedIndex];
                  final isSelected = currentGroup?.id == group.id;
                  final isExternal = !group.isLocal;

                  return _DrawerGroupTile(
                    key: ValueKey('drawer-chat-${group.id}'),
                    groupId: group.id,
                    title: group.title,
                    placement: placements[group.id] ?? ChatPlacement.recent,
                    subtitle: _formatDateTime(group.lastMessageAt),
                    providerLabel: isExternal
                        ? group.backendId.toUpperCase()
                        : isSelected
                            ? _runtimeLabelFromProviderId(
                                currentRuntime?.providerId,
                              )
                            : null,
                    isSelected: isSelected,
                    enabled: true,
                    onTap: () {
                      final id = group.id;
                      if (_filter == _TaskFilter.newResult && id != null) {
                        final resultId =
                            ref.read(_drawerActivityProvider(id)).resultId;
                        if (resultId != null) {
                          _openResult(group, resultId);
                          return;
                        }
                      }
                      chatController.selectGroup(group);
                      _close();
                    },
                    onLongPress: () =>
                        showConversationActions(context, ref, group),
                  );
                }),
                if (query.isNotEmpty &&
                    (hits.isNotEmpty ||
                        results?.isLoading == true ||
                        results?.hasError == true))
                  Padding(
                    padding: EdgeInsets.all(spacing.md),
                    child: results?.isLoading == true
                        ? Row(
                            children: [
                              const ActionMark(
                                glyph: ActionGlyph.history,
                                running: true,
                                size: 16,
                              ),
                              SizedBox(width: spacing.xs),
                              Flexible(
                                child: Text('正在搜索本地消息…',
                                    style: context.captionStyle),
                              ),
                            ],
                          )
                        : Text(
                            results?.hasError == true ? '暂时无法搜索本地消息' : '本地消息',
                            style: context.captionStyle,
                          ),
                  ),
                for (final hit in hits)
                  _InklessListTile(
                    key: ValueKey('history-hit-${hit.messageId}'),
                    contentPadding:
                        EdgeInsets.symmetric(horizontal: spacing.md),
                    title: Text(
                        '${placements[hit.group.id] == ChatPlacement.archived ? '已归档 · ' : ''}${hit.group.title} · ${hit.role == MessageRole.user ? '你' : '助手'}',
                        style: context.captionStyle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis),
                    subtitle: Text(hit.excerpt,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: context.uiType(14)),
                    onTap: () async {
                      final locator = ref.read(chatHistoryLocatorProvider);
                      final messenger = ScaffoldMessenger.of(context);
                      _close();
                      final found =
                          await locator.openMessage(hit.group, hit.messageId);
                      if (!found && messenger.mounted) {
                        messenger.showSnackBar(
                            const SnackBar(content: Text('这条消息已不可用')));
                      }
                    },
                  ),
              ],
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(
                spacing.md, spacing.xxs, spacing.md, spacing.xs),
            child: Row(
              children: [
                if (ref.watch(isBootstrapReadyProvider))
                  const Expanded(
                    child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: TaskNotificationEntry(),
                    ),
                  )
                else
                  const Spacer(),
                if (ref.watch(artifactLibraryAvailableProvider))
                  _DrawerShortcut(
                    action: AppChatIcon.library,
                    onPressed: () {
                      _close();
                      Navigator.of(context).push<void>(MaterialPageRoute(
                        builder: (_) => const ArtifactLibraryPage(),
                      ));
                    },
                  ),
                _DrawerShortcut(
                  action: AppChatIcon.settings,
                  onPressed: () {
                    _close();
                    Navigator.pushNamed(context, RouteConstant.settingsPage);
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    );
    if (widget.persistent) {
      return Material(color: colors.chatBackground, child: content);
    }
    return Drawer(
      width: (width * .86).clamp(0, 364),
      backgroundColor: colors.chatBackground,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.horizontal(
            right: Radius.circular(radius.lg + spacing.sm)),
      ),
      child: content,
    );
  }

  String _formatDateTime(DateTime dateTime) {
    final now = DateTime.now();
    final difference = now.difference(dateTime);

    if (difference.inDays > 0) {
      return '${difference.inDays}天前';
    } else if (difference.inHours > 0) {
      return '${difference.inHours}小时前';
    } else if (difference.inMinutes > 0) {
      return '${difference.inMinutes}分钟前';
    } else {
      return '刚刚';
    }
  }

  String? _runtimeLabelFromProviderId(String? providerId) {
    final normalized = providerId?.trim().toLowerCase() ?? '';
    if (normalized.isEmpty) {
      return null;
    }
    if (normalized.contains('anthropic') || normalized.contains('claude')) {
      return 'Claude';
    }
    if (normalized.contains('deepseek')) {
      return 'DeepSeek';
    }
    if (normalized.contains('openai') ||
        normalized.contains('gpt') ||
        normalized.contains('responses')) {
      return 'GPT';
    }
    return null;
  }
}

class _AssistantDrawerEntry extends StatelessWidget {
  const _AssistantDrawerEntry({
    required this.name,
    required this.selected,
    required this.onOpen,
  });

  final String name;
  final bool selected;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final border = BorderRadius.circular(spec.core.radius.lg);
    return AppPressFeedback(
      pressedScale: 1,
      shape: RoundedRectangleBorder(borderRadius: border),
      child: Material(
        color: selected ? spec.userBubbleSurface : Colors.transparent,
        borderRadius: border,
        animationDuration: context.motionDuration(spec.core.motion.quick),
        child: Semantics(
          button: true,
          selected: selected,
          child: InkWell(
            key: const ValueKey('drawer-assistant-home'),
            borderRadius: border,
            highlightColor: Colors.transparent,
            onTap: onOpen,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 46),
              child: Padding(
                padding:
                    EdgeInsets.symmetric(horizontal: gap.md, vertical: gap.xs),
                child: Row(spacing: gap.sm, children: [
                  const AssistantAvatar(size: 28),
                  Expanded(
                    child: Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.uiType(15, weight: FontWeight.w600),
                    ),
                  ),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DrawerShortcut extends StatelessWidget {
  const _DrawerShortcut({required this.action, required this.onPressed});

  final AppChatIcon action;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final foreground = context.appThemeSpec.primaryText;
    return AppPressFeedback(
      shape: const CircleBorder(),
      child: IconButton(
        tooltip: action.label,
        icon: Icon(action.icon, size: action.size),
        color: foreground,
        style: IconButton.styleFrom(
          minimumSize: const Size.square(AppToolbarButton.extent),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ).copyWith(overlayColor: AppPressFeedback.inklessOverlay(foreground)),
        onPressed: onPressed,
      ),
    );
  }
}

class _DrawerGroupTile extends ConsumerWidget {
  final int? groupId;
  final String title;
  final String subtitle;
  final String? providerLabel;
  final bool isSelected;
  final bool enabled;
  final ChatPlacement placement;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  const _DrawerGroupTile({
    super.key,
    this.placement = ChatPlacement.recent,
    required this.groupId,
    required this.title,
    required this.subtitle,
    required this.providerLabel,
    required this.isSelected,
    required this.enabled,
    this.onTap,
    this.onLongPress,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.appThemeSpec;
    final spacing = colors.core.spacing;
    final id = groupId;
    final compact = MediaQuery.textScalerOf(context).scale(14) > 19;
    final paused = id != null &&
        ref.watch(canPauseMemoryProvider) &&
        ref.watch(memoryPausedProvider(id));
    final radius = BorderRadius.circular(colors.core.radius.lg);
    return Padding(
      padding: EdgeInsets.symmetric(vertical: spacing.xxs / 2),
      child: AppPressFeedback(
        enabled: enabled && (onTap != null || onLongPress != null),
        pressedScale: 1,
        shape: RoundedRectangleBorder(borderRadius: radius),
        child: Material(
          borderRadius: radius,
          animationDuration: context.motionDuration(colors.core.motion.quick),
          color: isSelected ? colors.userBubbleSurface : Colors.transparent,
          // The row tint above replaces the delayed list ink.
          child: Theme(
            data:
                Theme.of(context).copyWith(highlightColor: Colors.transparent),
            child: ListTile(
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(colors.core.radius.lg)),
              contentPadding:
                  EdgeInsets.only(left: spacing.md, right: spacing.xxs),
              selected: isSelected,
              selectedTileColor: Colors.transparent,
              horizontalTitleGap: spacing.xxs,
              minVerticalPadding: spacing.sm,
              trailing: onLongPress == null
                  ? null
                  : Row(mainAxisSize: MainAxisSize.min, children: [
                      if (id != null && !compact) _Activity(groupId: id),
                      AppToolbarButton(
                        buttonKey: ValueKey('drawer-actions-$id'),
                        tooltip: '管理对话',
                        secondary: true,
                        icon: Icons.more_horiz_rounded,
                        onPressed: onLongPress,
                      ),
                    ]),
              title: Text(
                title,
                style: context.uiType(15,
                    weight: isSelected ? FontWeight.w600 : FontWeight.w400),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Padding(
                padding: EdgeInsets.only(top: spacing.xxs),
                child: Wrap(
                  spacing: spacing.xs,
                  runSpacing: spacing.xxs,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (placement == ChatPlacement.pinned)
                      Icon(Icons.push_pin_rounded,
                          semanticLabel: '已置顶',
                          size: 14,
                          color: colors.secondaryText),
                    if (placement == ChatPlacement.archived)
                      Icon(Icons.archive_outlined,
                          semanticLabel: '已归档',
                          size: 15,
                          color: colors.secondaryText),
                    if (paused)
                      Tooltip(
                        message: '自动记忆已暂停',
                        child: Icon(Icons.pause_circle_outline_rounded,
                            size: 15, color: colors.secondaryText),
                      ),
                    Text(subtitle,
                        style: context.uiType(12, color: colors.secondaryText)),
                    if (id != null && compact) _Activity(groupId: id),
                    if (providerLabel != null)
                      Text(providerLabel!,
                          style: context.uiType(12,
                              color: colors.secondaryText,
                              weight: FontWeight.w600)),
                  ],
                ),
              ),
              enabled: enabled,
              onTap: onTap,
              onLongPress: onLongPress,
            ),
          ),
        ),
      ),
    );
  }
}

/// A running operation and questions can coexist. Only the live tail of this
/// conversation can supply local question counts, never the reader's old page.
typedef _DrawerActivity = ({
  ({ActionGlyph glyph, String label, bool running})? operation,
  int count,
  String? pendingLabel,
  MessageStatus? terminal,
  int? resultId,
});

final _drawerActivityProvider =
    Provider.autoDispose.family<_DrawerActivity, int>((ref, groupId) {
  final phase =
      ref.watch(chatSendStateForGroupProvider(groupId).select((s) => s.phase));
  final operation = switch (phase) {
    ChatSendPhase.queued => (
        glyph: ActionGlyph.history,
        label: '排队中',
        running: false
      ),
    ChatSendPhase.preparing => (
        glyph: ActionGlyph.thinking,
        label: '准备中',
        running: true
      ),
    ChatSendPhase.executingTool => (
        glyph: ActionGlyph.process,
        label: '执行中',
        running: true
      ),
    ChatSendPhase.streamingResponse => (
        glyph: ActionGlyph.thinking,
        label: '生成中',
        running: true
      ),
    ChatSendPhase.awaitingConfirmation || ChatSendPhase.idle => null,
  };
  final messages = messagesForGroupProvider(groupId);
  final latest = ref.watch(messages.select((rows) => rows.lastOrNull));
  final backend =
      ref.watch(chatBackendPendingInteractionsForSessionProvider(groupId));
  final hasQuestion = latest != null &&
      latest.isAssistant &&
      latest.contentType == MessageContentType.askUserQuestionPrompt &&
      latest.payloadJson?['agentTurnId'] is int &&
      (latest.payloadJson?['status'] == null ||
          latest.payloadJson?['status'] ==
              QuestionCardPayloadStatus.awaitingResponse.name);
  final restored = latest == null &&
      phase == ChatSendPhase.idle &&
      ref.watch(agentRunManagerProvider).mainTurnForGroup(groupId)?.phase ==
          AgentRunPhase.suspended;
  final waiting = phase == ChatSendPhase.awaitingConfirmation;
  final count = countPendingDecisions(
    question: hasQuestion ? latest : null,
    toolConfirmation: waiting && backend.isEmpty && !hasQuestion,
    backend: backend,
  );
  final hasPending = count > 0 || restored || hasQuestion;
  final pendingLabel = !hasPending
      ? null
      : hasQuestion || backend.any((e) => e.questions.isNotEmpty)
          ? '待回答'
          : restored
              ? '待处理'
              : '待确认';
  final terminal = operation == null &&
          !hasPending &&
          latest?.isAssistant == true &&
          latest?.contentType == MessageContentType.plainText
      ? latest?.status
      : null;
  return (
    operation: operation,
    count: count,
    pendingLabel: pendingLabel,
    terminal: terminal,
    resultId: ref.watch(unreadConversationResultIdProvider(groupId)),
  );
});

class _Activity extends ConsumerWidget {
  const _Activity({required this.groupId});
  final int groupId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.appThemeSpec;
    final gap = colors.core.spacing;
    final (:operation, :count, :pendingLabel, :terminal, :resultId) =
        ref.watch(_drawerActivityProvider(groupId));
    return Row(mainAxisSize: MainAxisSize.min, spacing: gap.xs, children: [
      if (operation != null)
        Tooltip(
          message: operation.label,
          child: ActionMark(
            glyph: operation.glyph,
            running: operation.running,
            size: 19,
          ),
        ),
      if (pendingLabel != null)
        Tooltip(
          message: count > 0 ? '$pendingLabel · $count' : pendingLabel,
          child: ExcludeSemantics(
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: colors.workflowWarning.withValues(alpha: .12),
                borderRadius: BorderRadius.circular(colors.core.radius.pill),
              ),
              child: Padding(
                padding:
                    EdgeInsets.symmetric(horizontal: gap.xs, vertical: gap.xxs),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.help_outline_rounded,
                      size: 15, color: colors.workflowWarning),
                  if (count > 0) ...[
                    SizedBox(width: gap.xxs),
                    Text('$count',
                        style: context.uiType(12,
                            color: colors.workflowWarning,
                            weight: FontWeight.w600)),
                  ],
                ]),
              ),
            ),
          ),
        ),
      if (terminal == MessageStatus.failed)
        Tooltip(
            message: '失败',
            child: Icon(Icons.error_outline_rounded,
                color: colors.semantic.state.error, size: 18)),
      if (terminal == MessageStatus.interrupted)
        Tooltip(
            message: '已中断',
            child: Icon(Icons.pause_circle_outline_rounded,
                color: colors.secondaryText, size: 18)),
      if (resultId != null)
        Tooltip(
          message: '有新结果',
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: colors.workflowRunning,
              shape: BoxShape.circle,
            ),
            child: const SizedBox.square(dimension: 8),
          ),
        ),
    ]);
  }
}

/// A list row whose press tint comes from [AppPressFeedback] at pointer down
/// instead of the delayed list ink.
class _InklessListTile extends StatelessWidget {
  const _InklessListTile({
    super.key,
    required this.title,
    this.subtitle,
    this.contentPadding,
    this.onTap,
  });

  final Widget title;
  final Widget? subtitle;
  final EdgeInsetsGeometry? contentPadding;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => AppPressFeedback(
        enabled: onTap != null,
        pressedScale: 1,
        child: Theme(
          data: Theme.of(context).copyWith(highlightColor: Colors.transparent),
          child: ListTile(
            contentPadding: contentPadding,
            title: title,
            subtitle: subtitle,
            onTap: onTap,
          ),
        ),
      );
}
