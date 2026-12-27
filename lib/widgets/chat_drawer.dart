import 'package:ai_chat/constants/route_constant.dart';
import 'package:ai_chat/theme/app_control_style.dart';
import 'package:ai_chat/theme/app_radius.dart';
import 'package:ai_chat/theme/app_spacing.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:ai_chat/widgets/shared/app_surface.dart';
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
import '../services/agent_run_manager.dart';
import 'conversation_actions_sheet.dart';
import 'conversation_files_sheet.dart';
import 'shared/app_toolbar_button.dart';

/// Conversation titles and matching local user or final-answer excerpts.
class ChatDrawer extends ConsumerStatefulWidget {
  const ChatDrawer({super.key});

  @override
  ConsumerState<ChatDrawer> createState() => _ChatDrawerState();
}

class _ChatDrawerState extends ConsumerState<ChatDrawer> {
  final _search = TextEditingController();
  bool _showArchive = false;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 获取所需状态
    final groups = ref.watch(groupsProvider);
    final currentGroup = ref.watch(currentGroupProvider);
    final isLocalBackend = currentGroup?.backendId == localAgentBackendId;
    final currentRuntime = ref.watch(currentSessionRuntimeConfigProvider);
    final sendPhase = ref.watch(sendPhaseProvider);
    final isSendInFlight = sendPhase != ChatSendPhase.idle;

    // 获取控制器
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
    final mediaQuery = MediaQuery.of(context);
    final screenWidth = mediaQuery.size.width;
    final isWideScreen = mediaQuery.size.shortestSide >= 600;
    final drawerWidth = screenWidth * (isWideScreen ? 0.4 : 0.8);

    return Drawer(
      width: drawerWidth,
      backgroundColor: colors.chatBackground,
      child: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: ListView(
                padding: EdgeInsets.fromLTRB(
                  spacing.lg,
                  spacing.lg,
                  spacing.lg,
                  spacing.md,
                ),
                children: [
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        'AI 助手',
                        style: TextStyle(
                          color: colors.primaryText,
                          fontSize: 23,
                          fontWeight: FontWeight.w600,
                          height: 1.05,
                        ),
                      ),
                      if (isLocalBackend && currentGroup?.id != null)
                        TextButton.icon(
                          icon: const Icon(Icons.folder_open_rounded, size: 19),
                          label: const Text('对话文件'),
                          style: TextButton.styleFrom(
                            foregroundColor: colors.secondaryText,
                            textStyle:
                                context.uiType(14, weight: FontWeight.w500),
                          ),
                          onPressed: () {
                            Scaffold.maybeOf(context)?.closeDrawer();
                            showConversationFiles(context, currentGroup!.id!);
                          },
                        ),
                    ],
                  ),
                  SizedBox(height: spacing.lg),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: chatController.createNewGroup,
                      icon: const Icon(Icons.add),
                      label: const Text('新建对话'),
                      style: FilledButton.styleFrom(
                        padding: EdgeInsets.symmetric(vertical: spacing.md),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(radius.md),
                        ),
                      ),
                    ),
                  ),
                  SizedBox(height: spacing.lg),
                  if (groups.isNotEmpty || _search.text.isNotEmpty) ...[
                    TextField(
                      key: const ValueKey('chat-drawer-search'),
                      controller: _search,
                      textInputAction: TextInputAction.search,
                      onChanged: (_) => setState(() {}),
                      style: context.uiType(14),
                      decoration: InputDecoration(
                        hintText: archivedOnly ? '搜索已归档对话' : '搜索标题和本地消息',
                        prefixIcon: const Icon(Icons.search_rounded, size: 20),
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
                  if (archiveCount > 0)
                    Row(children: [
                      Expanded(
                        child: Padding(
                          padding: EdgeInsets.only(left: spacing.md),
                          child: Text(
                            archivedOnly
                                ? '已归档'
                                : query.isEmpty
                                    ? '对话'
                                    : '搜索结果',
                            style: context.captionStyle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                      TextButton.icon(
                        key: const ValueKey('drawer-archive-filter'),
                        onPressed: () =>
                            setState(() => _showArchive = !archivedOnly),
                        icon: Icon(
                            archivedOnly
                                ? Icons.chevron_left_rounded
                                : Icons.archive_outlined,
                            size: 16),
                        label:
                            Text(archivedOnly ? '返回列表' : '已归档 · $archiveCount'),
                        style: TextButton.styleFrom(
                          foregroundColor: colors.secondaryText,
                          textStyle:
                              context.uiType(13, weight: FontWeight.w500),
                        ),
                      ),
                    ]),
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
                        Navigator.pop(context);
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
                        Navigator.pop(context);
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
                spacing.lg,
                spacing.sm,
                spacing.lg,
                spacing.md,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Divider(height: 1),
                  Row(
                    children: [
                      Expanded(
                        child: ListTile(
                          contentPadding:
                              EdgeInsets.symmetric(horizontal: spacing.md),
                          leading: Icon(Icons.settings_outlined,
                              size: 21, color: colors.secondaryText),
                          title: const Text('设置'),
                          enabled: !isSendInFlight,
                          onTap: isSendInFlight
                              ? null
                              : () {
                                  Navigator.pop(context);
                                  Navigator.pushNamed(
                                      context, RouteConstant.settingsPage);
                                },
                        ),
                      ),
                      AppToolbarButton(
                        icon: Icons.bug_report_outlined,
                        secondary: true,
                        tooltip: '调试中心',
                        onPressed: isSendInFlight
                            ? null
                            : () {
                                Navigator.pop(context);
                                Navigator.pushNamed(
                                    context, RouteConstant.debugHubPage);
                              },
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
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

  // Never infer an active run from old tool records or transient status text.
  Widget? _activity(WidgetRef ref, int id, ChatSendPhase phase) {
    switch (phase) {
      case ChatSendPhase.queued:
        return const AppBadge(label: '排队中', tone: AppBadgeTone.active);
      case ChatSendPhase.preparing:
        return const AppBadge(label: '准备中', tone: AppBadgeTone.active);
      case ChatSendPhase.executingTool:
        return const AppBadge(label: '执行中', tone: AppBadgeTone.active);
      case ChatSendPhase.streamingResponse:
        return const AppBadge(label: '生成中', tone: AppBadgeTone.active);
      case ChatSendPhase.awaitingConfirmation:
        final hasQuestions = ref.watch(
            chatBackendPendingInteractionsForSessionProvider(id).select(
                (pending) =>
                    pending.any((entry) => entry.questions.isNotEmpty)));
        return AppBadge(
            label: hasQuestions ? '待回答' : '待确认', tone: AppBadgeTone.warning);
      case ChatSendPhase.idle:
        // A local question releases the execution slot while retaining the turn.
        final latest = ref.watch(messagesForGroupProvider(id)
            .select((messages) => messages.lastOrNull));
        if (latest == null) {
          // Restored checkpoints may not have loaded their history yet.
          final run = ref.watch(agentRunManagerProvider).mainTurnForGroup(id);
          return run?.phase == AgentRunPhase.suspended
              ? const AppBadge(label: '待处理', tone: AppBadgeTone.warning)
              : null;
        }
        if (!latest.isAssistant) return null;
        if (latest.contentType == MessageContentType.askUserQuestionPrompt &&
            latest.payloadJson?['agentTurnId'] is int) {
          final status = latest.payloadJson?['status'];
          return status == null ||
                  status == QuestionCardPayloadStatus.awaitingResponse.name
              ? const AppBadge(label: '待回答', tone: AppBadgeTone.warning)
              : null;
        }
        if (latest.contentType != MessageContentType.plainText) return null;
        return switch (latest.status) {
          MessageStatus.failed =>
            const AppBadge(label: '失败', tone: AppBadgeTone.warning),
          MessageStatus.interrupted => const AppBadge(label: '已中断'),
          _ => null,
        };
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = Theme.of(context).extension<AppThemeSpec>()!;
    final spacing = Theme.of(context).extension<AppSpacing>()!;
    final id = groupId;
    final phase = id == null
        ? ChatSendPhase.idle
        : ref.watch(chatSendStateForGroupProvider(id).select((s) => s.phase));
    final activity = id == null ? null : _activity(ref, id, phase);
    final paused = id != null &&
        ref.watch(canPauseMemoryProvider) &&
        ref.watch(memoryPausedProvider(id));
    // Running status takes priority over the static placement indicator.
    final glyph = switch (phase) {
      ChatSendPhase.queued || ChatSendPhase.preparing => ActionGlyph.thinking,
      ChatSendPhase.executingTool => ActionGlyph.process,
      ChatSendPhase.streamingResponse => ActionGlyph.writing,
      ChatSendPhase.awaitingConfirmation || ChatSendPhase.idle => null,
    };
    return Padding(
      padding: EdgeInsets.symmetric(vertical: spacing.xxs),
      child: Material(
        color: Colors.transparent,
        child: ListTile(
          contentPadding: EdgeInsets.symmetric(horizontal: spacing.md),
          selected: isSelected,
          selectedTileColor: colors.userBubbleSurface,
          horizontalTitleGap: spacing.sm,
          minLeadingWidth: 20,
          minVerticalPadding: spacing.sm,
          leading: glyph != null
              ? ActionMark(glyph: glyph, running: true, size: 20)
              : switch (placement) {
                  ChatPlacement.pinned => Icon(Icons.push_pin_rounded,
                      semanticLabel: '已置顶',
                      size: 18,
                      color: colors.secondaryText),
                  ChatPlacement.archived => Icon(Icons.archive_outlined,
                      semanticLabel: '已归档',
                      size: 18,
                      color: colors.secondaryText),
                  ChatPlacement.recent => null,
                },
          trailing: onLongPress == null
              ? null
              : AppToolbarButton(
                  buttonKey: ValueKey('drawer-actions-$id'),
                  tooltip: '管理对话',
                  secondary: true,
                  icon: Icons.more_horiz_rounded,
                  onPressed: onLongPress,
                ),
          title: Text(
            title,
            style: TextStyle(
              color: colors.primaryText,
              fontWeight: isSelected ? FontWeight.w600 : FontWeight.w400,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: Wrap(
            spacing: spacing.xs,
            runSpacing: spacing.xxs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (activity != null) activity,
              if (paused)
                Tooltip(
                  message: '自动记忆已暂停',
                  child: Icon(Icons.pause_circle_outline_rounded,
                      size: 15, color: colors.secondaryText),
                ),
              Text(
                subtitle,
                style: context.uiType(12,
                    color: colors.secondaryText, weight: FontWeight.w500),
              ),
              if (providerLabel != null) AppBadge(label: providerLabel!),
            ],
          ),
          enabled: enabled,
          onTap: onTap,
          onLongPress: onLongPress,
        ),
      ),
    );
  }
}
