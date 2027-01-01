import 'package:ai_chat/widgets/shared/app_compact_switch.dart';
import 'package:ai_chat/theme/app_control_style.dart';
import 'package:flutter/foundation.dart' show kDebugMode, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../bootstrap/product_composition.dart';
import '../constants/route_constant.dart';
import '../database/database_helper.dart';
import '../models/llm/llm_provider_config.dart';
import '../models/llm/llm_provider_model.dart';
import '../models/skill/bundled_skill.dart';
import '../models/skill/skill_catalog_entry.dart';
import '../repositories/app_settings_repository.dart';
import '../models/tool/tool_policy.dart';
import '../providers/chat_providers.dart';
import '../providers/model_recommendation_provider.dart';
import '../providers/chat_model_selection_provider.dart';
import '../providers/deep_wiki_connection_provider.dart';
import '../providers/remote_mcp_providers.dart';
import '../providers/task_notifications.dart';
import '../providers/memory_providers.dart';
import '../repositories/personal_task_repository.dart';
import '../widgets/settings/chat_preferences_panel.dart';
import '../widgets/settings/mcp_catalog_panel.dart';
import '../widgets/settings/skill_install_sheet.dart';
import '../widgets/settings/settings_activity.dart';
import '../widgets/settings/memory_settings_sheet.dart';
import '../widgets/shared/app_choice_tile.dart';
import '../widgets/settings/settings_theme_selector.dart';
import '../services/llm_model_test_service.dart';
import '../services/personal_task_service.dart';
import '../services/skills/skill_installer_service.dart';
import '../services/web_search/web_search_config_resolver.dart';
import '../theme/app_motion.dart';
import '../theme/app_radius.dart';
import '../theme/app_spacing.dart';
import '../theme/app_theme_controller.dart';
import '../theme/app_theme_spec.dart';
import '../theme/app_typography.dart';
import '../theme/app_ui_font_option.dart';
import '../theme/document_font_preview_scope.dart';
import '../widgets/animations/action_mark.dart';
import '../widgets/shared/app_bottom_sheet.dart';
import '../widgets/shared/app_chat_icons.dart';
import '../widgets/shared/app_icon.dart';
import '../widgets/shared/app_page_scaffold.dart';
import '../widgets/shared/app_section_group.dart';
import '../widgets/shared/app_settings_row.dart';
import '../widgets/shared/app_surface.dart';
import 'artifact_library_page.dart';
import 'image_model_management_page.dart';
import 'model_management_page.dart';
import 'personal_tasks_page.dart';
import 'skill_catalog_page.dart';
import 'web_search_settings_page.dart';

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
  List<String> _trustedToolNames = const [];
  List<String> _blockedToolNames = const [];
  List<SkillCatalogEntry> _skills = const [];
  String? _latestSkillInstallUrl;
  String? _chatCompletionsAdapterType;
  LlmProviderConfig? _currentProvider;
  LlmProviderModel? _currentModel;
  WebSearchRuntimeConfig? _webSearchConfig;

  Future<void> _loadSettings() async {
    final repository = ref.read(appSettingsRepositoryProvider);
    final providers = await repository.getProviders();
    final selection = await repository.getSelectionState();
    final toolExecutionModeName = await repository.getToolExecutionModeName();
    final trustedToolNames = await repository.getTrustedToolNames();
    final blockedToolNames = await repository.getBlockedToolNames();
    final latestSkillInstallUrl = await repository.getLatestSkillInstallUrl();
    final chatCompletionsAdapterType =
        await repository.getChatCompletionsAdapterType();
    final additionalConfig = await repository.getAdditionalConfig();
    final webSearchConfig =
        const WebSearchConfigResolver().resolve(additionalConfig);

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
      _trustedToolNames = trustedToolNames.toList()..sort();
      _blockedToolNames = blockedToolNames.toList()..sort();
      _latestSkillInstallUrl = latestSkillInstallUrl;
      _chatCompletionsAdapterType = chatCompletionsAdapterType;
      _webSearchConfig = webSearchConfig;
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

  Future<void> _openWebSearchSettings() async {
    final repository = ref.read(appSettingsRepositoryProvider);
    await Navigator.of(context).push<void>(MaterialPageRoute(
      builder: (_) => WebSearchSettingsPage(repository: repository),
    ));
    if (!mounted) return;
    await _loadSettings();
  }

  String _webSearchSummaryLabel(WebSearchRuntimeConfig? config) {
    if (config == null) return '未配置';
    final count = config.configuredGeneralProviders.length;
    if (config.hasConfiguredGeneralSearch) {
      final primary = config.primaryProvider.displayName;
      return count > 1 ? '$primary · $count 个' : primary;
    }
    if (config.openAlexEnabled || config.wikimediaImagesEnabled) {
      return '仅免密钥增强';
    }
    return '未配置';
  }

  Future<void> _openSkillManagement() async {
    if (_isInstallingSkill) return;
    final repository = ref.read(appSettingsRepositoryProvider);
    final url = await showAppBottomSheet<String>(
      context: context,
      mode: AppBottomSheetMode.adaptive,
      title: '管理 Skills',
      body: SkillInstallSheet(
        skills: _skills,
        initialUrl: _latestSkillInstallUrl,
        resolver: ref.read(gitHubSkillSourceResolverProvider),
        onToggle: (id, enabled) => _toggleSkill(repository, id, enabled),
      ),
    );
    if (!mounted || url == null) return;
    setState(() => _isInstallingSkill = true);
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
    final remoteMcp = ref.read(remoteMcpManagerProvider);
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
          await _toggleSkill(repository, id, enabled);
        },
        mcpPanel: McpCatalogPanel(
          loadDeepWikiConnected: deepWiki.isConnected,
          onConnectDeepWiki: deepWiki.connect,
          onDisconnectDeepWiki: deepWiki.disconnect,
          remoteMcpManager: remoteMcp,
        ),
      ),
    ));
  }

  Future<void> _openPersonalTasks() async {
    var service = ref.read(personalTaskChatServiceProvider);
    if (service == null) {
      final storage = ref.read(databaseProvider);
      if (storage is! DatabaseHelper) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('个人任务暂不可用')),
          );
        }
        return;
      }
      service = PersonalTaskService(
        repository: PersonalTaskRepository(storage),
      );
    }
    final activeService = service;
    await Navigator.of(context).push<void>(MaterialPageRoute(
      builder: (_) => PersonalTasksPage(
        load: activeService.load,
        readStatuses: activeService.readStatuses,
        schedule: activeService.schedule,
        cancel: activeService.cancel,
        openResult: _openPersonalTaskResult,
        runCatchUp: activeService.runCatchUpNow,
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

  Future<List<SkillCatalogEntry>> _toggleSkill(
      AppSettingsRepository repository, String id, bool enabled) async {
    if (isPreinstalledSkillId(id)) return _skills;
    if (enabled) {
      await repository.enableSkillId(id);
    } else {
      await repository.disableSkillId(id);
    }
    if (mounted) {
      ref.invalidate(enabledSkillCatalogProvider);
      setState(() {
        _skills = [
          for (final skill in _skills)
            if (skill.id == id) skill.withEnabled(enabled) else skill,
        ];
      });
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

  Future<void> _openUiFontPicker(AppUiFontOption activeFont) async {
    final selectedId = await showAppBottomSheet<String>(
      context: context,
      mode: AppBottomSheetMode.adaptive,
      title: '字体',
      bodyPadding: const EdgeInsets.fromLTRB(0, 8, 0, 16),
      body: _UiFontSelectionSheet(
        selectedId: activeFont.id,
      ),
    );
    if (selectedId == null || selectedId == activeFont.id) {
      return;
    }
    await ref.read(appThemeControllerProvider.notifier).setUiFont(selectedId);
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
    final activeFont = AppUiFontOption.resolveByFontFamily(
      activeTheme.core.typography.uiFontFamily,
    );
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

    return AppPageScaffold(
      title: '设置',
      headerStyle: AppPageHeaderStyle.root,
      bodyPadding: EdgeInsets.zero,
      body: _isLoading
          ? const Center(child: SettingsActivity(label: '正在载入设置'))
          : SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(
                spacing.lg,
                AppPageScaffold.contentStartPadding(
                  context,
                  headerStyle: AppPageHeaderStyle.root,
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
                  AppSectionGroup(
                    title: '模型与运行时',
                    children: [
                      AppSettingsRow(
                        title: '模型提供方',
                        trailing: _StaticValue(
                          label: provider?.name ?? '未配置',
                          emphasize: provider == null,
                        ),
                      ),
                      AppSettingsRow(
                        title: '默认模型',
                        trailing: _StaticValue(
                          label: model?.displayName ?? '未配置',
                          emphasize: model == null,
                        ),
                      ),
                      AppSettingsRow(
                        title: '连通测试',
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          spacing: spacing.xs,
                          children: [
                            if (_isTestingModel) working,
                            TextButton(
                              key: const ValueKey('connectivity-test-button'),
                              onPressed:
                                  _isTestingModel ? null : _testCurrentModel,
                              child: Text(_isTestingModel ? '测试中' : '测试'),
                            ),
                          ],
                        ),
                      ),
                      AppSettingsRow(
                        title: '模型管理',
                        onTap: _openModelManagement,
                      ),
                      AppSettingsRow(
                        title: '生图模型',
                        onTap: _openImageModels,
                      ),
                    ],
                  ),
                  SizedBox(height: spacing.xl),
                  AppSectionGroup(
                    title: '外观与兼容',
                    children: [
                      SettingsThemeSelector(
                        activeTheme: activeTheme,
                        themes: AppThemeSpec.builtInThemes(),
                        onThemeSelected: (themeId) => ref
                            .read(appThemeControllerProvider.notifier)
                            .setTheme(themeId),
                      ),
                      AppSettingsRow(
                        key: const ValueKey('settings-ui-font-row'),
                        title: '字体',
                        disclosureIcon: LucideIcons.chevronDown,
                        onTap: () => _openUiFontPicker(activeFont),
                        trailing: _TrailingTextValue(
                          label: activeFont.label,
                        ),
                      ),
                      if (showCompatibilityAdapter)
                        AppSettingsRow(
                          title: '兼容适配器',
                          trailing: _TrailingTextValue(
                            label: (_chatCompletionsAdapterType ?? 'sdk')
                                .toUpperCase(),
                            emphasize: true,
                          ),
                        ),
                    ],
                  ),
                  SizedBox(height: spacing.xl),
                  AppSectionGroup(
                    title: '工具与安全',
                    children: [
                      AppSettingsRow(
                        key: const ValueKey('settings-web-search-row'),
                        title: '联网搜索',
                        onTap: _openWebSearchSettings,
                        trailing: _StaticValue(
                          label: _webSearchSummaryLabel(_webSearchConfig),
                          emphasize: _webSearchConfig == null ||
                              (!_webSearchConfig!.hasConfiguredGeneralSearch &&
                                  !_webSearchConfig!.openAlexEnabled &&
                                  !_webSearchConfig!.wikimediaImagesEnabled),
                        ),
                      ),
                      if (ref.watch(memoryStoreProvider) != null)
                        const MemorySettingsRow(),
                      if (supportsTaskNotifications)
                        AppSettingsRow.toggle(
                          title: '系统任务提醒',
                          description: '退到后台后，通过系统通知提醒任务完成或待回应。',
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
                      AppSettingsRow(
                        title: '执行模式',
                        disclosureIcon: LucideIcons.chevronDown,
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
                  AppSectionGroup(
                    title: '扩展能力',
                    children: [
                      if (ref.watch(artifactLibraryAvailableProvider))
                        AppSettingsRow(
                          title: AppChatIcon.library.label,
                          onTap: () => Navigator.of(context).push<void>(
                            MaterialPageRoute(
                              builder: (_) => const ArtifactLibraryPage(),
                            ),
                          ),
                        ),
                      if (ref.watch(_personalTaskSupportProvider).valueOrNull ==
                          true)
                        AppSettingsRow(
                          title: '个人任务',
                          onTap: _openPersonalTasks,
                        ),
                      if (!kIsWeb)
                        AppSettingsRow(
                          title: '精选组件',
                          onTap: _openComponentCatalog,
                        ),
                      AppSettingsRow(
                        title: '管理 Skills',
                        description: _skills.isEmpty
                            ? '未安装'
                            : '$enabledSkillCount/${_skills.length} 已启用',
                        onTap: _isInstallingSkill ? null : _openSkillManagement,
                        trailing: _isInstallingSkill
                            ? Row(
                                mainAxisSize: MainAxisSize.min,
                                spacing: spacing.xs,
                                children: const [
                                  working,
                                  Text('安装中'),
                                ],
                              )
                            : null,
                      ),
                      if (kDebugMode)
                        Consumer(builder: (context, ref, _) {
                          final idle = ref.watch(sendPhaseProvider) ==
                              ChatSendPhase.idle;
                          return AppSettingsRow(
                            title: '调试中心',
                            trailing: idle ? null : const Text('回答结束后可用'),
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
          toolNames: trustedToolNames,
          tone: AppBadgeTone.active,
          removeKeyBuilder: (toolName) => ValueKey('remove-trusted-$toolName'),
          removeTooltip: (name) => '撤销 $name 的长期授权',
          onRemove: onRemoveTrusted,
        ),
        _PermissionBucket(
          title: '已阻止工具',
          toolNames: blockedToolNames,
          tone: AppBadgeTone.warning,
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
    required this.toolNames,
    required this.tone,
    required this.removeKeyBuilder,
    required this.removeTooltip,
    required this.onRemove,
  });

  final String title;
  final List<String> toolNames;
  final AppBadgeTone tone;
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
            padding: EdgeInsets.only(bottom: spacing.xs),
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
          child: AppSettingsRow(
            title: widget.title,
            trailing: _StaticValue(label: '${names.length} 项'),
            onTap:
                canExpand ? () => setState(() => _expanded = !_expanded) : null,
            disclosureIcon: _expanded
                ? LucideIcons.chevronUp
                : LucideIcons.chevronDown,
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
  final AppBadgeTone tone;
  final String tooltip;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).extension<AppThemeSpec>()!;
    final spacing = Theme.of(context).extension<AppSpacing>()!;
    final radius = Theme.of(context).extension<AppRadius>()!;
    final color = tone == AppBadgeTone.warning
        ? colors.workflowWarning
        : colors.semantic.interaction.focus;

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
                      style: context.uiText(AppTextRole.micro)),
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
                icon: AppIcon(LucideIcons.x, size: AppIconSize.sm, color: color),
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

class _UiFontSelectionSheet extends StatelessWidget {
  const _UiFontSelectionSheet({
    required this.selectedId,
  });

  final String selectedId;

  @override
  Widget build(BuildContext context) {
    final spacing = Theme.of(context).extension<AppSpacing>()!;
    const options = AppUiFontOption.builtInOptions;

    return SingleChildScrollView(
      key: const ValueKey('ui-font-picker-sheet'),
      padding: EdgeInsets.symmetric(horizontal: spacing.lg),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < options.length; i++) ...[
            if (i > 0) SizedBox(height: spacing.xs),
            DocumentFontPreviewScope(
              config: DocumentFontPreviewConfig(
                uiFontFamily: options[i].fontFamily,
                documentFontFamily: options[i].fontFamily,
                documentFontFallback: AppTypography.documentFontFallback,
              ),
              child: AppChoiceTile(
                key: ValueKey('ui-font-option-${options[i].id}'),
                selected: options[i].id == selectedId,
                title: options[i].label,
                detail:
                    '${options[i].description}\n789% · 98.7% · Architecture · v1.0.0',
                onSelect: () => Navigator.of(context).pop(options[i].id),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
