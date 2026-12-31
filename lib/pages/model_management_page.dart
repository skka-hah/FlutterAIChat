import 'dart:convert';

import 'package:ai_chat/widgets/shared/app_icon.dart';
import 'package:ai_chat/widgets/shared/app_menu.dart';
import 'package:ai_chat/widgets/shared/app_page_scaffold.dart';
import 'package:ai_chat/widgets/shared/app_section_group.dart';
import 'package:ai_chat/widgets/shared/app_surface.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../models/llm/llm_provider_config.dart';
import '../models/llm/llm_provider_model.dart';
import '../models/llm/llm_selection_state.dart';
import '../repositories/app_settings_repository.dart';
import '../services/llm_model_discovery_service.dart';
import '../services/llm_model_test_service.dart';
import '../services/model_recommendation_controller.dart';
import '../theme/app_control_style.dart';
import '../theme/app_spacing.dart';
import '../theme/app_theme_context.dart';
import '../theme/app_theme_spec.dart';
import '../widgets/animations/action_mark.dart';
import '../widgets/confirm_dialog.dart';
import '../widgets/settings/settings_activity.dart';
import '../widgets/settings/model_recommendation_sheet.dart';
import '../widgets/settings/quick_provider_setup_sheet.dart';
import '../widgets/shared/app_bottom_sheet.dart';
import '../widgets/shared/app_status_indicator.dart';
import 'provider_form_page.dart';
import '../widgets/shared/app_press_feedback.dart';

class ModelManagementPage extends StatefulWidget {
  final AppSettingsRepository repository;
  final LlmModelTestService? testService;
  final LlmModelDiscoveryService? discoveryService;

  /// App-owned recommendations that remain available after leaving settings.
  final ModelRecommendationController? recommendations;

  const ModelManagementPage({
    super.key,
    required this.repository,
    this.testService,
    this.discoveryService,
    this.recommendations,
  });

  @override
  State<ModelManagementPage> createState() => _ModelManagementPageState();
}

class _ModelManagementPageState extends State<ModelManagementPage> {
  late final LlmModelTestService _testService;
  late final LlmModelDiscoveryService _discoveryService;

  bool _isLoading = true;
  bool _isTestingCurrentModel = false;
  String? _deletingId;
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

  Future<void> _openQuickProviderSetup() async {
    final result = await openQuickProviderSetupPage(
      context,
      repository: widget.repository,
      discoveryService: _discoveryService,
      testService: _testService,
      onOpenAdvancedSetup: () {
        if (!mounted) return;
        Navigator.of(context).pop();
        _openProviderForm();
      },
    );
    if (result == null || !mounted) return;
    await _load();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          '已启用 ${result.provider.name}（${result.selectedPrimaryModelId}）',
        ),
      ),
    );
  }

  Future<void> _deleteProvider(LlmProviderConfig provider) async {
    if (_deletingId != null || ModalRoute.isCurrentOf(context) != true) return;
    final repository = widget.repository;
    final messenger = ScaffoldMessenger.of(context);
    final motion = context.appThemeSpec.core.motion;
    var confirmed = false;
    await showDialog<void>(
      context: context,
      animationStyle: AnimationStyle(
        duration: context.motionDuration(motion.standard),
        reverseDuration: context.motionDuration(motion.quick),
      ),
      builder: (_) => ConfirmDialog(
        title: '确定删除 ${provider.name} 吗？',
        content:
            '${_providerOrigin(provider)}\n\n将从本机移除这条连接配置和 ${provider.models.length} 个模型。已保存的对话会保留。',
        confirmText: '删除',
        onConfirm: () => confirmed = true,
      ),
    );
    bool active() =>
        mounted &&
        ModalRoute.isCurrentOf(context) == true &&
        identical(repository, widget.repository);
    if (!confirmed || !active() || _deletingId != null) return;
    setState(() => _deletingId = provider.id);
    try {
      final current = await repository.getProviderById(provider.id);
      if (!active()) return;
      // A recommendation or another editor may have changed this connection.
      if (current == null ||
          jsonEncode(current.toJson()) != jsonEncode(provider.toJson())) {
        messenger.showSnackBar(
          const SnackBar(content: Text('配置已变更，请重新核对后再删除。')),
        );
      } else {
        await repository.deleteProvider(provider.id);
      }
      if (mounted && identical(repository, widget.repository)) await _load();
    } catch (_) {
      if (active()) {
        messenger.showSnackBar(
          const SnackBar(content: Text('无法确认删除结果，请重新打开模型配置核对。')),
        );
      }
    } finally {
      if (mounted) setState(() => _deletingId = null);
    }
  }

  Future<void> _openRecommendation(LlmProviderConfig provider) async {
    final controller = widget.recommendations;
    if (controller == null) return;
    await showAppBottomSheet<List<LlmProviderModel>>(
      context: context,
      mode: AppBottomSheetMode.fixed80,
      title: 'AI 推荐 · ${provider.name}',
      body: ModelRecommendationSheet(
        controller: controller,
        providerId: provider.id,
        existingIds: {for (final model in provider.models) model.id},
        onApplied: _load,
        onEditConnection: () async {
          final current = await widget.repository.getProviderById(provider.id);
          if (mounted && current != null) await _openProviderForm(current);
        },
      ),
    );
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
      if (model.id == _selection.selectedModelId &&
          widget.repository.canUseModelForChat(provider, model)) {
        return model;
      }
    }
    return null;
  }

  Future<void> _testCurrentModel() async {
    if (_isTestingCurrentModel) return;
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
      await _testService.testModel(provider: provider, model: model);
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

    return AppPageScaffold(
      title: '模型配置',
      headerStyle: AppPageHeaderStyle.nested,
      bodyPadding: EdgeInsets.zero,
      body: _isLoading
          ? const Center(child: SettingsActivity(label: '正在载入模型'))
          : SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(
                spacing.lg,
                AppPageScaffold.contentStartPadding(
                  context,
                  headerStyle: AppPageHeaderStyle.nested,
                ),
                spacing.lg,
                spacing.lg + MediaQuery.paddingOf(context).bottom,
              ),
              child: currentProvider == null
                  ? _EmptyProviderState(
                      onQuickSetup: _openQuickProviderSetup,
                      onCreateProvider: _openProviderForm,
                    )
                  : Column(
                      children: [
                        AppSectionGroup(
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
                                    ? const SettingsActivity(label: '正在测试模型')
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
                            Wrap(
                              spacing: spacing.xs,
                              children: [
                                TextButton(
                                  key: const ValueKey(
                                      'quick-provider-setup-entry'),
                                  onPressed: _openQuickProviderSetup,
                                  child: const Text('一键配置'),
                                ),
                                TextButton(
                                  onPressed: _openProviderForm,
                                  child: const Text('新增 Provider'),
                                ),
                              ],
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
                                onRecommend: widget.recommendations == null
                                    ? null
                                    : () => _openRecommendation(provider),
                                deleting: _deletingId == provider.id,
                                onDelete: _deletingId == null
                                    ? () => _deleteProvider(provider)
                                    : null,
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
  const _EmptyProviderState({
    required this.onQuickSetup,
    required this.onCreateProvider,
  });

  final VoidCallback onQuickSetup;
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
            AppIcon(
              LucideIcons.network,
              size: AppIconSize.xl,
              color: colors.secondaryText,
            ),
            SizedBox(height: spacing.md),
            Text(
              '暂无 Provider，请先新增',
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
            ),
            SizedBox(height: spacing.xs),
            Text(
              '填入连接信息后，可自动探测或手动添加模型。',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: colors.secondaryText,
                    height: 1.5,
                  ),
            ),
            SizedBox(height: spacing.lg),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: spacing.sm,
              runSpacing: spacing.xs,
              children: [
                FilledButton(
                  key: const ValueKey('quick-provider-setup-entry'),
                  onPressed: onQuickSetup,
                  child: const Text('一键快捷配置'),
                ),
                OutlinedButton(
                  onPressed: onCreateProvider,
                  child: const Text('新增 Provider'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

// Keep credentials, deployment paths and query parameters out of summaries.
String _providerOrigin(LlmProviderConfig provider) {
  final uri = Uri.tryParse(provider.baseUrl.trim());
  if (uri == null ||
      uri.host.isEmpty ||
      (uri.scheme != 'https' && uri.scheme != 'http')) {
    return '请检查连接地址';
  }
  return uri.origin;
}

class _ProviderListTile extends StatelessWidget {
  const _ProviderListTile({
    required this.provider,
    required this.isDefault,
    required this.onEdit,
    required this.onRecommend,
    required this.onDelete,
    required this.deleting,
  });

  final LlmProviderConfig provider;
  final bool isDefault;
  final VoidCallback onEdit;
  final VoidCallback? onRecommend;
  final VoidCallback? onDelete;
  final bool deleting;

  @override
  Widget build(BuildContext context) {
    final spacing = Theme.of(context).extension<AppSpacing>()!;
    final colors = context.appThemeSpec;
    final hasKey = provider.apiKey.trim().isNotEmpty;
    final meta = context.uiType(12, color: colors.secondaryText);
    return AppPressFeedback(
        pressedScale: 1,
        enabled: !deleting,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(colors.core.radius.lg)),
        child: InkWell(
          highlightColor: Colors.transparent,
          onTap: deleting ? null : onEdit,
          borderRadius: BorderRadius.circular(colors.core.radius.lg),
          child: Padding(
            padding: EdgeInsets.fromLTRB(
                spacing.lg, spacing.md, spacing.xs, spacing.md),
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
                                  style: context.uiType(16,
                                      weight: FontWeight.w600))),
                          if (isDefault) ...[
                            SizedBox(width: spacing.xs),
                            const AppBadge(
                                label: '默认', tone: AppBadgeTone.active),
                          ],
                        ],
                      ),
                      SizedBox(height: spacing.xxs),
                      Text(_providerOrigin(provider),
                          style:
                              context.uiType(13, color: colors.secondaryText),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis),
                      SizedBox(height: spacing.xs),
                      Wrap(
                        spacing: spacing.md,
                        runSpacing: spacing.xxs,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text('${provider.models.length} 个模型', style: meta),
                          if (deleting)
                            const AppStatusIndicator(
                              phase: AppStatusPhase.running,
                              label: '正在删除连接配置',
                              glyph: ActionGlyph.delete,
                            )
                          else
                            Text(hasKey ? '已填写 API Key' : '未填写 API Key',
                                style: meta),
                        ],
                      ),
                    ],
                  ),
                ),
                AppMenuButton<_ProviderAction>(
                  tooltip: '${provider.name} 的更多操作',
                  icon: AppIcon(LucideIcons.ellipsis,
                      size: AppIconSize.md, color: colors.secondaryText),
                  onSelected: deleting
                      ? null
                      : (action) => switch (action) {
                            _ProviderAction.edit => onEdit(),
                            _ProviderAction.recommend => onRecommend?.call(),
                            _ProviderAction.delete => onDelete?.call(),
                          },
                  items: [
                    const AppMenuItem(
                        value: _ProviderAction.edit,
                        icon: LucideIcons.pencil,
                        label: '编辑'),
                    if (onRecommend != null)
                      const AppMenuItem(
                          value: _ProviderAction.recommend,
                          icon: LucideIcons.sparkles,
                          label: 'AI 推荐模型'),
                    AppMenuItem(
                        enabled: onDelete != null,
                        value: _ProviderAction.delete,
                        icon: LucideIcons.trash2,
                        label: '删除',
                        destructive: true),
                  ],
                ),
              ],
            ),
          ),
        ));
  }
}

enum _ProviderAction { edit, recommend, delete }
