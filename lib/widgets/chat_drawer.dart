import 'dart:async';

import 'package:ai_chat/constants/route_constant.dart';
import 'package:ai_chat/theme/app_control_style.dart';
import 'package:ai_chat/theme/app_radius.dart';
import 'package:ai_chat/theme/app_spacing.dart';
import 'package:ai_chat/theme/app_theme_context.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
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
import '../storage/local_chat_history.dart';
import 'assistant_avatar.dart';
import 'conversation_actions_sheet.dart';
import 'shared/app_chat_icons.dart';
import 'shared/app_icon.dart';
import 'shared/app_menu.dart';
import 'shared/app_press_feedback.dart';
import 'shared/app_surface.dart';
import 'shared/app_toolbar_button.dart';
import 'task_notification_entry.dart';

/// Incremented by keyboard shortcuts to expand and focus the sidebar search.
final drawerSearchRequestProvider = StateProvider<int>((ref) => 0);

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
        recent => LucideIcons.history,
        pending => AppChatIcon.pending.icon,
        running => LucideIcons.loader,
        newResult => LucideIcons.messageSquareDot,
      };
  final String label;

  bool includes(_DrawerGroupClassification activity) => switch (this) {
        recent => true,
        pending => activity.hasPending,
        running => activity.isRunning,
        newResult => activity.hasNewResult,
      };
}

typedef _DrawerGroupClassification = ({
  bool hasPending,
  bool isRunning,
  bool hasNewResult,
});

sealed class _DrawerListEntry {
  const _DrawerListEntry();
}

final class _DrawerEmptyMessageEntry extends _DrawerListEntry {
  const _DrawerEmptyMessageEntry(this.message, {required this.centered});

  final String message;
  final bool centered;
}

final class _DrawerDraftGroupEntry extends _DrawerListEntry {
  const _DrawerDraftGroupEntry(this.group);

  final ChatGroup group;
}

final class _DrawerSectionHeaderEntry extends _DrawerListEntry {
  const _DrawerSectionHeaderEntry(this.title);

  final String title;
}

final class _DrawerGroupEntry extends _DrawerListEntry {
  const _DrawerGroupEntry(this.group, {required this.grouped});

  final ChatGroup group;
  final bool grouped;
}

final class _DrawerHitsStatusEntry extends _DrawerListEntry {
  const _DrawerHitsStatusEntry({
    required this.isLoading,
    required this.hasError,
  });

  final bool isLoading;
  final bool hasError;
}

final class _DrawerHistoryHitEntry extends _DrawerListEntry {
  const _DrawerHistoryHitEntry(this.hit);

  final HistoryHit hit;
}

class _ChatDrawerState extends ConsumerState<ChatDrawer> {
  final _search = TextEditingController();
  final _searchFocusNode = FocusNode();
  bool _searchOpen = false;
  bool _showArchive = false;
  bool _openingAssistant = false;
  _TaskFilter _filter = _TaskFilter.recent;

  void _close() {
    if (!widget.persistent) Scaffold.maybeOf(context)?.closeDrawer();
  }

  void _openSearch() {
    if (!_searchOpen) {
      setState(() => _searchOpen = true);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _searchOpen) _searchFocusNode.requestFocus();
    });
  }

  void _closeSearch() {
    _searchFocusNode.unfocus();
    if (_searchOpen || _search.text.isNotEmpty) {
      setState(() {
        _search.clear();
        _searchOpen = false;
      });
    }
  }

  void _toggleSearch() {
    if (_searchOpen) {
      _closeSearch();
    } else {
      _openSearch();
    }
  }

  void _createNewConversation() {
    _searchFocusNode.unfocus();
    if (_searchOpen ||
        _search.text.isNotEmpty ||
        _showArchive ||
        _filter != _TaskFilter.recent) {
      setState(() {
        _search.clear();
        _searchOpen = false;
        _showArchive = false;
        _filter = _TaskFilter.recent;
      });
    }
    _close();
    unawaited(ref.read(chatControllerProvider).createNewGroup());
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
    _searchFocusNode.dispose();
    _search.dispose();
    super.dispose();
  }

  List<({String? title, List<ChatGroup> groups})> _buildSections(
    List<ChatGroup> visibleGroups,
    Map<int, ChatPlacement> placements,
    Map<int, _DrawerGroupClassification> activities,
  ) {
    final attention = <ChatGroup>[];
    final pinned = <ChatGroup>[];
    final today = <ChatGroup>[];
    final yesterday = <ChatGroup>[];
    final recentWeek = <ChatGroup>[];
    final earlier = <ChatGroup>[];

    final now = DateTime.now();
    final todayStart = DateTime(now.year, now.month, now.day);
    final yesterdayStart = todayStart.subtract(const Duration(days: 1));
    final weekStart = todayStart.subtract(const Duration(days: 7));

    for (final group in visibleGroups) {
      final id = group.id;
      final activity = id == null ? null : activities[id];
      final needsAttention =
          activity != null && (activity.hasPending || activity.isRunning);
      if (needsAttention) {
        attention.add(group);
        continue;
      }
      if (placements[id] == ChatPlacement.pinned) {
        pinned.add(group);
        continue;
      }
      final at = group.lastMessageAt;
      if (!at.isBefore(todayStart)) {
        today.add(group);
      } else if (!at.isBefore(yesterdayStart)) {
        yesterday.add(group);
      } else if (!at.isBefore(weekStart)) {
        recentWeek.add(group);
      } else {
        earlier.add(group);
      }
    }

    return [
      if (attention.isNotEmpty)
        (title: '进行中与待处理 · ${attention.length}', groups: attention),
      if (pinned.isNotEmpty) (title: '置顶', groups: pinned),
      if (today.isNotEmpty) (title: '今天', groups: today),
      if (yesterday.isNotEmpty) (title: '昨天', groups: yesterday),
      if (recentWeek.isNotEmpty) (title: '近 7 天', groups: recentWeek),
      if (earlier.isNotEmpty) (title: '更早', groups: earlier),
    ];
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(drawerSearchRequestProvider, (_, __) => _openSearch());

    final allGroups = ref.watch(groupsProvider);
    final assistantService = ref.watch(assistantTaskServiceProvider);
    final assistantAvailable = assistantService != null;
    final assistantHomeId =
        assistantAvailable ? ref.watch(assistantHomeGroupIdProvider) : null;
    final assistantName =
        assistantAvailable ? ref.watch(assistantDisplayNameProvider) : null;
    final groups = assistantHomeId == null
        ? allGroups
        : allGroups.where((group) => group.id != assistantHomeId).toList();
    final currentGroup = ref.watch(currentGroupProvider);
    final artifactLibraryAvailable =
        ref.watch(artifactLibraryAvailableProvider);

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
    final activities = <int, _DrawerGroupClassification>{
      for (final group in groups)
        if (group.id case final id?)
          id: ref.watch(_drawerActivityProvider(id).select(
            (a) => (
              hasPending: a.pendingLabel != null,
              isRunning: a.operation != null,
              hasNewResult: a.resultId != null,
            ),
          )),
    };
    int countFor(_TaskFilter filter) => switch (filter) {
          _TaskFilter.recent => 0,
          _ => activities.values.where(filter.includes).length,
        };
    final results = query.isEmpty || taskFilter
        ? null
        : ref.watch(archivedOnly
            ? archivedHistorySearchProvider(_search.text.trim())
            : chatHistorySearchProvider(_search.text.trim()));
    final hits = results?.valueOrNull ?? const [];
    final filterGroups = taskFilter
        ? groups.where((group) {
            final id = group.id;
            final activity = id == null ? null : activities[id];
            return activity != null && _filter.includes(activity);
          }).toList(growable: false)
        : groups;
    bool isWorkerGroup(ChatGroup group) =>
        group.id != null && assistantService?.isWorkerGroup(group.id!) == true;
    final allVisibleGroups = visibleConversations(filterGroups, placements,
        query: query, archivedOnly: archivedOnly, includeArchived: taskFilter);
    final hideWorkerGroups = query.isEmpty && !archivedOnly && !taskFilter;
    final visibleGroups = hideWorkerGroups
        ? allVisibleGroups
            .where((group) =>
                !isWorkerGroup(group) || currentGroup?.id == group.id)
            .toList(growable: false)
        : allVisibleGroups;
    final showDraftGroup = !archivedOnly &&
        !taskFilter &&
        currentGroup != null &&
        currentGroup.id == null &&
        currentGroup.title.toLowerCase().contains(query);
    final useGroupedSections = !archivedOnly && !taskFilter && query.isEmpty;
    final sections = useGroupedSections
        ? _buildSections(visibleGroups, placements, activities)
        : [
            if (visibleGroups.isNotEmpty)
              (title: null as String?, groups: visibleGroups),
          ];
    final showSearchTrigger =
        groups.isNotEmpty || _searchOpen || _search.text.isNotEmpty;
    final showSearchBar = _searchOpen || _search.text.isNotEmpty;
    final hasPrimaryNav = assistantAvailable || artifactLibraryAvailable;

    ref.listen(chatListPlacementProvider, (_, next) {
      if (_showArchive && !next.containsValue(ChatPlacement.archived)) {
        setState(() => _showArchive = false);
      }
    });
    final width = MediaQuery.sizeOf(context).width;
    final compact = MediaQuery.textScalerOf(context).scale(14) > 19;

    Widget buildGroupTile(ChatGroup group, {required bool grouped}) {
      final isSelected = currentGroup?.id == group.id;
      final isExternal = !group.isLocal;
      final placement = placements[group.id] ?? ChatPlacement.recent;
      final isAssistantWorker =
          group.id != null && assistantService?.isWorkerGroup(group.id!) == true;
      return _DrawerGroupTile(
        key: ValueKey('drawer-chat-${group.id}'),
        groupId: group.id,
        title: group.title,
        placement: placement,
        showPinnedMark: !grouped && placement == ChatPlacement.pinned,
        relativeTime: grouped ? null : _formatDateTime(group.lastMessageAt),
        badgeLabel: isExternal
            ? group.backendId.toUpperCase()
            : isAssistantWorker
                ? '${assistantName ?? '小伴'}交办'
                : null,
        isSelected: isSelected,
        enabled: true,
        onTap: () {
          final id = group.id;
          if (_filter == _TaskFilter.newResult && id != null) {
            final resultId = ref.read(_drawerActivityProvider(id)).resultId;
            if (resultId != null) {
              _openResult(group, resultId);
              return;
            }
          }
          chatController.selectGroup(group);
          _close();
        },
        onLongPress: () => showConversationActions(context, ref, group),
      );
    }

    final entries = <_DrawerListEntry>[
      if (visibleGroups.isEmpty &&
          !showDraftGroup &&
          query.isEmpty &&
          !taskFilter &&
          !archivedOnly)
        const _DrawerEmptyMessageEntry('暂无历史对话', centered: true),
      if ((query.isNotEmpty || taskFilter) &&
          visibleGroups.isEmpty &&
          hits.isEmpty &&
          results?.isLoading != true &&
          results?.hasError != true &&
          !showDraftGroup)
        _DrawerEmptyMessageEntry(
          query.isNotEmpty
              ? '没有匹配的对话'
              : switch (_filter) {
                  _TaskFilter.pending => '暂无待处理的对话',
                  _TaskFilter.running => '暂无进行中的对话',
                  _TaskFilter.newResult => '暂无新结果',
                  _TaskFilter.recent => '没有匹配的对话',
                },
          centered: false,
        ),
      if (showDraftGroup) _DrawerDraftGroupEntry(currentGroup),
      for (final section in sections) ...[
        if (section.title case final heading?)
          _DrawerSectionHeaderEntry(heading),
        for (final group in section.groups)
          _DrawerGroupEntry(group, grouped: useGroupedSections),
      ],
      if (query.isNotEmpty &&
          (hits.isNotEmpty ||
              results?.isLoading == true ||
              results?.hasError == true))
        _DrawerHitsStatusEntry(
          isLoading: results?.isLoading == true,
          hasError: results?.hasError == true,
        ),
      for (final hit in hits) _DrawerHistoryHitEntry(hit),
    ];

    Widget buildEntry(_DrawerListEntry entry) => switch (entry) {
          _DrawerEmptyMessageEntry(:final message, :final centered) => Padding(
              padding: centered
                  ? EdgeInsets.symmetric(
                      vertical: spacing.xl, horizontal: spacing.md)
                  : EdgeInsets.all(spacing.md),
              child: Text(
                message,
                textAlign: centered ? TextAlign.center : TextAlign.start,
                style: context.captionStyle,
              ),
            ),
          _DrawerDraftGroupEntry(:final group) => _DrawerGroupTile(
              groupId: null,
              title: group.title,
              relativeTime: '新对话',
              badgeLabel:
                  group.isLocal ? null : group.backendId.toUpperCase(),
              isSelected: true,
              enabled: false,
            ),
          _DrawerSectionHeaderEntry(:final title) =>
            _DrawerSectionHeader(title: title),
          _DrawerGroupEntry(:final group, :final grouped) =>
            buildGroupTile(group, grouped: grouped),
          _DrawerHitsStatusEntry(:final isLoading, :final hasError) => Padding(
              padding: EdgeInsets.all(spacing.md),
              child: isLoading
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
                      hasError ? '暂时无法搜索本地消息' : '本地消息',
                      style: context.captionStyle,
                    ),
            ),
          _DrawerHistoryHitEntry(:final hit) => _InklessListTile(
              key: ValueKey('history-hit-${hit.messageId}'),
              contentPadding: EdgeInsets.symmetric(horizontal: spacing.md),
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
        };

    final content = SafeArea(
      child: Column(
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(
                spacing.xl, spacing.xs, spacing.md, spacing.xs),
            child: Row(
              children: [
                Expanded(
                  child: Semantics(
                    header: true,
                    onDismiss: widget.persistent ? null : _close,
                    child: Text('对话',
                        style: context.uiType(22, weight: FontWeight.w600)),
                  ),
                ),
                if (showSearchTrigger)
                  _DrawerIconButton(
                    key: const ValueKey('drawer-search-button'),
                    icon: LucideIcons.search,
                    tooltip: _searchOpen ? '关闭搜索' : '搜索对话',
                    active: _searchOpen,
                    onPressed: _toggleSearch,
                  ),
                _DrawerShortcut(
                  key: const ValueKey('drawer-new-chat'),
                  action: AppChatIcon.newChat,
                  onPressed: _createNewConversation,
                ),
              ],
            ),
          ),
          AnimatedSize(
            duration: context.motionDuration(colors.core.motion.quick),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: showSearchBar
                ? Padding(
                    padding: EdgeInsets.fromLTRB(
                        spacing.md, 0, spacing.md, spacing.sm),
                    child: CallbackShortcuts(
                      bindings: {
                        const SingleActivator(LogicalKeyboardKey.escape):
                            _closeSearch,
                      },
                      child: TextField(
                        key: const ValueKey('chat-drawer-search'),
                        controller: _search,
                        focusNode: _searchFocusNode,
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
                              EdgeInsets.symmetric(vertical: spacing.sm),
                          prefixIcon: const Icon(LucideIcons.search, size: 18),
                          suffixIcon: IconButton(
                            tooltip:
                                _search.text.isEmpty ? '关闭搜索' : '清除搜索',
                            icon: const Icon(LucideIcons.x, size: 18),
                            onPressed: _search.text.isEmpty
                                ? _closeSearch
                                : () => setState(_search.clear),
                          ),
                        ),
                      ),
                    ),
                  )
                : const SizedBox.shrink(),
          ),
          if (hasPrimaryNav) ...[
            Padding(
              padding:
                  EdgeInsets.fromLTRB(spacing.md, 0, spacing.md, spacing.xs),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                spacing: spacing.xxs / 2,
                children: [
                  if (assistantAvailable)
                    _AssistantDrawerEntry(
                      name: assistantName!,
                      homeGroupId: assistantHomeId,
                      selected: assistantHomeId != null &&
                          currentGroup?.id == assistantHomeId,
                      onOpen: _openAssistant,
                    ),
                  if (artifactLibraryAvailable)
                    _DrawerNavEntry(
                      key: const ValueKey('drawer-artifact-library'),
                      icon: AppChatIcon.library.icon,
                      label: AppChatIcon.library.label,
                      onTap: () {
                        _close();
                        Navigator.of(context).push<void>(MaterialPageRoute(
                          builder: (_) => const ArtifactLibraryPage(),
                        ));
                      },
                    ),
                ],
              ),
            ),
            Padding(
              padding: EdgeInsets.symmetric(horizontal: spacing.lg),
              child: Divider(height: 1, color: colors.divider),
            ),
          ],
          Expanded(
            child: CustomScrollView(
              slivers: [
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(
                      spacing.md, spacing.xs, spacing.md, 0),
                  sliver: SliverToBoxAdapter(
                    child: (groups.isNotEmpty || showDraftGroup)
                        ? ConstrainedBox(
                            constraints: const BoxConstraints(minHeight: 40),
                            child: Row(children: [
                              Expanded(
                                child: Align(
                                  alignment: AlignmentDirectional.centerStart,
                                  child: AppMenuButton<_TaskFilter>(
                                    key: const ValueKey('drawer-task-filter'),
                                    tooltip: '筛选任务会话',
                                    selectedValue:
                                        archivedOnly ? null : _filter,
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
                                          label: switch (countFor(filter)) {
                                            > 0 && final count =>
                                              '${filter.label} · $count',
                                            _ => filter.label,
                                          },
                                        ),
                                    ],
                                    child: Padding(
                                      padding: EdgeInsets.symmetric(
                                          horizontal: spacing.sm),
                                      child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Flexible(
                                              child: Text(
                                                archivedOnly
                                                    ? '已归档'
                                                    : !taskFilter &&
                                                            query.isNotEmpty
                                                        ? '搜索结果'
                                                        : _filter.label,
                                                style: context.uiType(14,
                                                    weight: FontWeight.w600,
                                                    color: taskFilter
                                                        ? colors.semantic
                                                            .interaction.focus
                                                        : colors.secondaryText),
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                            ),
                                            SizedBox(width: spacing.xxs),
                                            Icon(LucideIcons.chevronDown,
                                                size: 16,
                                                color: colors.secondaryText),
                                          ]),
                                    ),
                                  ),
                                ),
                              ),
                              if (taskFilter && !archivedOnly)
                                TextButton(
                                  key: const ValueKey('drawer-clear-filter'),
                                  onPressed: () => setState(
                                      () => _filter = _TaskFilter.recent),
                                  style: TextButton.styleFrom(
                                    foregroundColor: colors.secondaryText,
                                    textStyle: context.uiType(13,
                                        weight: FontWeight.w500),
                                  ),
                                  child: const Text('清除'),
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
                                    textStyle: context.uiType(13,
                                        weight: FontWeight.w500),
                                  ),
                                  child: Text(archivedOnly
                                      ? '返回列表'
                                      : '已归档 · $archiveCount'),
                                ),
                            ]),
                          )
                        : const SizedBox.shrink(),
                  ),
                ),
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(
                      spacing.md, 0, spacing.md, spacing.md),
                  sliver: SliverList.builder(
                    itemCount: entries.length,
                    itemBuilder: (_, index) => buildEntry(entries[index]),
                  ),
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
                  const TaskNotificationEntry(),
                const Spacer(),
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
}

class _DrawerSectionHeader extends StatelessWidget {
  const _DrawerSectionHeader({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    final colors = context.appThemeSpec;
    final gap = colors.core.spacing;
    return Padding(
      padding: EdgeInsets.fromLTRB(gap.md, gap.sm, gap.md, gap.xxs),
      child: Text(
        title,
        style: context.uiType(12,
            weight: FontWeight.w600, color: colors.secondaryText),
      ),
    );
  }
}

class _DrawerNavEntry extends StatelessWidget {
  const _DrawerNavEntry({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final border = BorderRadius.circular(spec.core.radius.lg);
    return AppPressFeedback(
      pressedScale: 1,
      shape: RoundedRectangleBorder(borderRadius: border),
      child: Material(
        color: Colors.transparent,
        borderRadius: border,
        child: Semantics(
          button: true,
          child: InkWell(
            borderRadius: border,
            highlightColor: Colors.transparent,
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Padding(
                padding:
                    EdgeInsets.symmetric(horizontal: gap.md, vertical: gap.xs),
                child: Row(spacing: gap.sm, children: [
                  SizedBox(
                    width: 28,
                    child: Center(
                      child: Icon(icon,
                          size: AppIconSize.md, color: spec.primaryText),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.uiType(15, weight: FontWeight.w500),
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

class _AssistantDrawerEntry extends StatelessWidget {
  const _AssistantDrawerEntry({
    required this.name,
    required this.homeGroupId,
    required this.selected,
    required this.onOpen,
  });

  final String name;
  final int? homeGroupId;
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
                  const _AssistantDelegatedBadge(),
                  if (homeGroupId case final id?) _Activity(groupId: id),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _AssistantDelegatedBadge extends ConsumerWidget {
  const _AssistantDelegatedBadge();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final summary = ref.watch(assistantActiveTaskSummaryProvider);
    final total =
        summary.runningCount + summary.queuedCount + summary.awaitingUserCount;
    if (total <= 0) return const SizedBox.shrink();
    final awaiting = summary.awaitingUserCount;
    final isWarning = awaiting > 0;
    final label = isWarning ? '$awaiting 待处理' : '$total 进行中';
    final tooltip = isWarning
        ? '已交办的任务，$awaiting 项待处理'
        : '已交办的任务，$total 项进行中';
    return Tooltip(
      message: tooltip,
      child: KeyedSubtree(
        key: const ValueKey('drawer-assistant-task-badge'),
        child: AppBadge(
          label: label,
          tone: isWarning ? AppBadgeTone.warning : AppBadgeTone.active,
        ),
      ),
    );
  }
}

class _DrawerIconButton extends StatelessWidget {
  const _DrawerIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.active = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final foreground =
        active ? spec.semantic.interaction.focus : spec.primaryText;
    return AppPressFeedback(
      shape: const CircleBorder(),
      child: IconButton(
        tooltip: tooltip,
        icon: Icon(icon, size: AppIconSize.md),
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

class _DrawerShortcut extends StatelessWidget {
  const _DrawerShortcut({
    super.key,
    required this.action,
    required this.onPressed,
  });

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

class _DrawerGroupTile extends ConsumerStatefulWidget {
  final int? groupId;
  final String title;
  final String? relativeTime;
  final String? badgeLabel;
  final bool isSelected;
  final bool enabled;
  final bool showPinnedMark;
  final ChatPlacement placement;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  const _DrawerGroupTile({
    super.key,
    this.placement = ChatPlacement.recent,
    this.showPinnedMark = false,
    required this.groupId,
    required this.title,
    this.relativeTime,
    this.badgeLabel,
    required this.isSelected,
    required this.enabled,
    this.onTap,
    this.onLongPress,
  });

  @override
  ConsumerState<_DrawerGroupTile> createState() => _DrawerGroupTileState();
}

class _DrawerGroupTileState extends ConsumerState<_DrawerGroupTile> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.appThemeSpec;
    final spacing = colors.core.spacing;
    final id = widget.groupId;
    final compact = MediaQuery.textScalerOf(context).scale(14) > 19;
    final paused = id != null &&
        ref.watch(canPauseMemoryProvider) &&
        ref.watch(memoryPausedProvider(id));
    final activity = id == null ? null : ref.watch(_drawerActivityProvider(id));
    final hasActivity = activity != null &&
        (activity.operation != null ||
            activity.pendingLabel != null ||
            activity.terminal != null ||
            activity.resultId != null);
    final showActions =
        widget.onLongPress != null && (widget.isSelected || _hovered);
    final showInlineActivity = id != null && !compact && hasActivity;
    final showSubtitleActivity = id != null && compact && hasActivity;
    final hasSubtitle = widget.showPinnedMark ||
        widget.placement == ChatPlacement.archived ||
        paused ||
        widget.relativeTime != null ||
        widget.badgeLabel != null ||
        showSubtitleActivity;

    final radius = BorderRadius.circular(colors.core.radius.lg);
    final trailing = showActions || showInlineActivity
        ? Row(mainAxisSize: MainAxisSize.min, children: [
            if (showInlineActivity) _Activity(groupId: id),
            if (showActions)
              AppToolbarButton(
                buttonKey: ValueKey('drawer-actions-$id'),
                tooltip: '管理对话',
                secondary: true,
                icon: LucideIcons.ellipsis,
                onPressed: widget.onLongPress,
              ),
          ])
        : null;

    return Padding(
      padding: EdgeInsets.symmetric(vertical: spacing.xxs / 2),
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: AppPressFeedback(
          enabled:
              widget.enabled && (widget.onTap != null || widget.onLongPress != null),
          pressedScale: 1,
          shape: RoundedRectangleBorder(borderRadius: radius),
          child: Material(
            borderRadius: radius,
            animationDuration: context.motionDuration(colors.core.motion.quick),
            color: widget.isSelected
                ? colors.userBubbleSurface
                : Colors.transparent,
            // The row tint above replaces the delayed list ink.
            child: Theme(
              data:
                  Theme.of(context).copyWith(highlightColor: Colors.transparent),
              child: ListTile(
                dense: !hasSubtitle,
                visualDensity:
                    hasSubtitle ? VisualDensity.standard : VisualDensity.compact,
                shape: RoundedRectangleBorder(
                    borderRadius:
                        BorderRadius.circular(colors.core.radius.lg)),
                contentPadding: EdgeInsets.only(
                  left: spacing.md,
                  right: showActions ? spacing.xxs : spacing.md,
                ),
                selected: widget.isSelected,
                selectedTileColor: Colors.transparent,
                horizontalTitleGap: spacing.xxs,
                minVerticalPadding: hasSubtitle ? spacing.sm : spacing.xs,
                trailing: trailing,
                title: Text(
                  widget.title,
                  style: context.uiType(15,
                      weight: widget.isSelected
                          ? FontWeight.w600
                          : FontWeight.w400),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: !hasSubtitle
                    ? null
                    : Padding(
                        padding: EdgeInsets.only(top: spacing.xxs),
                        child: Wrap(
                          spacing: spacing.xs,
                          runSpacing: spacing.xxs,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            if (widget.showPinnedMark)
                              Icon(LucideIcons.pin,
                                  semanticLabel: '已置顶',
                                  size: 14,
                                  color: colors.secondaryText),
                            if (widget.placement == ChatPlacement.archived)
                              Icon(LucideIcons.archive,
                                  semanticLabel: '已归档',
                                  size: 15,
                                  color: colors.secondaryText),
                            if (paused)
                              Tooltip(
                                message: '自动记忆已暂停',
                                child: Icon(LucideIcons.circlePause,
                                    size: 15, color: colors.secondaryText),
                              ),
                            if (widget.relativeTime case final time?)
                              Text(time,
                                  style: context.uiType(12,
                                      color: colors.secondaryText)),
                            if (showSubtitleActivity) _Activity(groupId: id),
                            if (widget.badgeLabel case final label?)
                              Text(label,
                                  style: context.uiType(12,
                                      color: colors.secondaryText,
                                      weight: FontWeight.w500)),
                          ],
                        ),
                      ),
                enabled: widget.enabled,
                onTap: widget.onTap,
                onLongPress: widget.onLongPress,
              ),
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
                  Icon(LucideIcons.circleHelp,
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
            child: Icon(LucideIcons.circleAlert,
                color: colors.semantic.state.error, size: 18)),
      if (terminal == MessageStatus.interrupted)
        Tooltip(
            message: '已中断',
            child: Icon(LucideIcons.circlePause,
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
