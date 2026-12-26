import 'package:ai_chat/constants/route_constant.dart';
import 'package:ai_chat/theme/app_control_style.dart';
import 'package:ai_chat/theme/app_radius.dart';
import 'package:ai_chat/theme/app_spacing.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/widgets/shared/app_surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/chat_group.dart';
import '../models/chat_message.dart';
import '../models/interaction/question_card_payload.dart';
import '../models/response/message_content_type.dart';
import '../providers/chat_providers.dart';
import '../services/agent_run_manager.dart';
import '../services/workspace/workspace_binding_service.dart';
import 'confirm_dialog.dart';
import 'shared/app_bottom_sheet.dart';
import 'shared/app_toolbar_button.dart';

/// Conversation list with local title search and per-conversation activity.
class ChatDrawer extends ConsumerStatefulWidget {
  const ChatDrawer({super.key});

  @override
  ConsumerState<ChatDrawer> createState() => _ChatDrawerState();
}

class _ChatDrawerState extends ConsumerState<ChatDrawer> {
  final _search = TextEditingController();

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
    bool matches(ChatGroup group) => group.title.toLowerCase().contains(query);
    final visibleGroups =
        query.isEmpty ? groups : groups.where(matches).toList();
    final showDraftGroup = currentGroup != null &&
        currentGroup.id == null &&
        matches(currentGroup);
    final mediaQuery = MediaQuery.of(context);
    final screenWidth = mediaQuery.size.width;
    final isWideScreen = mediaQuery.size.shortestSide >= 600;
    final drawerWidth = screenWidth * (isWideScreen ? 0.4 : 0.8);
    final workspaceBindingService = WorkspaceBindingService();
    final workspaceChoices = _workspaceChoices(
      workspaceBindingService: workspaceBindingService,
      currentWorkspaceId: currentGroup?.workspaceId,
      groups: groups,
    );
    final resolvedWorkspace = currentGroup == null
        ? null
        : workspaceBindingService.resolveWorkspaceId(currentGroup.workspaceId);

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
                  Text(
                    'AI 助手',
                    style: TextStyle(
                      color: colors.primaryText,
                      fontSize: 23,
                      fontWeight: FontWeight.w600,
                      height: 1.05,
                    ),
                  ),
                  SizedBox(height: spacing.lg),
                  _WorkspaceSwitcherRow(
                    title: '工作区',
                    subtitle:
                        resolvedWorkspace == null || resolvedWorkspace.isDefault
                            ? '默认'
                            : resolvedWorkspace.workspaceId,
                    onTap: !isLocalBackend || isSendInFlight
                        ? null
                        : () async {
                            final selected = await showAppBottomSheet<String>(
                              context: context,
                              mode: AppBottomSheetMode.adaptive,
                              title: '工作区',
                              bodyPadding: EdgeInsets.fromLTRB(
                                spacing.lg,
                                spacing.sm,
                                spacing.lg,
                                spacing.lg,
                              ),
                              body: _WorkspacePickerSheet(
                                items: workspaceChoices,
                                currentWorkspaceId: resolvedWorkspace
                                        ?.workspaceId ??
                                    workspaceBindingService.defaultWorkspaceId,
                                labelBuilder: (workspaceId) => _workspaceLabel(
                                  workspaceBindingService,
                                  workspaceId,
                                ),
                              ),
                            );
                            if (selected == null) {
                              return;
                            }
                            final nextWorkspaceId = selected ==
                                    workspaceBindingService.defaultWorkspaceId
                                ? null
                                : selected;
                            if (!context.mounted ||
                                !identical(ref.read(currentGroupProvider),
                                    currentGroup)) {
                              return;
                            }
                            await chatController.updateCurrentGroupWorkspace(
                              nextWorkspaceId,
                            );
                            if (context.mounted) {
                              Navigator.of(context).pop();
                            }
                          },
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
                        hintText: '搜索对话标题',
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
                  if (query.isNotEmpty &&
                      visibleGroups.isEmpty &&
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
                      groupId: group.id,
                      title: group.title,
                      subtitle: '最后消息：${_formatDateTime(group.lastMessageAt)}',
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
                      onLongPress: isSendInFlight
                          ? null
                          : () {
                              showDialog<void>(
                                context: context,
                                barrierDismissible: false,
                                builder: (_) => ConfirmDialog(
                                  title: isExternal ? '从此设备移除对话' : '删除对话',
                                  content: isExternal
                                      ? '将从此设备移除“${group.title}”。远端会话记录将保留。'
                                      : '确定要删除“${group.title}”吗？此操作不可恢复。',
                                  confirmText: isExternal ? '移除' : '删除',
                                  onConfirm: () =>
                                      chatController.deleteGroup(group.id!),
                                ),
                              );
                            },
                    );
                  }),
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

  List<String> _workspaceChoices({
    required WorkspaceBindingService workspaceBindingService,
    required String? currentWorkspaceId,
    required List<dynamic> groups,
  }) {
    final values = <String>[workspaceBindingService.defaultWorkspaceId];
    final seen = <String>{workspaceBindingService.defaultWorkspaceId};
    for (final group in groups) {
      final workspaceId = group.workspaceId?.trim();
      if (workspaceId == null ||
          workspaceId.isEmpty ||
          !seen.add(workspaceId)) {
        continue;
      }
      values.add(workspaceId);
    }
    final currentWorkspace = currentWorkspaceId?.trim();
    if (currentWorkspace != null &&
        currentWorkspace.isNotEmpty &&
        seen.add(currentWorkspace)) {
      values.add(currentWorkspace);
    }
    return values;
  }

  String _workspaceLabel(
    WorkspaceBindingService workspaceBindingService,
    String workspaceId,
  ) {
    return workspaceId == workspaceBindingService.defaultWorkspaceId
        ? 'Default workspace'
        : workspaceId;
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

class _WorkspaceSwitcherRow extends StatelessWidget {
  const _WorkspaceSwitcherRow({
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final String title;
  final String subtitle;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).extension<AppThemeSpec>()!;
    final spacing = colors.core.spacing;
    return ListTile(
      contentPadding: EdgeInsets.symmetric(horizontal: spacing.md),
      leading: Icon(Icons.folder_open_outlined,
          size: 21, color: colors.secondaryText),
      title: Text(title),
      subtitle: Text(subtitle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.bodySmall),
      trailing: onTap == null
          ? null
          : const Icon(Icons.unfold_more_rounded, size: 18),
      enabled: onTap != null,
      onTap: onTap,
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
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  const _DrawerGroupTile({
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
  Widget? _activity(WidgetRef ref) {
    final id = groupId;
    if (id == null) return null;
    final phase =
        ref.watch(chatSendStateForGroupProvider(id).select((s) => s.phase));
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
    final activity = _activity(ref);
    return Padding(
      padding: EdgeInsets.symmetric(vertical: spacing.xxs),
      child: Material(
        color: Colors.transparent,
        child: ListTile(
          contentPadding: EdgeInsets.symmetric(horizontal: spacing.md),
          selected: isSelected,
          selectedTileColor: colors.userBubbleSurface,
          leading: Icon(
            Icons.chat_bubble_outline,
            size: 21,
            color: isSelected ? colors.primaryText : colors.secondaryText,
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

class _WorkspacePickerSheet extends StatelessWidget {
  const _WorkspacePickerSheet({
    required this.items,
    required this.currentWorkspaceId,
    required this.labelBuilder,
  });

  final List<String> items;
  final String currentWorkspaceId;
  final String Function(String workspaceId) labelBuilder;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).extension<AppThemeSpec>()!;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ...items.map(
          (workspaceId) => ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(labelBuilder(workspaceId)),
            trailing: workspaceId == currentWorkspaceId
                ? Icon(
                    Icons.check_circle_rounded,
                    color: colors.workflowRunning,
                  )
                : null,
            onTap: () => Navigator.of(context).pop(workspaceId),
          ),
        ),
      ],
    );
  }
}
