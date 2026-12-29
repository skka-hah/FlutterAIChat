import 'package:ai_chat/widgets/shared/app_compact_switch.dart';
import 'package:ai_chat/theme/app_control_style.dart';
import 'package:flutter/foundation.dart' show kDebugMode, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../bootstrap/product_composition.dart';
import '../constants/route_constant.dart';
import '../database/database_helper.dart';
import '../models/llm/llm_provider_config.dart';
import '../models/llm/llm_provider_model.dart';
import '../models/skill/duplicate_skill_invocation_mode.dart';
import '../models/skill/skill_catalog_entry.dart';
import '../models/tool/tool_policy.dart';
import '../providers/chat_providers.dart';
import '../providers/model_recommendation_provider.dart';
import '../providers/chat_model_selection_provider.dart';
import '../providers/deep_wiki_connection_provider.dart';
import '../providers/task_notifications.dart';
import '../providers/memory_providers.dart';
import '../repositories/personal_task_repository.dart';
import '../widgets/settings/chat_preferences_panel.dart';
import '../widgets/settings/deep_wiki_catalog_panel.dart';
import '../widgets/settings/skill_install_sheet.dart';
import '../widgets/settings/settings_activity.dart';
import '../widgets/settings/memory_settings_sheet.dart';
import '../widgets/shared/app_choice_tile.dart';
import '../widgets/settings/settings_theme_selector.dart';
import '../services/llm_model_test_service.dart';
import '../services/personal_task_service.dart';
import '../services/skills/skill_installer_service.dart';
import '../theme/app_motion.dart';
import '../theme/app_radius.dart';
import '../theme/app_spacing.dart';
import '../theme/app_theme_controller.dart';
import '../theme/app_theme_spec.dart';
import '../widgets/animations/action_mark.dart';
import '../widgets/settings/immersive_settings_scaffold.dart';
import '../widgets/settings/settings_row.dart';
import '../widgets/settings/settings_summary_group.dart';
import '../widgets/settings/settings_value_badge.dart';
import '../widgets/shared/app_bottom_sheet.dart';
import '../widgets/shared/app_chat_icons.dart';
import 'artifact_library_page.dart';
import 'image_model_management_page.dart';
import 'model_management_page.dart';
import 'personal_tasks_page.dart';
import 'skill_catalog_page.dart';

final _personalTaskSupportProvider =
    FutureProvider<bool>((ref) => PersonalTaskService.supported());

class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key});

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage> {
  bool _didScheduleBootstrapReadyLoad = false;
  bool _isLoading = true;
  bool _isTestingModel = false;
  bool _isInstallingSkill = false;
  ToolExecutionMode _toolExecutionMode = ToolExecutionMode.balanced;
  DuplicateSkillInvocationMode _duplicateSkillInvocationMode =
      DuplicateSkillInvocationMode.reuse;
  List<String> _trustedToolNames = const [];
  List<String> _blockedToolNames = const [];
  List<SkillCatalogEntry> _skills = const [];
  String? _latestSkillInstallUrl;
  String? _chatCompletionsAdapterType;
  LlmProviderConfig? _currentProvider;
  LlmProviderModel? _currentModel;

  Future<void> _loadSettings() async {
    final repository = ref.read(appSettingsRepositoryProvider);
    final providers = await repository.getProviders();
    final selection = await repository.getSelectionState();
    final toolExecutionModeName = await repository.getToolExecutionModeName();
    final duplicateSkillInvocationMode =
        await repository.getDuplicateSkillInvocationMode();
    final trustedToolNames = await repository.getTrustedToolNames();
    final blockedToolNames = await repository.getBlockedToolNames();
    final latestSkillInstallUrl = await repository.getLatestSkillInstallUrl();
    final chatCompletionsAdapterType =
        await repository.getChatCompletionsAdapterType();

    LlmProviderConfig? currentProvider;
    LlmProviderModel? currentModel;
    for (final provider in providers) {
      if (provider.id == selection.selectedProviderId) {
        currentProvider = provider;
        break;
      }
    }
    currentProvider ??= providers.isEmpty ? null : providers.first;

    if (currentProvider != null) {
      for (final model in currentProvider.models) {
        if (model.id == selection.selectedModelId &&
            repository.canUseModelForChat(currentProvider, model)) {
          currentModel = model;
          break;
        }
      }
    }

    if (!mounted) {
      return;
    }

    await _loadSkills();

    if (!mounted) {
      return;
    }

    setState(() {
      _currentProvider = currentProvider;
      _currentModel = currentModel;
      _toolExecutionMode = _parseToolExecutionMode(toolExecutionModeName);
      _duplicateSkillInvocationMode = duplicateSkillInvocationMode;
      _trustedToolNames = trustedToolNames.toList()..sort();
      _blockedToolNames = blockedToolNames.toList()..sort();
      _latestSkillInstallUrl = latestSkillInstallUrl;
      _chatCompletionsAdapterType = chatCompletionsAdapterType;
      _isLoading = false;
    });
  }

  Future<void> _loadSkills() async {
    final skills =
        await ref.read(skillRuntimeServiceProvider).listInstalledSkills();
    if (!mounted) {
      return;
    }
    setState(() {
      _skills = skills;
    });
  }

  ToolExecutionMode _parseToolExecutionMode(String? modeName) {
    for (final value in ToolExecutionMode.values) {
      if (value.name == modeName) {
        return value;
      }
    }
    return ToolExecutionMode.balanced;
  }

  String _toolExecutionModeDescription(ToolExecutionMode mode) {
    switch (mode) {
      case ToolExecutionMode.conservative:
        return '只有低风险读取类工具自动执行。';
      case ToolExecutionMode.balanced:
        return '读取类工具自动执行，副作用工具默认先确认。';
      case ToolExecutionMode.aggressive:
        return '尽量自动执行已识别的工具动作。';
    }
  }

  Future<void> _saveToolExecutionMode(ToolExecutionMode mode) async {
    await ref.read(appSettingsRepositoryProvider).saveToolExecutionModeName(
          mode.name,
        );
    if (!mounted) {
      return;
    }
    setState(() {
      _toolExecutionMode = mode;
    });
  }

  Future<void> _removeTrustedTool(String toolName) async {
    await ref
        .read(appSettingsRepositoryProvider)
        .removeTrustedToolName(toolName);
    if (!mounted) {
      return;
    }
    setState(() {
      _trustedToolNames =
          _trustedToolNames.where((item) => item != toolName).toList();
    });
  }

  Future<void> _removeBlockedTool(String toolName) async {
    await ref
        .read(appSettingsRepositoryProvider)
        .removeBlockedToolName(toolName);
    if (!mounted) {
      return;
    }
    setState(() {
      _blockedToolNames =
          _blockedToolNames.where((item) => item != toolName).toList();
    });
  }

  Future<void> _saveDuplicateSkillInvocationMode(
    DuplicateSkillInvocationMode mode,
  ) async {
    await ref
        .read(appSettingsRepositoryProvider)
        .saveDuplicateSkillInvocationMode(mode);
    if (!mounted) {
      return;
    }
    setState(() {
      _duplicateSkillInvocationMode = mode;
    });
  }

  Future<void> _openModelManagement() async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ModelManagementPage(
          repository: ref.read(appSettingsRepositoryProvider),
          recommendations: ref.read(modelRecommendationControllerProvider),
        ),
      ),
    );
    if (!mounted) return;
    ref.invalidate(chatModelSelectionProvider);
    await _loadSettings();
  }

  Future<void> _openImageModels() async {
    final repository = ref.read(appSettingsRepositoryProvider);
    await Navigator.of(context).push<void>(MaterialPageRoute(
      builder: (_) => ImageModelManagementPage(repository: repository),
    ));
    if (!mounted) return;
    ref.invalidate(chatModelSelectionProvider);
    await _loadSettings();
  }

  Future<void> _openSkillManagement() async {
    if (_isInstallingSkill) return;
    final url = await showAppBottomSheet<String>(
      context: context,
      mode: AppBottomSheetMode.adaptive,
      title: '管理 Skills',
      body: SkillInstallSheet(
        skills: _skills,
        initialUrl: _latestSkillInstallUrl,
        resolver: ref.read(gitHubSkillSourceResolverProvider),
        onToggle: _toggleSkill,
      ),
    );
    if (!mounted || url == null) return;
    setState(() => _isInstallingSkill = true);
    final repository = ref.read(appSettingsRepositoryProvider);
    try {
      await ref.read(skillInstallerServiceProvider).installFromGitHubUrl(url);
      await repository.saveLatestSkillInstallUrl(url);
      if (!mounted) return;
      _latestSkillInstallUrl = url;
      ref.invalidate(enabledSkillCatalogProvider);
      await _loadSkills();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Skill 安装成功')),
      );
    } catch (error) {
      if (!mounted) return;
      final message = error is SkillInstallerException && error.sourceConflict
          ? '已安装其他来源的同名 Skill。请使用原来源更新。'
          : '安装失败，请检查网络和 Skill 目录后重试';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(message)),
      );
    } finally {
      if (mounted) setState(() => _isInstallingSkill = false);
    }
  }

  Future<void> _openComponentCatalog() async {
    final installer = ref.read(skillInstallerServiceProvider);
    final repository = ref.read(appSettingsRepositoryProvider);
    final deepWiki = ref.read(deepWikiConnectionProvider);
    await Navigator.of(context).push<void>(MaterialPageRoute(
      builder: (_) => SkillCatalogPage(
        skills: installer.bundledCatalog,
        loadState: installer.bundledState,
        loadEnabled: (id) async =>
            !(await repository.getDisabledSkillIds()).contains(id),
        onInstall: (id) async {
          await installer.installBundledSkill(id);
          if (!mounted) return;
          ref.invalidate(enabledSkillCatalogProvider);
          await _loadSkills();
        },
        onSetEnabled: (id, enabled) async {
          await _toggleSkill(id, enabled);
        },
        mcpPanel: DeepWikiCatalogPanel(
          loadConnected: deepWiki.isConnected,
          onConnect: deepWiki.connect,
          onDisconnect: deepWiki.disconnect,
        ),
      ),
    ));
  }

  Future<void> _openPersonalTasks() async {
    final service = PersonalTaskService(
      repository: PersonalTaskRepository(DatabaseHelper()),
      settings: ref.read(appSettingsRepositoryProvider),
    );
    PersonalTaskModelChoice? modelChoice;
    await Navigator.of(context).push<void>(MaterialPageRoute(
      builder: (_) => PersonalTasksPage(
        load: service.load,
        readStatuses: service.readStatuses,
        loadModelLabel: () async {
          modelChoice = await service.modelChoice();
          return modelChoice?.label;
        },
        schedule: ({required title, required prompt, required runAt}) {
          final confirmed = modelChoice;
          if (confirmed == null) throw StateError('请先配置任务使用的模型');
          return service.schedule(
            title: title,
            prompt: prompt,
            runAt: runAt,
            model: confirmed.binding,
          );
        },
        cancel: service.cancel,
        openResult: _openPersonalTaskResult,
      ),
    ));
  }

  Future<void> _openPersonalTaskResult(int groupId) async {
    final group = await ref.read(databaseProvider).getGroupById(groupId);
    if (!mounted || group == null || !group.isLocal) {
      throw StateError('结果会话已不可用');
    }
    final controller = ref.read(chatControllerProvider);
    await controller.loadGroups();
    if (!mounted) return;
    await controller.selectGroup(group);
    if (!mounted) return;
    Navigator.of(context).popUntil((route) =>
        route.isFirst || route.settings.name == RouteConstant.chatPage);
  }

  Future<List<SkillCatalogEntry>> _toggleSkill(String id, bool enabled) async {
    final repository = ref.read(appSettingsRepositoryProvider);
    if (enabled) {
      await repository.enableSkillId(id);
    } else {
      await repository.disableSkillId(id);
    }
    if (mounted) {
      ref.invalidate(enabledSkillCatalogProvider);
      await _loadSkills();
    }
    return _skills;
  }

  Future<void> _testCurrentModel() async {
    if (_isTestingModel) return;
    final provider = _currentProvider;
    final model = _currentModel;
    if (provider == null || model == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('请先新增提供方和模型')),
      );
      return;
    }

    setState(() {
      _isTestingModel = true;
    });

    try {
      await LlmModelTestService().testModel(
        provider: provider,
        model: model,
      );
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('模型连接正常')),
      );
    } catch (_) {
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('连接失败，请检查网络、地址和密钥')),
      );
    } finally {
      if (mounted) {
        setState(() {
          _isTestingModel = false;
        });
      }
    }
  }

  Future<void> _openToolExecutionModePicker() async {
    final selected = await showAppBottomSheet<ToolExecutionMode>(
      context: context,
      mode: AppBottomSheetMode.adaptive,
      title: '执行模式',
      bodyPadding: const EdgeInsets.fromLTRB(0, 8, 0, 16),
      body: _SelectionListSheet<ToolExecutionMode>(
        sheetKey: const ValueKey('tool-execution-mode-picker-sheet'),
        items: ToolExecutionMode.values
            .map(
              (mode) => _SelectionListItem<ToolExecutionMode>(
                value: mode,
                title: _toolExecutionModeTitle(mode),
                subtitle: _toolExecutionModeDescription(mode),
              ),
            )
            .toList(growable: false),
        selectedValue: _toolExecutionMode,
      ),
    );
    if (selected == null) {
      return;
    }
    await _saveToolExecutionMode(selected);
  }

  String _toolExecutionModeTitle(ToolExecutionMode mode) {
    switch (mode) {
      case ToolExecutionMode.conservative:
        return '保守';
      case ToolExecutionMode.balanced:
        return '平衡';
      case ToolExecutionMode.aggressive:
        return '激进';
    }
  }

  @override
  Widget build(BuildContext context) {
    final bootstrapState = ref.watch(appBootstrapStateProvider);
    final isBootstrapReady = bootstrapState.isReady;
    final spacing = Theme.of(context).extension<AppSpacing>()!;
    final activeTheme = ref.watch(appThemeControllerProvider);
    final provider = _currentProvider;
    final model = _currentModel;
    final enabledSkillCount = _skills.where((skill) => skill.isEnabled).length;
    final showCompatibilityAdapter =
        (_chatCompletionsAdapterType ?? 'sdk').toLowerCase() != 'sdk';
    final productSettings = ref.watch(productSettingsProvider);
    // Reuse the leading icon slot so busy labels keep their full width.
    const working = ActionMark(glyph: ActionGlyph.process, running: true);

    if (isBootstrapReady && !_didScheduleBootstrapReadyLoad) {
      _didScheduleBootstrapReadyLoad = true;
      Future<void>.microtask(_loadSettings);
    }

    return ImmersiveSettingsScaffold(
      title: '设置',
      headerStyle: SettingsHeaderStyle.root,
      bodyPadding: EdgeInsets.zero,
      body: _isLoading
          ? const Center(child: SettingsActivity(label: '正在载入设置'))
          : SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(
                spacing.lg,
                ImmersiveSettingsScaffold.contentStartPadding(
                  context,
                  headerStyle: SettingsHeaderStyle.root,
                ),
                spacing.lg,
                spacing.xl + MediaQuery.paddingOf(context).bottom,
              ),
              child: Column(
                children: [
                  const ChatPreferencesPanel(),
                  if (productSettings != null) ...[
                    SizedBox(height: spacing.xl),
                    Builder(builder: productSettings),
                  ],
                  SizedBox(height: spacing.xl),
                  SettingsSummaryGroup(
                    title: '模型与运行时',
                    children: [
                      SettingsRow(
                        title: '模型提供方',
                        leading: const Icon(Icons.hub_outlined),
                        trailing: _StaticValue(
                          label: provider?.name ?? '未配置',
                          emphasize: provider == null,
                        ),
                      ),
                      SettingsRow(
                        title: '默认模型',
                        leading: const Icon(Icons.chat_bubble_outline_rounded),
                        trailing: _StaticValue(
                          label: model?.displayName ?? '未配置',
                          emphasize: model == null,
                        ),
                      ),
                      SettingsRow(
                        title: '连通测试',
                        leading: _isTestingModel
                            ? working
                            : const Icon(Icons.wifi_tethering_rounded),
                        padding: EdgeInsets.symmetric(horizontal: spacing.lg),
                        trailing: TextButton(
                          key: const ValueKey('connectivity-test-button'),
                          onPressed: _isTestingModel ? null : _testCurrentModel,
                          child: Text(_isTestingModel ? '测试中' : '测试'),
                        ),
                      ),
                      SettingsRow(
                        title: '模型管理',
                        leading: const Icon(Icons.tune_rounded),
                        onTap: _openModelManagement,
                        trailing: const SizedBox.shrink(),
                      ),
                      SettingsRow(
                        title: '生图模型',
                        leading: const Icon(Icons.image_outlined),
                        onTap: _openImageModels,
                        trailing: const SizedBox.shrink(),
                      ),
                    ],
                  ),
                  SizedBox(height: spacing.xl),
                  SettingsSummaryGroup(
                    title: '外观与兼容',
                    children: [
                      SettingsThemeSelector(
                        activeTheme: activeTheme,
                        themes: AppThemeSpec.builtInThemes(),
                        onThemeSelected: (themeId) => ref
                            .read(appThemeControllerProvider.notifier)
                            .setTheme(themeId),
                      ),
                      if (showCompatibilityAdapter)
                        SettingsRow(
                          title: '兼容适配器',
                          leading: const Icon(Icons.sync_alt_rounded),
                          trailing: _TrailingTextValue(
                            label: (_chatCompletionsAdapterType ?? 'sdk')
                                .toUpperCase(),
                            emphasize: true,
                          ),
                        ),
                    ],
                  ),
                  SizedBox(height: spacing.xl),
                  SettingsSummaryGroup(
                    title: '工具与安全',
                    children: [
                      if (ref.watch(memoryStoreProvider) != null)
                        const MemorySettingsRow(),
                      if (supportsTaskNotifications)
                        SettingsRow.toggle(
                          title: '后台任务提醒',
                          subtitle: '离开应用后，任务完成或需要你回应时提醒。',
                          leading: const Icon(Icons.notifications_none_rounded),
                          trailing: AppCompactSwitch(
                            value: ref.watch(taskNotificationsProvider),
                            onChanged: (enabled) async {
                              final saved = await ref
                                  .read(taskNotificationsProvider.notifier)
                                  .enable(enabled);
                              if (!context.mounted || saved) return;
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                    content: Text(enabled
                                        ? '未能开启提醒，请检查系统通知权限'
                                        : '未能更新提醒设置')),
                              );
                            },
                          ),
                        ),
                      SettingsRow(
                        title: '执行模式',
                        leading: const Icon(Icons.bolt_outlined),
                        disclosureIcon: Icons.keyboard_arrow_down_rounded,
                        onTap: _openToolExecutionModePicker,
                        trailing: _TrailingTextValue(
                          label: _toolExecutionModeTitle(
                            _toolExecutionMode,
                          ),
                          emphasize: _toolExecutionMode ==
                              ToolExecutionMode.aggressive,
                        ),
                      ),
                      _PermissionOverviewBlock(
                        trustedToolNames: _trustedToolNames,
                        blockedToolNames: _blockedToolNames,
                        onRemoveTrusted: _removeTrustedTool,
                        onRemoveBlocked: _removeBlockedTool,
                      ),
                    ],
                  ),
                  SizedBox(height: spacing.xl),
                  SettingsSummaryGroup(
                    title: '扩展能力',
                    children: [
                      if (ref.watch(artifactLibraryAvailableProvider))
                        SettingsRow(
                          title: AppChatIcon.library.label,
                          leading: Icon(AppChatIcon.library.icon),
                          trailing: const SizedBox.shrink(),
                          onTap: () => Navigator.of(context).push<void>(
                            MaterialPageRoute(
                              builder: (_) => const ArtifactLibraryPage(),
                            ),
                          ),
                        ),
                      if (ref.watch(_personalTaskSupportProvider).valueOrNull ==
                          true)
                        SettingsRow(
                          title: '个人任务',
                          leading: const Icon(Icons.event_note_outlined),
                          trailing: const SizedBox.shrink(),
                          onTap: _openPersonalTasks,
                        ),
                      if (!kIsWeb)
                        SettingsRow(
                          title: '精选组件',
                          leading: const Icon(Icons.storefront_outlined),
                          trailing: const SizedBox.shrink(),
                          onTap: _openComponentCatalog,
                        ),
                      SettingsRow(
                        title: '管理 Skills',
                        leading: _isInstallingSkill
                            ? working
                            : const Icon(Icons.extension_outlined),
                        onTap: _isInstallingSkill ? null : _openSkillManagement,
                        trailing: _isInstallingSkill
                            ? const Text('安装中')
                            : _TrailingTextValue(
                                label: _skills.isEmpty
                                    ? '未安装'
                                    : '$enabledSkillCount/${_skills.length} 已启用',
                                emphasize: enabledSkillCount > 0,
                              ),
                      ),
                      SettingsRow.toggle(
                        title: '重复调用时重载',
                        leading: const Icon(Icons.refresh_rounded),
                        trailing: AppCompactSwitch(
                          key: const ValueKey(
                            'duplicate-invocation-toggle',
                          ),
                          value: _duplicateSkillInvocationMode ==
                              DuplicateSkillInvocationMode.reload,
                          onChanged: (value) {
                            _saveDuplicateSkillInvocationMode(
                              value
                                  ? DuplicateSkillInvocationMode.reload
                                  : DuplicateSkillInvocationMode.reuse,
                            );
                          },
                        ),
                      ),
                      if (kDebugMode)
                        Consumer(builder: (context, ref, _) {
                          final idle = ref.watch(sendPhaseProvider) ==
                              ChatSendPhase.idle;
                          return SettingsRow(
                            title: '调试中心',
                            leading: const Icon(Icons.bug_report_outlined),
                            trailing: idle
                                ? const SizedBox.shrink()
                                : const Text('回答结束后可用'),
                            onTap: idle
                                ? () => Navigator.pushNamed(
                                    context, RouteConstant.debugHubPage)
                                : null,
                          );
                        }),
                    ],
                  ),
                ],
              ),
            ),
    );
  }
}

class _StaticValue extends StatelessWidget {
  const _StaticValue({
    required this.label,
    this.emphasize = false,
  });

  final String label;
  final bool emphasize;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).extension<AppThemeSpec>()!;
    return Text(
      label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      textAlign: TextAlign.right,
      style: Theme.of(context).textTheme.labelMedium?.copyWith(
            color: emphasize
                ? colors.workflowWarning.withValues(alpha: 0.9)
                : colors.secondaryText.withValues(alpha: 0.9),
            fontWeight: FontWeight.w400,
            height: 1.15,
          ),
    );
  }
}

class _TrailingTextValue extends StatelessWidget {
  const _TrailingTextValue({
    required this.label,
    this.emphasize = false,
  });

  final String label;
  final bool emphasize;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).extension<AppThemeSpec>()!;
    return Text(
      label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      textAlign: TextAlign.right,
      style: Theme.of(context).textTheme.labelMedium?.copyWith(
            color: emphasize
                ? colors.workflowWarning.withValues(alpha: 0.9)
                : colors.secondaryText.withValues(alpha: 0.86),
            fontWeight: FontWeight.w600,
            height: 1.15,
          ),
    );
  }
}

class _PermissionOverviewBlock extends StatelessWidget {
  const _PermissionOverviewBlock({
    required this.trustedToolNames,
    required this.blockedToolNames,
    required this.onRemoveTrusted,
    required this.onRemoveBlocked,
  });

  final List<String> trustedToolNames;
  final List<String> blockedToolNames;
  final Future<void> Function(String toolName) onRemoveTrusted;
  final Future<void> Function(String toolName) onRemoveBlocked;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        _PermissionBucket(
          title: '长期授权工具',
          icon: Icons.verified_user_outlined,
          toolNames: trustedToolNames,
          tone: SettingsValueBadgeTone.active,
          removeKeyBuilder: (toolName) => ValueKey('remove-trusted-$toolName'),
          removeTooltip: (name) => '撤销 $name 的长期授权',
          onRemove: onRemoveTrusted,
        ),
        _PermissionBucket(
          title: '已阻止工具',
          icon: Icons.block_rounded,
          toolNames: blockedToolNames,
          tone: SettingsValueBadgeTone.warning,
          removeKeyBuilder: (toolName) => ValueKey('remove-blocked-$toolName'),
          removeTooltip: (name) => '解除对 $name 的阻止',
          onRemove: onRemoveBlocked,
        ),
      ],
    );
  }
}

class _PermissionBucket extends StatefulWidget {
  const _PermissionBucket({
    required this.title,
    required this.icon,
    required this.toolNames,
    required this.tone,
    required this.removeKeyBuilder,
    required this.removeTooltip,
    required this.onRemove,
  });

  final String title;
  final IconData icon;
  final List<String> toolNames;
  final SettingsValueBadgeTone tone;
  final Key Function(String toolName) removeKeyBuilder;
  final String Function(String toolName) removeTooltip;
  final Future<void> Function(String toolName) onRemove;

  @override
  State<_PermissionBucket> createState() => _PermissionBucketState();
}

class _PermissionBucketState extends State<_PermissionBucket> {
  static const _previewCount = 3;
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final spacing = Theme.of(context).extension<AppSpacing>()!;
    final motion = Theme.of(context).extension<AppMotion>()!;
    final names = widget.toolNames;
    final canExpand = names.length > _previewCount;
    final duration = context.motionDuration(motion.quick);
    final chips = names.isEmpty
        ? const SizedBox.shrink()
        : Padding(
            padding: EdgeInsets.fromLTRB(spacing.lg, 0, spacing.lg, spacing.xs),
            child: Wrap(
              spacing: spacing.xs,
              children: [
                for (final name
                    in _expanded ? names : names.take(_previewCount))
                  _SettingsToolChip(
                    label: name,
                    tone: widget.tone,
                    removeKey: widget.removeKeyBuilder(name),
                    tooltip: widget.removeTooltip(name),
                    onRemove: () => widget.onRemove(name),
                  ),
              ],
            ),
          );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          expanded: canExpand ? _expanded : null,
          child: SettingsRow(
            leading: Icon(widget.icon),
            title: widget.title,
            trailing: _StaticValue(label: '${names.length} 项'),
            onTap:
                canExpand ? () => setState(() => _expanded = !_expanded) : null,
            disclosureIcon: _expanded
                ? Icons.keyboard_arrow_up_rounded
                : Icons.keyboard_arrow_down_rounded,
          ),
        ),
        if (duration == Duration.zero)
          chips
        else
          AnimatedSize(
            alignment: Alignment.topLeft,
            curve: motion.easeOut,
            duration: duration,
            child: chips,
          ),
      ],
    );
  }
}

class _SettingsToolChip extends StatelessWidget {
  const _SettingsToolChip({
    required this.label,
    required this.removeKey,
    required this.onRemove,
    required this.tone,
    required this.tooltip,
  });

  final String label;
  final Key removeKey;
  final VoidCallback onRemove;
  final SettingsValueBadgeTone tone;
  final String tooltip;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).extension<AppThemeSpec>()!;
    final spacing = Theme.of(context).extension<AppSpacing>()!;
    final radius = Theme.of(context).extension<AppRadius>()!;
    final color = tone == SettingsValueBadgeTone.warning
        ? colors.workflowWarning
        : colors.workflowRunning;

    // Keep the visual pill compact without reducing its removal target.
    return Stack(
      children: [
        Positioned.fill(
          top: spacing.xxs,
          bottom: spacing.xxs,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: color.withValues(alpha: .1),
              borderRadius: BorderRadius.circular(radius.lg),
            ),
          ),
        ),
        Padding(
          padding: EdgeInsets.only(left: spacing.md),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Padding(
                  padding: EdgeInsets.symmetric(vertical: spacing.xs),
                  child: Text(label,
                      style: context.uiType(12, weight: FontWeight.w500)),
                ),
              ),
              IconButton(
                key: removeKey,
                tooltip: tooltip,
                style: IconButton.styleFrom(
                  fixedSize: const Size.square(44),
                  padding: EdgeInsets.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                icon: Icon(Icons.close_rounded, size: 16, color: color),
                onPressed: onRemove,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _SelectionListItem<T> {
  const _SelectionListItem({
    required this.value,
    required this.title,
    required this.subtitle,
  });

  final T value;
  final String title;
  final String subtitle;
}

class _SelectionListSheet<T> extends StatelessWidget {
  const _SelectionListSheet({
    required this.items,
    required this.selectedValue,
    this.sheetKey,
  });

  final List<_SelectionListItem<T>> items;
  final T selectedValue;
  final Key? sheetKey;

  @override
  Widget build(BuildContext context) {
    final spacing = Theme.of(context).extension<AppSpacing>()!;

    return ListView.separated(
      key: sheetKey,
      shrinkWrap: true,
      itemCount: items.length,
      padding: EdgeInsets.symmetric(horizontal: spacing.lg),
      itemBuilder: (context, index) {
        final item = items[index];
        final selected = item.value == selectedValue;
        return AppChoiceTile(
          selected: selected,
          title: item.title,
          detail: item.subtitle,
          onSelect: () => Navigator.of(context).pop(item.value),
        );
      },
      separatorBuilder: (_, __) => SizedBox(height: spacing.xs),
    );
  }
}
