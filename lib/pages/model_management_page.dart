import 'package:ai_chat/widgets/shared/app_menu.dart';
import 'package:ai_chat/widgets/shared/app_surface.dart';
import 'package:flutter/material.dart';

import '../models/llm/llm_provider_config.dart';
import '../models/llm/llm_provider_model.dart';
import '../models/llm/llm_selection_state.dart';
import '../repositories/app_settings_repository.dart';
import '../services/llm_model_discovery_service.dart';
import '../services/llm_model_test_service.dart';
import '../theme/app_control_style.dart';
import '../theme/app_spacing.dart';
import '../theme/app_theme_context.dart';
import '../theme/app_theme_spec.dart';
import '../widgets/settings/immersive_settings_scaffold.dart';
import '../widgets/settings/settings_group_section.dart';
import 'provider_form_page.dart';

class ModelManagementPage extends StatefulWidget {
  final AppSettingsRepository repository;
  final LlmModelTestService? testService;
  final LlmModelDiscoveryService? discoveryService;

  const ModelManagementPage({
    super.key,
    required this.repository,
    this.testService,
    this.discoveryService,
  });

  @override
  State<ModelManagementPage> createState() => _ModelManagementPageState();
}

class _ModelManagementPageState extends State<ModelManagementPage> {
  late final LlmModelTestService _testService;
  late final LlmModelDiscoveryService _discoveryService;

  bool _isLoading = true;
  bool _isTestingCurrentModel = false;
  List<LlmProviderConfig> _providers = const [];
  LlmSelectionState _selection = const LlmSelectionState();

  @override
  void initState() {
    super.initState();
    _testService = widget.testService ?? LlmModelTestService();
    _discoveryService = widget.discoveryService ?? LlmModelDiscoveryService();
    _load();
  }

  Future<void> _load() async {
    final providers = await widget.repository.getProviders();
    final selection = await widget.repository.getSelectionState();
    if (!mounted) {
      return;
    }
    setState(() {
      _providers = providers;
      _selection = selection;
      _isLoading = false;
    });
  }

  Future<void> _openProviderForm([LlmProviderConfig? provider]) async {
    final result = await Navigator.of(context).push<LlmProviderConfig>(
      MaterialPageRoute(
        builder: (_) => ProviderFormPage(
          initialProvider: provider,
          repository: widget.repository,
          discoveryService: _discoveryService,
          testService: _testService,
        ),
      ),
    );
    if (result == null) {
      return;
    }
    await _load();
  }

  Future<void> _deleteProvider(LlmProviderConfig provider) async {
    final shouldDelete = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('删除 Provider'),
            content: Text('确定删除 ${provider.name} 吗？'),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(context).pop(true),
                child: const Text('删除'),
              ),
            ],
          ),
        ) ??
        false;
    if (!shouldDelete) {
      return;
    }
    await widget.repository.deleteProvider(provider.id);
    await _load();
  }

  LlmProviderConfig? get _currentProvider {
    for (final provider in _providers) {
      if (provider.id == _selection.selectedProviderId) {
        return provider;
      }
    }
    return _providers.isEmpty ? null : _providers.first;
  }

  LlmProviderModel? get _currentModel {
    final provider = _currentProvider;
    if (provider == null) {
      return null;
    }
    for (final model in provider.models) {
      if (model.id == _selection.selectedModelId) {
        return model;
      }
    }
    return provider.models.isEmpty ? null : provider.models.first;
  }

  Future<void> _testCurrentModel() async {
    final provider = _currentProvider;
    final model = _currentModel;
    if (provider == null || model == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('请先完成 Provider 与模型配置')),
      );
      return;
    }

    setState(() {
      _isTestingCurrentModel = true;
    });

    try {
      final result =
          await _testService.testModel(provider: provider, model: model);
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
          _isTestingCurrentModel = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final spacing = Theme.of(context).extension<AppSpacing>()!;
    final currentProvider = _currentProvider;
    final currentModel = _currentModel;

    return ImmersiveSettingsScaffold(
      title: '模型配置',
      headerStyle: SettingsHeaderStyle.nested,
      bodyPadding: EdgeInsets.zero,
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(
                spacing.lg,
                ImmersiveSettingsScaffold.contentStartPadding(
                  context,
                  headerStyle: SettingsHeaderStyle.nested,
                ),
                spacing.lg,
                spacing.lg,
              ),
              child: currentProvider == null
                  ? _EmptyProviderState(onCreateProvider: _openProviderForm)
                  : Column(
                      children: [
                        SettingsGroupSection(
                          title: '当前接入',
                          child: OverflowBar(
                            alignment: MainAxisAlignment.spaceBetween,
                            spacing: spacing.sm,
                            overflowSpacing: spacing.xs,
                            children: [
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(currentModel?.displayName ?? '未配置模型',
                                      style: context.sectionTitle),
                                  SizedBox(height: spacing.xxs),
                                  Text(currentProvider.name,
                                      style: context.captionStyle),
                                ],
                              ),
                              TextButton(
                                onPressed: currentModel == null ||
                                        _isTestingCurrentModel
                                    ? null
                                    : _testCurrentModel,
                                child: _isTestingCurrentModel
                                    ? const SizedBox.square(
                                        dimension: 18,
                                        child: CircularProgressIndicator(
                                            strokeWidth: 2))
                                    : const Text('测试当前模型'),
                              ),
                            ],
                          ),
                        ),
                        SizedBox(height: spacing.lg),
                        OverflowBar(
                          alignment: MainAxisAlignment.spaceBetween,
                          spacing: spacing.xs,
                          children: [
                            Padding(
                              padding: EdgeInsets.only(left: spacing.xs),
                              child: Text('Provider 列表',
                                  style:
                                      Theme.of(context).textTheme.titleSmall),
                            ),
                            TextButton.icon(
                              onPressed: _openProviderForm,
                              icon: const Icon(Icons.add_rounded, size: 18),
                              label: const Text('新增 Provider'),
                            ),
                          ],
                        ),
                        AppSurface(
                          child: Column(children: [
                            for (final provider in _providers) ...[
                              if (provider != _providers.first)
                                Divider(
                                    height: 1,
                                    indent: spacing.lg,
                                    endIndent: spacing.lg),
                              _ProviderListTile(
                                provider: provider,
                                isDefault: provider.id ==
                                    _selection.selectedProviderId,
                                onEdit: () => _openProviderForm(provider),
                                onDelete: () => _deleteProvider(provider),
                              ),
                            ],
                          ]),
                        ),
                      ],
                    ),
            ),
    );
  }
}

class _EmptyProviderState extends StatelessWidget {
  const _EmptyProviderState({required this.onCreateProvider});

  final VoidCallback onCreateProvider;

  @override
  Widget build(BuildContext context) {
    final spacing = Theme.of(context).extension<AppSpacing>()!;

    final colors = Theme.of(context).extension<AppThemeSpec>()!;

    return AppSurface(
      child: Padding(
        padding: EdgeInsets.all(spacing.xl),
        child: Column(
          children: [
            Icon(
              Icons.settings_ethernet_rounded,
              size: 28,
              color: colors.secondaryText,
            ),
            SizedBox(height: spacing.md),
            Text(
              '暂无 Provider，请先新增',
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
            ),
            SizedBox(height: spacing.xs),
            Text(
              '统一在这里管理 API Key、Base URL 和模型列表。建议先保存连接信息，再执行模型探测。',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: colors.secondaryText,
                    height: 1.5,
                  ),
            ),
            SizedBox(height: spacing.lg),
            FilledButton(
              onPressed: onCreateProvider,
              child: const Text('新增 Provider'),
            ),
          ],
        ),
      ),
    );
  }
}

class _ProviderListTile extends StatelessWidget {
  const _ProviderListTile({
    required this.provider,
    required this.isDefault,
    required this.onEdit,
    required this.onDelete,
  });

  final LlmProviderConfig provider;
  final bool isDefault;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final spacing = Theme.of(context).extension<AppSpacing>()!;
    final colors = context.appThemeSpec;
    final hasKey = provider.apiKey.trim().isNotEmpty;
    final meta = context.uiType(12, color: colors.secondaryText);
    return InkWell(
      onTap: onEdit,
      borderRadius: BorderRadius.circular(colors.core.radius.lg),
      child: Padding(
        padding:
            EdgeInsets.fromLTRB(spacing.lg, spacing.md, spacing.xs, spacing.md),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                          child: Text(provider.name,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style:
                                  context.uiType(16, weight: FontWeight.w600))),
                      if (isDefault) ...[
                        SizedBox(width: spacing.xs),
                        const AppBadge(label: '默认', tone: AppBadgeTone.active),
                      ],
                    ],
                  ),
                  SizedBox(height: spacing.xxs),
                  Text(provider.baseUrl,
                      style: context.uiType(13, color: colors.secondaryText),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis),
                  SizedBox(height: spacing.xs),
                  Wrap(
                    spacing: spacing.md,
                    runSpacing: spacing.xxs,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text('${provider.models.length} 个模型', style: meta),
                      Row(mainAxisSize: MainAxisSize.min, children: [
                        Icon(Icons.key_rounded,
                            size: 14, color: colors.secondaryText),
                        SizedBox(width: spacing.xxs),
                        Flexible(
                            child: Text(hasKey ? '已填写 API Key' : '未填写 API Key',
                                style: meta)),
                      ]),
                    ],
                  ),
                ],
              ),
            ),
            PopupMenuButton<_ProviderAction>(
              tooltip: '${provider.name} 的更多操作',
              icon: Icon(Icons.more_horiz_rounded, color: colors.secondaryText),
              onSelected: (action) => switch (action) {
                _ProviderAction.edit => onEdit(),
                _ProviderAction.delete => onDelete(),
              },
              popUpAnimationStyle: appMenuAnimation(context),
              constraints: const BoxConstraints(minWidth: 148, maxWidth: 280),
              itemBuilder: (context) => [
                appMenuItem(context,
                    value: _ProviderAction.edit,
                    icon: Icons.edit_outlined,
                    label: '编辑'),
                appMenuItem(context,
                    value: _ProviderAction.delete,
                    icon: Icons.delete_outline_rounded,
                    label: '删除',
                    destructive: true),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

enum _ProviderAction { edit, delete }
