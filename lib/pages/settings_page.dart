import 'package:ai_chat/widgets/shared/app_compact_switch.dart';
import 'package:ai_chat/theme/app_control_style.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/llm/llm_provider_config.dart';
import '../models/llm/llm_provider_model.dart';
import '../models/skill/duplicate_skill_invocation_mode.dart';
import '../models/skill/skill_descriptor.dart';
import '../models/tool/tool_policy.dart';
import '../providers/chat_providers.dart';
import '../providers/task_notifications.dart';
import '../providers/turn_presentation_providers.dart';
import '../providers/memory_providers.dart';
import '../providers/speech_recognition_providers.dart';
import '../widgets/settings/memory_settings_sheet.dart';
import '../widgets/settings/speech_recognition_sheet.dart';
import '../widgets/chat_timeline/turn_presentation_sheet.dart';
import '../providers/dsh_connection_providers.dart';
import '../services/llm_model_test_service.dart';
import '../theme/app_motion.dart';
import '../theme/app_radius.dart';
import '../theme/app_spacing.dart';
import '../theme/app_theme_controller.dart';
import '../theme/app_theme_spec.dart';
import '../widgets/animations/action_mark.dart';
import '../widgets/settings/immersive_settings_scaffold.dart';
import '../widgets/shared/app_fields.dart';
import '../widgets/settings/settings_row.dart';
import '../widgets/settings/settings_summary_group.dart';
import '../widgets/settings/settings_value_badge.dart';
import '../widgets/shared/app_bottom_sheet.dart';
import 'model_management_page.dart';

class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key});

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _DshConnectionForm extends StatefulWidget {
  const _DshConnectionForm();

  @override
  State<_DshConnectionForm> createState() => _DshConnectionFormState();
}

class _DshConnectionFormState extends State<_DshConnectionForm> {
  final _launchUrl = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _launchUrl.dispose();
    super.dispose();
  }

  void _apply() {
    try {
      final config = DshDebugConnection.fromLaunchUrl(_launchUrl.text);
      Navigator.of(context).pop(config);
    } on FormatException {
      setState(() => _error = '请输入含启动令牌的 DSH 地址');
    }
  }

  @override
  Widget build(BuildContext context) {
    final spacing = Theme.of(context).extension<AppSpacing>()!;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppTextInputField(
          label: 'DSH 启动地址',
          hintText: '粘贴含令牌的启动地址',
          controller: _launchUrl,
          obscureText: true,
          textInputAction: TextInputAction.done,
          onFieldSubmitted: (_) => _apply(),
          errorText: _error,
        ),
        SizedBox(height: spacing.sm),
        FilledButton(onPressed: _apply, child: const Text('应用')),
      ],
    );
  }
}

class _DshAndroidKeyForm extends StatefulWidget {
  const _DshAndroidKeyForm({required this.initialValue});

  final String initialValue;

  @override
  State<_DshAndroidKeyForm> createState() => _DshAndroidKeyFormState();
}

class _DshAndroidKeyFormState extends State<_DshAndroidKeyForm> {
  late final _apiKey = TextEditingController(text: widget.initialValue);

  @override
  void dispose() {
    _apiKey.dispose();
    super.dispose();
  }

  void _apply() => Navigator.of(context).pop(_apiKey.text);

  @override
  Widget build(BuildContext context) {
    final spacing = Theme.of(context).extension<AppSpacing>()!;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppTextInputField(
          label: 'DeepSeek API Key',
          hintText: '留空使用端内已有凭据',
          controller: _apiKey,
          obscureText: true,
          textInputAction: TextInputAction.done,
          onFieldSubmitted: (_) => _apply(),
        ),
        SizedBox(height: spacing.sm),
        FilledButton(onPressed: _apply, child: const Text('保存')),
      ],
    );
  }
}

class _SettingsPageState extends ConsumerState<SettingsPage> {
  bool _didScheduleBootstrapReadyLoad = false;
  bool _isLoading = true;
  bool _isTestingModel = false;
  bool _isLoadingSkills = true;
  bool _isInstallingSkill = false;
  ToolExecutionMode _toolExecutionMode = ToolExecutionMode.balanced;
  DuplicateSkillInvocationMode _duplicateSkillInvocationMode =
      DuplicateSkillInvocationMode.reuse;
  List<String> _trustedToolNames = const [];
  List<String> _blockedToolNames = const [];
  List<SkillDescriptor> _skills = const [];
  String? _latestSkillInstallUrl;
  String? _chatCompletionsAdapterType;
  LlmProviderConfig? _currentProvider;
  LlmProviderModel? _currentModel;
  bool _changingAndroidDshHost = false;

  Future<void> _configureAndroidDshApiKey() async {
    final repository = ref.read(appSettingsRepositoryProvider);
    final value = await showAppBottomSheet<String>(
      context: context,
      mode: AppBottomSheetMode.adaptive,
      title: 'DeepSeek API Key',
      body: _DshAndroidKeyForm(initialValue: repository.getDshApiKey()),
    );
    if (!mounted || value == null) return;
    await repository.setDshApiKey(value);
    ref.read(dshApiKeyProvider.notifier).state = value.trim();
  }

  Future<void> _configureDsh() async {
    final result = await showAppBottomSheet<DshDebugConnection>(
      context: context,
      mode: AppBottomSheetMode.adaptive,
      title: 'DSH 调试连接',
      body: const _DshConnectionForm(),
    );
    if (!mounted || result == null) return;
    if (ref.read(dshDebugConnectionProvider)?.isEmbedded != true) {
      await _applyDshConnection(result);
      return;
    }
    setState(() => _changingAndroidDshHost = true);
    try {
      await stopAndroidDshHost();
      if (mounted) await _applyDshConnection(result);
    } on Exception {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('端内 DSH 停止失败')),
      );
    } finally {
      if (mounted) setState(() => _changingAndroidDshHost = false);
    }
  }

  Future<void> _applyDshConnection(
    DshDebugConnection? result, {
    bool awaitHistoryRefresh = true,
  }) async {
    if (result != null &&
        result.matches(ref.read(dshDebugConnectionProvider))) {
      ref.invalidate(dshConnectionVerificationProvider);
      return;
    }
    ref.read(dshDebugConnectionProvider.notifier).state = result;
    final group = ref.read(currentGroupProvider);
    if (group?.backendId == dshBackendId && group?.id != null) {
      final refresh = ref.read(chatControllerProvider).loadMessages();
      if (awaitHistoryRefresh) await refresh;
    }
  }

  Future<void> _toggleAndroidDshHost() async {
    if (_changingAndroidDshHost) return;
    final stop = ref.read(dshDebugConnectionProvider)?.isEmbedded == true;
    setState(() => _changingAndroidDshHost = true);
    try {
      if (stop) {
        await stopAndroidDshHost();
        if (mounted) await _applyDshConnection(null);
      } else {
        final result = await startAndroidDshHost(
          ref.read(dshApiKeyProvider),
        );
        if (mounted) {
          await _applyDshConnection(result, awaitHistoryRefresh: false);
        }
      }
    } on Exception {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(stop ? '端内 DSH 停止失败' : '端内 DSH 启动失败')),
      );
    } finally {
      if (mounted) setState(() => _changingAndroidDshHost = false);
    }
  }

  @override
  void initState() {
    super.initState();
  }

  Future<void> _loadSettings() async {
    final repository = ref.read(appSettingsRepositoryProvider);
    ref.read(dshApiKeyProvider.notifier).state = repository.getDshApiKey();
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
        if (model.id == selection.selectedModelId) {
          currentModel = model;
          break;
        }
      }
      currentModel ??=
          currentProvider.models.isEmpty ? null : currentProvider.models.first;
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
      _isLoadingSkills = false;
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
        ),
      ),
    );
    await _loadSettings();
  }

  Future<void> _openSkillManagement() async {
    final result = await showAppBottomSheet<String>(
      context: context,
      mode: AppBottomSheetMode.adaptive,
      title: '安装 Skill',
      subtitle: '输入公开 GitHub 仓库或 tree 子目录 URL。推荐直接填写 skill 子目录地址。',
      bodyPadding: EdgeInsets.fromLTRB(
        Theme.of(context).extension<AppSpacing>()!.lg,
        Theme.of(context).extension<AppSpacing>()!.sm,
        Theme.of(context).extension<AppSpacing>()!.lg,
        Theme.of(context).extension<AppSpacing>()!.lg,
      ),
      body: _SkillQuickManageSheet(
        skills: _skills,
        isLoading: _isLoadingSkills,
        isInstalling: _isInstallingSkill,
        duplicateMode: _duplicateSkillInvocationMode,
        latestInstallUrl: _latestSkillInstallUrl,
        onReloadModeChanged: (reload) {
          _saveDuplicateSkillInvocationMode(
            reload
                ? DuplicateSkillInvocationMode.reload
                : DuplicateSkillInvocationMode.reuse,
          );
        },
        onSkillToggled: _toggleSkill,
      ),
    );
    if (result == null || result.trim().isEmpty) {
      return;
    }
    setState(() {
      _isInstallingSkill = true;
    });
    try {
      await ref
          .read(appSettingsRepositoryProvider)
          .saveLatestSkillInstallUrl(result);
      await ref
          .read(skillInstallerServiceProvider)
          .installFromGitHubUrl(result);
      await _loadSettings();
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Skill 安装成功')),
      );
    } catch (error) {
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Skill 安装失败: $error')),
      );
    } finally {
      if (mounted) {
        setState(() {
          _isInstallingSkill = false;
        });
      }
    }
  }

  Future<void> _toggleSkill(SkillDescriptor skill, bool enabled) async {
    final repository = ref.read(appSettingsRepositoryProvider);
    if (enabled) {
      await repository.enableSkillId(skill.id);
    } else {
      await repository.disableSkillId(skill.id);
    }
    await _loadSkills();
  }

  Future<void> _testCurrentModel() async {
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
      final result = await LlmModelTestService().testModel(
        provider: provider,
        model: model,
      );
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('测试成功: $result')),
      );
    } catch (error) {
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('测试失败: $error')),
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
      subtitle: '当前页只做轻量切换，详细说明保留在工具与安全分组中。',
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
    final dshConnection = dshDebugConnectionSupported
        ? ref.watch(dshDebugConnectionProvider)
        : null;
    final dshVerification = dshConnection == null
        ? null
        : ref.watch(dshConnectionVerificationProvider);
    final androidDshAvailable = dshDebugConnectionSupported &&
        ref.watch(dshAndroidHostAvailableProvider).valueOrNull == true;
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
          ? const Center(child: CircularProgressIndicator())
          : SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(
                spacing.lg,
                ImmersiveSettingsScaffold.contentStartPadding(
                  context,
                  headerStyle: SettingsHeaderStyle.root,
                ),
                spacing.lg,
                spacing.xl,
              ),
              child: Column(
                children: [
                  if (dshDebugConnectionSupported)
                    SettingsSummaryGroup(
                      title: androidDshAvailable ? 'DSH 后端' : '远端后端',
                      children: [
                        if (androidDshAvailable)
                          SettingsRow(
                            title: 'DeepSeek API Key',
                            leading: const Icon(Icons.key_outlined),
                            subtitle: ref.watch(dshApiKeyProvider).isEmpty
                                ? '未设置'
                                : dshConnection?.isEmbedded == true
                                    ? '已设置，重启后生效'
                                    : '已设置',
                            onTap: _changingAndroidDshHost
                                ? null
                                : _configureAndroidDshApiKey,
                            trailing: const _StaticValue(label: '配置'),
                          ),
                        if (androidDshAvailable)
                          SettingsRow(
                            title: '端内 DSH',
                            leading: _changingAndroidDshHost
                                ? working
                                : const Icon(Icons.smartphone_outlined),
                            onTap: _changingAndroidDshHost
                                ? null
                                : _toggleAndroidDshHost,
                            trailing: _StaticValue(
                              label: _changingAndroidDshHost
                                  ? '处理中'
                                  : dshConnection?.isEmbedded == true
                                      ? '点击停止'
                                      : '点击启动',
                            ),
                          ),
                        SettingsRow(
                          title: 'DSH 调试连接',
                          leading: dshVerification?.isLoading == true
                              ? working
                              : const Icon(Icons.link),
                          onTap: _changingAndroidDshHost ? null : _configureDsh,
                          subtitle: dshConnection?.isEmbedded == true
                              ? '当前使用端内宿主'
                              : dshConnection?.origin.host,
                          trailing: _StaticValue(
                            label: dshVerification?.when(
                                  data: (_) => '已验证',
                                  error: (_, __) => '已配置 · 验证失败',
                                  loading: () => '已配置 · 验证中',
                                  skipLoadingOnReload: false,
                                  skipLoadingOnRefresh: false,
                                ) ??
                                '未配置',
                          ),
                        ),
                        if (dshConnection != null)
                          SettingsRow(
                            title: '新对话使用 DSH',
                            leading: const Icon(Icons.chat_bubble_outline),
                            trailing: AppCompactSwitch(
                              value: ref.watch(dshDefaultForNewChatsProvider),
                              onChanged: (value) => ref
                                  .read(dshDefaultForNewChatsProvider.notifier)
                                  .state = value,
                            ),
                          ),
                      ],
                    ),
                  if (dshDebugConnectionSupported) SizedBox(height: spacing.xl),
                  SettingsSummaryGroup(
                    title: '模型与运行时',
                    children: [
                      SettingsRow(
                        title: '当前 Provider',
                        leading: const Icon(Icons.hub_outlined),
                        trailing: _StaticValue(
                          label: provider?.name ?? '未配置',
                          emphasize: provider == null,
                        ),
                      ),
                      SettingsRow(
                        title: '当前 Model',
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
                      if (ref.watch(appleSpeechSupportedPlatformProvider))
                        const SpeechRecognitionSettingsRow(),
                    ],
                  ),
                  SizedBox(height: spacing.xl),
                  SettingsSummaryGroup(
                    title: '工具与安全',
                    children: [
                      if (ref.watch(memoryStoreProvider) != null)
                        const MemorySettingsRow(),
                      if (supportsTaskNotifications)
                        SettingsRow(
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
                                SnackBar(content: Text(enabled
                                    ? '未能开启提醒，请检查系统通知权限'
                                    : '未能更新提醒设置')),
                              );
                            },
                          ),
                        ),
                      SettingsRow(
                        title: '执行模式',
                        leading: const Icon(Icons.bolt_outlined),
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
                      SettingsRow(
                        title: '已安装 Skills',
                        leading: const Icon(Icons.extension_outlined),
                        trailing: _TrailingTextValue(
                          label: '$enabledSkillCount/${_skills.length}',
                          emphasize: enabledSkillCount > 0,
                        ),
                      ),
                      SettingsRow(
                        title: '管理 Skills',
                        leading: const Icon(Icons.folder_open_outlined),
                        onTap: _openSkillManagement,
                        trailing: const SizedBox.shrink(),
                      ),
                      SettingsRow(
                        title: '重复调用时重载',
                        leading: const Icon(Icons.refresh_rounded),
                        padding: EdgeInsets.symmetric(
                          horizontal: spacing.lg,
                          vertical: spacing.xs,
                        ),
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
                    ],
                  ),
                  SizedBox(height: spacing.xl),
                  SettingsSummaryGroup(
                    title: '外观与兼容',
                    children: [
                      Padding(
                        padding: EdgeInsets.fromLTRB(
                          spacing.md,
                          spacing.md,
                          spacing.md,
                          spacing.xs,
                        ),
                        child: _ThemeSelectorBlock(
                          activeThemeId: activeTheme.id,
                          onThemeSelected: (themeId) => ref
                              .read(appThemeControllerProvider.notifier)
                              .setTheme(themeId),
                        ),
                      ),
                      SettingsRow(
                        title: '对话过程',
                        leading: const Icon(Icons.account_tree_outlined),
                        trailing: _TrailingTextValue(
                          label: ref.watch(turnPresentationModeProvider).label,
                        ),
                        onTap: () => showTurnPresentationSheet(context, ref),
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
    final spacing = Theme.of(context).extension<AppSpacing>()!;
    return Column(
      children: [
        _PermissionBucket(
          title: '长期授权工具',
          icon: Icons.verified_user_outlined,
          toolNames: trustedToolNames,
          tone: SettingsValueBadgeTone.active,
          removeKeyBuilder: (toolName) => ValueKey('remove-trusted-$toolName'),
          onRemove: onRemoveTrusted,
        ),
        Divider(height: 1, indent: spacing.md, endIndent: spacing.md),
        _PermissionBucket(
          title: '已阻止工具',
          icon: Icons.block_rounded,
          toolNames: blockedToolNames,
          tone: SettingsValueBadgeTone.warning,
          removeKeyBuilder: (toolName) => ValueKey('remove-blocked-$toolName'),
          onRemove: onRemoveBlocked,
        ),
      ],
    );
  }
}

class _PermissionBucket extends StatelessWidget {
  const _PermissionBucket({
    required this.title,
    required this.icon,
    required this.toolNames,
    required this.tone,
    required this.removeKeyBuilder,
    required this.onRemove,
  });

  final String title;
  final IconData icon;
  final List<String> toolNames;
  final SettingsValueBadgeTone tone;
  final Key Function(String toolName) removeKeyBuilder;
  final Future<void> Function(String toolName) onRemove;

  @override
  Widget build(BuildContext context) {
    final spacing = Theme.of(context).extension<AppSpacing>()!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SettingsRow(
          leading: Icon(icon),
          title: title,
          trailing: _StaticValue(label: '${toolNames.length} 项'),
        ),
        if (toolNames.isNotEmpty)
          Padding(
            padding: EdgeInsets.fromLTRB(spacing.lg, 0, spacing.lg, spacing.md),
            child: Wrap(
              spacing: spacing.sm,
              runSpacing: spacing.sm,
              children: [
                for (final name in toolNames.take(3))
                  _SettingsToolChip(
                    label: name,
                    tone: tone,
                    removeKey: removeKeyBuilder(name),
                    onRemove: () => onRemove(name),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

class _SettingsToolChip extends StatefulWidget {
  const _SettingsToolChip({
    required this.label,
    required this.removeKey,
    required this.onRemove,
    this.tone = SettingsValueBadgeTone.neutral,
  });

  final String label;
  final Key removeKey;
  final VoidCallback onRemove;
  final SettingsValueBadgeTone tone;

  @override
  State<_SettingsToolChip> createState() => _SettingsToolChipState();
}

class _SettingsToolChipState extends State<_SettingsToolChip> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).extension<AppThemeSpec>()!;
    final motion = Theme.of(context).extension<AppMotion>()!;
    final spacing = Theme.of(context).extension<AppSpacing>()!;
    final radius = Theme.of(context).extension<AppRadius>()!;

    return AnimatedScale(
      scale: _pressed ? 0.985 : 1,
      duration: context.motionDuration(motion.instant),
      curve: motion.easeOut,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: _backgroundColor(colors),
          borderRadius: BorderRadius.circular(radius.pill),
        ),
        child: Padding(
          padding: EdgeInsets.only(
            left: spacing.sm,
            top: spacing.xxs + 1,
            bottom: spacing.xxs + 1,
            right: spacing.xxs + 1,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                widget.label,
                style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      color: _foregroundColor(colors),
                      fontWeight: FontWeight.w700,
                    ),
              ),
              SizedBox(width: spacing.xxs),
              InkWell(
                key: widget.removeKey,
                borderRadius: BorderRadius.circular(radius.pill),
                onTap: widget.onRemove,
                onHighlightChanged: (value) {
                  if (_pressed != value) {
                    setState(() {
                      _pressed = value;
                    });
                  }
                },
                child: Padding(
                  padding: EdgeInsets.all(spacing.xxs + 1),
                  child: Icon(
                    Icons.close_rounded,
                    size: 14,
                    color: _foregroundColor(colors),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Color _backgroundColor(AppThemeSpec colors) {
    switch (widget.tone) {
      case SettingsValueBadgeTone.neutral:
        return colors.assistantSurface.withValues(alpha: 0.92);
      case SettingsValueBadgeTone.active:
        return colors.workflowRunning.withValues(alpha: 0.12);
      case SettingsValueBadgeTone.success:
        return colors.workflowSuccess.withValues(alpha: 0.12);
      case SettingsValueBadgeTone.warning:
        return colors.workflowWarning.withValues(alpha: 0.14);
    }
  }

  Color _foregroundColor(AppThemeSpec colors) {
    switch (widget.tone) {
      case SettingsValueBadgeTone.neutral:
        return colors.primaryText;
      case SettingsValueBadgeTone.active:
        return colors.workflowRunning;
      case SettingsValueBadgeTone.success:
        return colors.workflowSuccess;
      case SettingsValueBadgeTone.warning:
        return colors.workflowWarning;
    }
  }
}

class _ThemeSelectorBlock extends StatelessWidget {
  const _ThemeSelectorBlock({
    required this.activeThemeId,
    required this.onThemeSelected,
  });

  final String activeThemeId;
  final ValueChanged<String> onThemeSelected;

  @override
  Widget build(BuildContext context) {
    final spacing = Theme.of(context).extension<AppSpacing>()!;
    final activeTheme =
        AppThemeSpec.resolveById(activeThemeId) ?? AppThemeSpec.light();
    final themes = AppThemeSpec.builtInThemes();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(0, 0, 0, spacing.sm),
          child: Row(
            children: [
              Text(
                '主题',
                style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
              ),
              const Spacer(),
              Text(
                activeTheme.displayName,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: Theme.of(context)
                          .extension<AppThemeSpec>()!
                          .secondaryText,
                      fontWeight: FontWeight.w600,
                    ),
              ),
            ],
          ),
        ),
        Row(
          children: [
            for (final theme in themes) ...[
              Expanded(
                child: _ThemeOptionCard(
                  themeId: theme.id,
                  title: theme.displayName,
                  previewTheme: theme,
                  selected: theme.id == activeThemeId,
                  onTap: () => onThemeSelected(theme.id),
                ),
              ),
              if (theme != themes.last) SizedBox(width: spacing.sm),
            ],
          ],
        ),
      ],
    );
  }
}

class _ThemeOptionCard extends StatefulWidget {
  const _ThemeOptionCard({
    required this.themeId,
    required this.title,
    required this.previewTheme,
    required this.selected,
    required this.onTap,
  });

  final String themeId;
  final String title;
  final AppThemeSpec previewTheme;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_ThemeOptionCard> createState() => _ThemeOptionCardState();
}

class _ThemeOptionCardState extends State<_ThemeOptionCard> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).extension<AppThemeSpec>()!;
    final motion = Theme.of(context).extension<AppMotion>()!;
    final spacing = Theme.of(context).extension<AppSpacing>()!;
    final radius = Theme.of(context).extension<AppRadius>()!;

    return AnimatedScale(
      scale: _pressed ? 0.985 : 1,
      duration: context.motionDuration(motion.instant),
      curve: motion.easeOut,
      child: InkWell(
        key: ValueKey('theme-option-${widget.themeId}'),
        onTap: widget.onTap,
        borderRadius: BorderRadius.circular(radius.lg),
        onHighlightChanged: (value) {
          if (_pressed != value) {
            setState(() {
              _pressed = value;
            });
          }
        },
        child: AnimatedContainer(
          duration: context.motionDuration(motion.quick),
          curve: motion.easeOut,
          constraints: const BoxConstraints(minHeight: 124),
          padding: EdgeInsets.fromLTRB(
            spacing.sm,
            spacing.sm,
            spacing.sm,
            spacing.xs,
          ),
          decoration: BoxDecoration(
            color: widget.selected
                ? colors.assistantSurface
                : colors.chatBackground
                    .withValues(alpha: _pressed ? 0.98 : 0.92),
            borderRadius: BorderRadius.circular(radius.lg),
            border: Border.all(
              color: widget.selected
                  ? colors.workflowRunning.withValues(alpha: 0.76)
                  : colors.divider.withValues(alpha: 0.7),
              width: widget.selected ? 1.2 : 1,
            ),
            boxShadow: widget.selected
                ? [
                    BoxShadow(
                      color: colors.core.elevation.shadowColor
                          .withValues(alpha: 0.06),
                      blurRadius: 12,
                      spreadRadius: -8,
                      offset: const Offset(0, 6),
                    ),
                  ]
                : null,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AspectRatio(
                aspectRatio: 1.45,
                child: _ThemePreviewSwatch(
                  selected: widget.selected,
                  previewTheme: widget.previewTheme,
                ),
              ),
              SizedBox(height: spacing.xs),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                            color: widget.selected
                                ? colors.workflowRunning
                                : colors.primaryText,
                            fontWeight: FontWeight.w700,
                          ),
                    ),
                  ),
                  if (widget.selected)
                    Icon(
                      Icons.check_rounded,
                      size: 14,
                      color: colors.workflowRunning,
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ThemePreviewSwatch extends StatelessWidget {
  const _ThemePreviewSwatch({
    required this.selected,
    required this.previewTheme,
  });

  final bool selected;
  final AppThemeSpec previewTheme;

  @override
  Widget build(BuildContext context) {
    final colors = previewTheme;
    final spacing = Theme.of(context).extension<AppSpacing>()!;
    final radius = Theme.of(context).extension<AppRadius>()!;
    final isOlivePaper = previewTheme.id == 'olive-paper';

    return DecoratedBox(
      decoration: BoxDecoration(
        color: selected
            ? colors.chatBackground.withValues(alpha: 0.98)
            : colors.assistantSurface.withValues(alpha: 0.88),
        borderRadius: BorderRadius.circular(radius.md),
        border: Border.all(
          color: colors.divider.withValues(alpha: 0.46),
        ),
      ),
      child: Padding(
        padding: EdgeInsets.all(spacing.xs + 1),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: isOlivePaper ? 24 : 28,
                        height: 4,
                        decoration: BoxDecoration(
                          color: colors.secondaryText.withValues(
                            alpha: isOlivePaper ? 0.55 : 0.72,
                          ),
                          borderRadius: BorderRadius.circular(999),
                        ),
                      ),
                      SizedBox(height: spacing.xxs + 2),
                      Container(
                        width: isOlivePaper ? 30 : 22,
                        height: 4,
                        decoration: BoxDecoration(
                          color: colors.secondaryText.withValues(
                            alpha: isOlivePaper ? 0.32 : 0.45,
                          ),
                          borderRadius: BorderRadius.circular(999),
                        ),
                      ),
                    ],
                  ),
                ),
                Container(
                  width: 12,
                  height: 12,
                  decoration: BoxDecoration(
                    color: isOlivePaper
                        ? colors.workflowRunning.withValues(alpha: 0.82)
                        : colors.workflowWarning.withValues(alpha: 0.86),
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
              ],
            ),
            SizedBox(height: spacing.xs),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Container(
                    height: 22,
                    decoration: BoxDecoration(
                      color: (isOlivePaper
                              ? colors.toolWorkflowSurface
                              : colors.structuredSurface)
                          .withValues(alpha: isOlivePaper ? 0.78 : 0.72),
                      borderRadius: BorderRadius.circular(radius.sm),
                    ),
                  ),
                ),
                SizedBox(width: spacing.xxs + 2),
                Container(
                  width: 24,
                  height: 22,
                  decoration: BoxDecoration(
                    color: (isOlivePaper
                            ? colors.structuredSurface
                            : colors.toolWorkflowSurface)
                        .withValues(alpha: isOlivePaper ? 0.72 : 0.8),
                    borderRadius: BorderRadius.circular(radius.sm),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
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
        return ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(item.title),
          subtitle: Text(item.subtitle),
          trailing: selected
              ? const Icon(Icons.check_rounded)
              : const SizedBox(width: 20),
          onTap: () => Navigator.of(context).pop(item.value),
        );
      },
      separatorBuilder: (_, __) => SizedBox(height: spacing.xs),
    );
  }
}

class _SkillQuickManageSheet extends StatelessWidget {
  const _SkillQuickManageSheet({
    required this.skills,
    required this.isLoading,
    required this.isInstalling,
    required this.duplicateMode,
    required this.latestInstallUrl,
    required this.onReloadModeChanged,
    required this.onSkillToggled,
  });

  final List<SkillDescriptor> skills;
  final bool isLoading;
  final bool isInstalling;
  final DuplicateSkillInvocationMode duplicateMode;
  final String? latestInstallUrl;
  final ValueChanged<bool> onReloadModeChanged;
  final Future<void> Function(SkillDescriptor skill, bool enabled)
      onSkillToggled;

  @override
  Widget build(BuildContext context) {
    final spacing = Theme.of(context).extension<AppSpacing>()!;
    final colors = Theme.of(context).extension<AppThemeSpec>()!;

    return ListView(
      shrinkWrap: true,
      children: [
        Padding(
          padding: EdgeInsets.symmetric(horizontal: spacing.lg),
          child: SettingsRow(
            title: '最近安装来源',
            subtitle: latestInstallUrl ?? '尚未记录安装来源',
            trailing: SettingsValueBadge(
              label: isInstalling
                  ? '安装中'
                  : (latestInstallUrl == null ? '无' : '已记录'),
            ),
          ),
        ),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: spacing.lg),
          child: SettingsRow(
            title: '重复调用时重载 Skill',
            subtitle: duplicateMode == DuplicateSkillInvocationMode.reload
                ? '重复调用会重新读取并加载 skill 内容。'
                : '重复调用直接复用已加载结果。',
            trailing: Switch(
              value: duplicateMode == DuplicateSkillInvocationMode.reload,
              onChanged: onReloadModeChanged,
            ),
          ),
        ),
        SizedBox(height: spacing.sm),
        if (isLoading)
          const Center(child: CircularProgressIndicator())
        else if (skills.isEmpty)
          Padding(
            padding: EdgeInsets.symmetric(horizontal: spacing.lg),
            child: Text(
              '当前没有已安装 skills。',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: colors.secondaryText,
                  ),
            ),
          )
        else
          ...skills.map(
            (skill) => Padding(
              padding: EdgeInsets.fromLTRB(
                spacing.lg,
                0,
                spacing.lg,
                spacing.sm,
              ),
              child: SettingsRow(
                title: skill.name,
                subtitle: skill.description,
                trailing: Switch(
                  value: skill.isEnabled,
                  onChanged: (value) => onSkillToggled(skill, value),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
