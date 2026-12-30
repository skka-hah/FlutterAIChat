import 'package:flutter/material.dart';

import '../models/llm/api_protocol_resolver.dart';
import '../models/llm/llm_provider_config.dart';
import '../models/llm/llm_provider_model.dart';
import '../repositories/app_settings_repository.dart';
import '../services/image_generation_config_resolver.dart';
import '../services/llm_model_discovery_service.dart';
import '../services/model_profile_resolver.dart';
import '../theme/app_control_style.dart';
import '../theme/app_theme_context.dart';
import '../widgets/settings/immersive_settings_scaffold.dart';
import '../widgets/settings/settings_activity.dart';
import '../widgets/settings/settings_row.dart';
import '../widgets/settings/settings_summary_group.dart';
import '../widgets/shared/app_bottom_sheet.dart';
import '../widgets/shared/app_choice_tile.dart';
import '../widgets/shared/model_search_field.dart';
import 'provider_form_page.dart';

/// Manages the global picture model and image-capable entries across providers.
class ImageModelManagementPage extends StatefulWidget {
  const ImageModelManagementPage({super.key, required this.repository});

  /// Shared provider catalog and the independent image model selection.
  final AppSettingsRepository repository;

  @override
  State<ImageModelManagementPage> createState() =>
      _ImageModelManagementPageState();
}

typedef _ImageModels = ({
  List<LlmProviderConfig> providers,
  ImageGenerationRuntimeConfig? active,
});

class _ImageModelManagementPageState extends State<ImageModelManagementPage> {
  late Future<_ImageModels> _data = _load();
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<_ImageModels> _load() async {
    final providers = await widget.repository.getProviders();
    final config = await widget.repository.getAdditionalConfig();
    return (
      providers: providers,
      active: const ImageGenerationConfigResolver().resolve(
        providers: providers,
        additionalConfig: config,
      ),
    );
  }

  void _refresh() {
    final data = _load();
    setState(() {
      _data = data;
    });
  }

  bool _isImageModel(LlmProviderConfig provider, LlmProviderModel model) =>
      model.supportsImageGeneration ||
      ModelProfileResolver.resolve(
            providerId: provider.id,
            baseUrl: provider.baseUrl,
            style: const ApiProtocolResolver().resolveStyle(provider.baseUrl,
                configuredStyle: provider.apiStyle),
            modelId: model.id,
            model: model,
          ).features.image?.generation ==
          true;

  Future<void> _openEditor({String? providerId, String? modelId}) async {
    final current = providerId == null
        ? null
        : await widget.repository.getProviderById(providerId);
    if (!mounted) return;
    if (providerId != null && current == null) {
      _refresh();
      return;
    }
    await Navigator.of(context).push(MaterialPageRoute<LlmProviderConfig>(
      builder: (_) => ProviderFormPage(
        initialProvider: current,
        repository: widget.repository,
        discoveryService: LlmModelDiscoveryService(),
        imageModelOnly: true,
        initialImageModelId: modelId,
      ),
    ));
    if (mounted) _refresh();
  }

  Future<void> _chooseProvider(List<LlmProviderConfig> providers) async {
    if (providers.isEmpty) return _openEditor();
    final gap = context.appThemeSpec.core.spacing;
    final result = await showAppBottomSheet<({String? providerId})>(
      context: context,
      mode: AppBottomSheetMode.adaptive,
      title: '选择生图供应商',
      bodyPadding: EdgeInsets.fromLTRB(gap.lg, 0, gap.lg, gap.lg),
      body: Builder(
          builder: (sheet) => ListView(
                shrinkWrap: true,
                children: [
                  for (final provider in providers)
                    AppChoiceTile(
                      title: provider.name,
                      selected: false,
                      compact: true,
                      onSelect: () =>
                          Navigator.of(sheet).pop((providerId: provider.id)),
                    ),
                  TextButton(
                    child: const Text('新增供应商'),
                    onPressed: () =>
                        Navigator.of(sheet).pop((providerId: null)),
                  ),
                ],
              )),
    );
    if (mounted && result != null) {
      await _openEditor(providerId: result.providerId);
    }
  }

  Widget _catalog(BuildContext context, _ImageModels data) {
    final gap = context.appThemeSpec.core.spacing;
    final models = {
      for (final provider in data.providers)
        provider:
            provider.models.where((m) => _isImageModel(provider, m)).toList(),
    };
    final count = models.values.fold(0, (sum, items) => sum + items.length);
    final query = count >= modelSearchThreshold ? _search.text : '';
    final visible = {
      for (final entry in models.entries)
        entry.key: entry.value.where((m) => matchesModel(m, query)).toList(),
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: TextButton(
            onPressed: () => _chooseProvider(data.providers),
            child: const Text('添加生图模型'),
          ),
        ),
        if (count >= modelSearchThreshold) ...[
          ModelSearchField(
            controller: _search,
            onChanged: (_) => setState(() {}),
          ),
          SizedBox(height: gap.md),
        ],
        if (visible.values.every((items) => items.isEmpty))
          Text(count == 0 ? '暂无生图模型' : '没有匹配的模型', style: context.captionStyle),
        for (final entry in visible.entries)
          if (entry.value.isNotEmpty) ...[
            SettingsSummaryGroup(
              title: entry.key.name,
              children: [
                for (final model in entry.value)
                  SettingsRow(
                    title: model.displayName,
                    subtitle: model.displayName == model.id ? null : model.id,
                    trailing: data.active?.providerId == entry.key.id &&
                            data.active?.model == model.id
                        ? Text('当前使用', style: context.captionStyle)
                        : !model.supportsImageGeneration
                            ? Text('未启用', style: context.captionStyle)
                            : const SizedBox.shrink(),
                    onTap: () => _openEditor(
                        providerId: entry.key.id, modelId: model.id),
                  ),
              ],
            ),
            SizedBox(height: gap.lg),
          ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final gap = context.appThemeSpec.core.spacing;
    return ImmersiveSettingsScaffold(
      title: '生图模型',
      headerStyle: SettingsHeaderStyle.nested,
      bodyPadding: EdgeInsets.zero,
      body: FutureBuilder<_ImageModels>(
        future: _data,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: SettingsActivity(label: '正在读取生图模型'));
          }
          final data = snapshot.data;
          if (data == null) {
            return Center(
                child: TextButton(
                    onPressed: _refresh, child: const Text('重试读取生图模型')));
          }
          return SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(
              gap.lg,
              ImmersiveSettingsScaffold.contentStartPadding(context,
                  headerStyle: SettingsHeaderStyle.nested),
              gap.lg,
              gap.lg + MediaQuery.paddingOf(context).bottom,
            ),
            child: _catalog(context, data),
          );
        },
      ),
    );
  }
}
