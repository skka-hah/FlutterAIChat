import 'package:ai_chat/constants/route_constant.dart';
import 'package:ai_chat/theme/app_control_style.dart';
import 'package:ai_chat/theme/app_radius.dart';
import 'package:ai_chat/theme/app_spacing.dart';
import 'package:ai_chat/theme/app_theme_context.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/chat_group.dart';
import '../models/chat_message.dart';
import '../models/interaction/question_card_payload.dart';
import '../models/response/message_content_type.dart';
import '../providers/chat_providers.dart';
import '../providers/chat_history_providers.dart';
import '../providers/chat_list_placement_provider.dart';
import '../providers/memory_providers.dart';
import '../providers/pending_decision_providers.dart';
import '../services/agent_run_manager.dart';
import 'conversation_actions_sheet.dart';
import 'conversation_files_sheet.dart';
import 'shared/app_toolbar_button.dart';

/// Conversation titles and matching local user or final-answer excerpts.
class ChatDrawer extends ConsumerStatefulWidget {
  const ChatDrawer({super.key, this.persistent = false});

  /// A desktop sidebar stays mounted alongside the conversation.
  final bool persistent;

  @override
  ConsumerState<ChatDrawer> createState() => _ChatDrawerState();
}

class _ChatDrawerState extends ConsumerState<ChatDrawer> {
  final _search = TextEditingController();
  bool _showArchive = false;

  void _close() {
    if (!widget.persistent) Scaffold.maybeOf(context)?.closeDrawer();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final groups = ref.watch(groupsProvider);
    final currentGroup = ref.watch(currentGroupProvider);
    final isLocalBackend = currentGroup?.backendId == localAgentBackendId;
    final currentRuntime = ref.watch(currentSessionRuntimeConfigProvider);
    final sendPhase = ref.watch(sendPhaseProvider);
    final isSendInFlight = sendPhase != ChatSendPhase.idle;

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
    final results = query.isEmpty
        ? null
        : ref.watch(archivedOnly
            ? archivedHistorySearchProvider(_search.text.trim())
            : chatHistorySearchProvider(_search.text.trim()));
    final hits = results?.valueOrNull ?? const [];
    final visibleGroups = visibleConversations(groups, placements,
        query: query, archivedOnly: archivedOnly);
    final showDraftGroup = !archivedOnly &&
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
    void newConversation() {
      _close();
      chatController.createNewGroup();
    }

    void files() {
      _close();
      showConversationFiles(context, currentGroup!.id!);
    }

    final content = SafeArea(
      child: Column(
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(
                spacing.xl, spacing.sm, spacing.md, spacing.sm),
            child: Row(
              children: [
                Expanded(
                    child: Text('对话',
                        style: context.uiType(22, weight: FontWeight.w600))),
                if (compact)
                  AppToolbarButton(
                    icon: CupertinoIcons.square_pencil,
                    tooltip: '新建对话',
                    onPressed: newConversation,
                    secondary: true,
                  )
                else
                  TextButton(
                    style: TextButton.styleFrom(
                      foregroundColor: colors.workflowRunning,
                      backgroundColor:
                          colors.workflowRunning.withValues(alpha: .1),
                      shape: const StadiumBorder(),
                      minimumSize: const Size(0, 44),
                      padding: EdgeInsets.symmetric(horizontal: spacing.lg),
                    ),
                    onPressed: newConversation,
                    child: const Text('新建对话'),
                  ),
                if (!widget.persistent)
                  AppToolbarButton(
                    icon: Icons.close_rounded,
                    tooltip: '收起侧栏',
                    secondary: true,
                    onPressed: _close,
                  ),
              ],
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
                        child: Padding(
                          padding: EdgeInsets.only(left: spacing.md),
                          child: Text(
                            archivedOnly
                                ? '已归档'
                                : query.isEmpty
                                    ? '最近'
                                    : '搜索结果',
                            style: context.captionStyle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                      if (archiveCount > 0)
                        TextButton(
                          key: const ValueKey('drawer-archive-filter'),
                          onPressed: () =>
                              setState(() => _showArchive = !archivedOnly),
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
                if (query.isNotEmpty &&
                    visibleGroups.isEmpty &&
                    hits.isEmpty &&
                    results?.isLoading != true &&
                    results?.hasError != true &&
                    !showDraftGroup)
                  Padding(
                    padding: EdgeInsets.all(spacing.md),
                    child: Text('没有匹配的对话', style: context.captionStyle),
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
                  final isExternal = group.backendId != localAgentBackendId;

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
                  ListTile(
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
                spacing.md, spacing.xs, spacing.md, spacing.md),
            child: Material(
              color: colors.paper,
              surfaceTintColor: Colors.transparent,
              elevation: 3,
              shadowColor: colors.core.elevation.shadowColor,
              borderRadius: BorderRadius.circular(radius.lg + spacing.xxs),
              child: Padding(
                padding: EdgeInsets.all(spacing.xxs),
                child: Row(children: [
                  Expanded(
                      child: TextButton(
                    style: TextButton.styleFrom(
                      foregroundColor: colors.primaryText,
                      backgroundColor: colors.structuredSurface,
                      minimumSize: const Size(0, 46),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(radius.lg)),
                    ),
                    onPressed: () {
                      _close();
                      Navigator.pushNamed(context, RouteConstant.settingsPage);
                    },
                    child: const Text('设置'),
                  )),
                  if (isLocalBackend && currentGroup?.id != null)
                    if (compact)
                      AppToolbarButton(
                        icon: Icons.folder_open_outlined,
                        tooltip: '对话文件',
                        secondary: true,
                        onPressed: files,
                      )
                    else
                      Expanded(
                          child: TextButton(
                        style: TextButton.styleFrom(
                            foregroundColor: colors.primaryText),
                        onPressed: files,
                        child: const Text('对话文件'),
                      )),
                  AppToolbarButton(
                    icon: Icons.bug_report_outlined,
                    secondary: true,
                    tooltip: '调试中心',
                    onPressed: isSendInFlight
                        ? null
                        : () {
                            _close();
                            Navigator.pushNamed(
                                context, RouteConstant.debugHubPage);
                          },
                  ),
                ]),
              ),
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
    return Padding(
      padding: EdgeInsets.symmetric(vertical: spacing.xxs / 2),
      child: Material(
        borderRadius: BorderRadius.circular(colors.core.radius.lg),
        animationDuration: context.motionDuration(colors.core.motion.quick),
        color: isSelected ? colors.userBubbleSurface : Colors.transparent,
        child: ListTile(
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(colors.core.radius.lg)),
          contentPadding: EdgeInsets.only(left: spacing.md, right: spacing.xxs),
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
    );
  }
}

/// A running operation and questions can coexist. Only the live tail of this
/// conversation can supply local question counts, never the reader's old page.
class _Activity extends ConsumerWidget {
  const _Activity({required this.groupId});
  final int groupId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.appThemeSpec;
    final gap = colors.core.spacing;
    final phase = ref
        .watch(chatSendStateForGroupProvider(groupId).select((s) => s.phase));
    // The radial activity mark stays distinct from the nearby ellipsis menu.
    final running = switch (phase) {
      ChatSendPhase.queued => (ActionGlyph.history, '排队中'),
      ChatSendPhase.preparing => (ActionGlyph.thinking, '准备中'),
      ChatSendPhase.executingTool => (ActionGlyph.process, '执行中'),
      ChatSendPhase.streamingResponse => (ActionGlyph.thinking, '生成中'),
      ChatSendPhase.awaitingConfirmation || ChatSendPhase.idle => null,
    };
    final latest = ref.watch(messagesForGroupProvider(groupId)
        .select((messages) => messages.lastOrNull));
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
    final pendingLabel =
        hasQuestion || backend.any((e) => e.questions.isNotEmpty)
            ? '待回答'
            : restored
                ? '待处理'
                : '待确认';
    final terminal = running == null &&
            !hasPending &&
            latest?.isAssistant == true &&
            latest?.contentType == MessageContentType.plainText
        ? latest?.status
        : null;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      if (running != null)
        Tooltip(
          message: running.$2,
          child: ActionMark(glyph: running.$1, running: true, size: 19),
        ),
      if (running != null && hasPending) SizedBox(width: gap.xs),
      if (hasPending)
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
    ]);
  }
}
