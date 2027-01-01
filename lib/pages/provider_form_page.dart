import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../models/llm/api_protocol_resolver.dart';
import '../models/llm/llm_provider_config.dart';
import '../models/llm/llm_provider_model.dart';
import '../models/llm/image_generation_preferences.dart';
import '../models/llm/model_capability_override.dart';
import '../models/llm/model_features.dart';
import '../models/llm/model_capability_source_kind.dart';
import '../models/llm/builtin_model_catalog.dart';
import '../models/llm/resolved_model_capability.dart';
import '../services/models_dev_catalog.dart';
import '../repositories/app_settings_repository.dart';
import '../services/llm_model_discovery_service.dart';
import '../services/llm_model_test_service.dart';
import '../theme/app_spacing.dart';
import '../theme/app_control_style.dart';
import '../theme/app_theme_context.dart';
import '../widgets/settings/model_catalog.dart';
import '../widgets/confirm_dialog.dart';
import '../widgets/shared/model_search_field.dart';
import '../widgets/shared/app_async_button.dart';
import '../widgets/shared/app_status_indicator.dart';
import '../widgets/shared/app_compact_switch.dart';
import '../widgets/shared/app_fields.dart';
import '../widgets/shared/app_bottom_sheet.dart';
import '../widgets/shared/app_choice_tile.dart';
import '../widgets/shared/app_page_scaffold.dart';
import '../widgets/shared/app_section_group.dart';
import '../widgets/shared/app_settings_row.dart';

class ProviderFormPage extends StatefulWidget {
  final LlmProviderConfig? initialProvider;
  final AppSettingsRepository repository;
  final LlmModelDiscoveryService discoveryService;
  final LlmModelTestService testService;

  /// Opens a single picture model and retains the provider's other models.
  final bool imageModelOnly;

  /// Saved model to edit. Null creates a picture model in the same provider.
  final String? initialImageModelId;

  ProviderFormPage({
    super.key,
    this.initialProvider,
    required this.repository,
    required this.discoveryService,
    LlmModelTestService? testService,
    this.imageModelOnly = false,
    this.initialImageModelId,
  }) : testService = testService ?? LlmModelTestService();

  @override
  State<ProviderFormPage> createState() => _ProviderFormPageState();
}

enum _FormAction {
  save,
  discover,
  refresh,
  measure,
  testImage,
  useModel,
  useImageModel
}

class _ProviderFormPageState extends State<ProviderFormPage> {
  final _formKey = GlobalKey<FormState>();
  final ApiProtocolResolver _protocolResolver = const ApiProtocolResolver();
  late final TextEditingController _nameController;
  late final TextEditingController _baseUrlController;
  late final TextEditingController _apiKeyController;
  late final FocusNode _apiKeyFocusNode;
  late List<_EditableModelRow> _models;
  late ApiStyle _selectedApiStyle;
  late String _apiKeyValue;
  String? _selectedSideModelId;

  _EditableModelRow? _editing;
  String _modelQuery = '';
  Key _catalogSearchKey = UniqueKey();
  final _editorKey = GlobalKey();
  _FormAction? _action;
  late String _metadataEndpoint;
  LlmProviderConfig? _imageBaseline;
  String? _savedImageModelId;
  String? _selectedPreset;
  bool get _busy => _action != null;

  // The editor can disappear while the user filters or collapses the catalog.
  Widget? get _refreshStatus => _action == _FormAction.refresh
      ? const AppStatusIndicator(phase: AppStatusPhase.running, label: '正在刷新资料')
      : null;

  bool get _isEdit => widget.initialProvider != null || _imageBaseline != null;

  @override
  void initState() {
    super.initState();
    widget.repository.modelsDevCatalog.addListener(_refreshReferences);
    final provider = widget.initialProvider;
    _nameController = TextEditingController(text: provider?.name ?? '');
    _baseUrlController = TextEditingController(text: provider?.baseUrl ?? '');
    _apiKeyValue = provider?.apiKey ?? '';
    _apiKeyController =
        TextEditingController(text: _maskedApiKey(_apiKeyValue));
    _apiKeyFocusNode = FocusNode()..addListener(_handleApiKeyFocusChange);
    _selectedApiStyle = provider?.apiStyle ??
        _resolvedApiStyleForInput(provider?.baseUrl ?? '');
    _metadataEndpoint = _normalizedBaseUrlForSelectedStyle();
    _selectedSideModelId = provider?.sideModelId;
    _baseUrlController.addListener(_syncApiStyleFromBaseUrlInput);
    _models = provider?.models.map(_EditableModelRow.fromModel).toList() ?? [];
    if (widget.imageModelOnly) {
      final id = widget.initialImageModelId;
      _imageBaseline = provider;
      _savedImageModelId = id;
      if (id == null) {
        final row = _EditableModelRow.emptySynced(enableImageGeneration: true);
        _models.add(row);
        _editing = row;
      } else {
        _editing = _models.where((row) => row.model.id == id).firstOrNull;
      }
    } else if (_models.length == 1) {
      _editing = _models.single;
    }
  }

  @override
  void dispose() {
    widget.repository.modelsDevCatalog.removeListener(_refreshReferences);
    _nameController.dispose();
    _baseUrlController.dispose();
    _apiKeyController.dispose();
    _apiKeyFocusNode.dispose();
    for (final row in _models) {
      row.dispose();
    }
    super.dispose();
  }

  void _refreshReferences() {
    if (mounted) setState(() {});
  }

  Future<void> _selectProviderPreset() async {
    final spacing = Theme.of(context).extension<AppSpacing>()!;
    final selected = await showAppBottomSheet<ModelsDevProviderPreset>(
      context: context,
      title: '常用供应商',
      mode: AppBottomSheetMode.adaptive,
      bodyPadding: EdgeInsets.fromLTRB(spacing.lg, 0, spacing.lg, spacing.md),
      body: ListView(
        shrinkWrap: true,
        children: [
          for (final preset in ModelsDevCatalog.presets)
            AppChoiceTile(
              compact: true,
              title: preset.name,
              detail: Uri.parse(preset.baseUrl).host,
              selected: _selectedPreset == preset.id,
              onSelect: () => Navigator.of(context).pop(preset),
            ),
        ],
      ),
    );
    if (!mounted || selected == null) return;
    final previous = _normalizedBaseUrlForSelectedStyle();
    final next = _protocolResolver
        .buildRequestUri(selected.baseUrl, selected.style)
        .toString();
    final changingConnection = previous != next;
    final hasModelDraft = _models.any((row) =>
        row.idController.text.trim().isNotEmpty ||
        row.nameController.text.trim().isNotEmpty ||
        row.capabilityOverride != null ||
        row.imagePreferences != null);
    if (changingConnection && hasModelDraft) {
      var confirmed = false;
      await showDialog<void>(
        context: context,
        builder: (_) => ConfirmDialog(
          title: '切换供应商',
          content: '切换到 ${selected.name} 将清除这页尚未保存的模型和参数。',
          confirmText: '切换',
          onConfirm: () => confirmed = true,
        ),
      );
      if (!mounted || !confirmed) return;
    }
    final hadKey = _currentApiKeyValue().isNotEmpty;
    if (changingConnection) {
      _apiKeyValue = '';
      _apiKeyController.clear();
      if (hadKey) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('连接已更换，请填写该供应商的 API Key')));
      }
    }
    setState(() {
      if (changingConnection && (!widget.imageModelOnly || hasModelDraft)) {
        final previousRows = _models;
        _models = [];
        _selectedSideModelId = null;
        if (widget.imageModelOnly) {
          _models
              .add(_EditableModelRow.emptySynced(enableImageGeneration: true));
        }
        _editing = _models.firstOrNull;
        _catalogSearchKey = UniqueKey();
        _modelQuery = '';
        WidgetsBinding.instance.addPostFrameCallback((_) {
          for (final row in previousRows) {
            row.dispose();
          }
        });
      }
      _selectedPreset = selected.id;
      _nameController.text = selected.name;
      _selectedApiStyle = selected.style;
      _baseUrlController.text = next;
    });
    _apiKeyFocusNode.requestFocus();
  }

  String _maskedApiKey(String rawValue) {
    final value = rawValue.trim();
    if (value.isEmpty) return '';
    if (value.length <= 8) return '••••••••';
    return '${value.substring(0, 4)}*****${value.substring(value.length - 4)}';
  }

  void _handleApiKeyFocusChange() {
    if (_apiKeyFocusNode.hasFocus) {
      final rawValue = _apiKeyValue.trim();
      _apiKeyController.value = _apiKeyController.value.copyWith(
        text: rawValue,
        selection: TextSelection.collapsed(offset: rawValue.length),
        composing: TextRange.empty,
      );
      return;
    }
    _apiKeyValue = _apiKeyController.text.trim();
    final maskedValue = _maskedApiKey(_apiKeyValue);
    _apiKeyController.value = _apiKeyController.value.copyWith(
      text: maskedValue,
      selection: TextSelection.collapsed(offset: maskedValue.length),
      composing: TextRange.empty,
    );
  }

  String _currentApiKeyValue() {
    return _apiKeyFocusNode.hasFocus
        ? _apiKeyController.text.trim()
        : _apiKeyValue.trim();
  }

  ApiStyle _resolvedApiStyleForInput(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) {
      return ApiStyle.responses;
    }
    final explicit = _tryDetectExplicitStyle(trimmed);
    if (explicit != null) {
      return explicit;
    }
    return _protocolResolver.resolveStyle(trimmed);
  }

  ApiStyle? _tryDetectExplicitStyle(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) {
      return null;
    }
    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasScheme || !uri.hasAuthority) {
      return null;
    }
    return _protocolResolver.detectExplicitStyle(trimmed);
  }

  void _syncApiStyleFromBaseUrlInput() {
    final rawUrl = _baseUrlController.text.trim();
    final style = _tryDetectExplicitStyle(rawUrl) ?? _selectedApiStyle;
    final endpoint = _normalizedBaseUrlFor(style) ?? rawUrl;
    final endpointChanged = endpoint != _metadataEndpoint;
    if (!mounted || (!endpointChanged && style == _selectedApiStyle)) return;
    setState(() {
      _selectedApiStyle = style;
      if (endpointChanged) {
        _metadataEndpoint = endpoint;
        for (final row in _models) {
          row.clearDiscoveredMetadata();
        }
      }
      if (_selectedPreset != null &&
          widget.repository.modelsDevCatalog.presetFor(endpoint, style)?.id !=
              _selectedPreset) {
        _selectedPreset = null;
      }
    });
  }

  String _normalizedBaseUrlForSelectedStyle() {
    final input = _baseUrlController.text.trim();
    final uri = Uri.tryParse(input);
    if (uri == null || !uri.hasScheme || !uri.hasAuthority) {
      return input;
    }
    return _protocolResolver
        .buildRequestUri(input, _selectedApiStyle)
        .toString();
  }

  Future<void> _selectApiStyle() async {
    final spacing = Theme.of(context).extension<AppSpacing>()!;
    final selected = await showAppBottomSheet<ApiStyle>(
      context: context,
      mode: AppBottomSheetMode.adaptive,
      title: '选择 API Style',
      subtitle: '切换后会自动更新 Base URL 的接口路径。',
      bodyPadding: EdgeInsets.fromLTRB(
        spacing.lg,
        spacing.sm,
        spacing.lg,
        spacing.lg,
      ),
      body: _ApiStyleSelectionSheet(
        selectedStyle: _selectedApiStyle,
      ),
    );
    if (selected == null || selected == _selectedApiStyle) {
      return;
    }
    final normalizedUrl = _normalizedBaseUrlFor(selected);
    setState(() {
      _selectedApiStyle = selected;
      for (final row in _models) {
        row.clearDiscoveredMetadata();
      }
      if (normalizedUrl != null) {
        _baseUrlController.value = _baseUrlController.value.copyWith(
          text: normalizedUrl,
          selection: TextSelection.collapsed(offset: normalizedUrl.length),
          composing: TextRange.empty,
        );
      }
    });
  }

  Future<void> _selectSideModel() async {
    final spacing = Theme.of(context).extension<AppSpacing>()!;
    final models = _chatModels(_buildProvider()).toList(growable: false);
    final selected = await showAppBottomSheet<String>(
      context: context,
      mode: AppBottomSheetMode.adaptive,
      title: '选择 Side Model',
      bodyPadding: EdgeInsets.fromLTRB(
        spacing.lg,
        spacing.sm,
        spacing.lg,
        spacing.lg,
      ),
      body: _SideModelSelectionSheet(
        models: models,
        selectedModelId: _resolveValidSideModelId(models),
      ),
    );
    if (selected == null) {
      return;
    }
    setState(() {
      final trimmed = selected.trim();
      _selectedSideModelId = trimmed.isEmpty ? null : trimmed;
    });
  }

  String? _normalizedBaseUrlFor(ApiStyle style) {
    final input = _baseUrlController.text.trim();
    final uri = Uri.tryParse(input);
    if (uri == null || !uri.hasScheme || !uri.hasAuthority) {
      return null;
    }
    return _protocolResolver.buildRequestUri(input, style).toString();
  }

  String? _validateBaseUrl(String? value) {
    final input = value?.trim() ?? '';
    final uri = Uri.tryParse(input);
    if (input.isEmpty) {
      return '请输入 Base URL';
    }
    if (uri == null || !uri.hasScheme || !uri.hasAuthority) {
      return '请输入有效的 URL';
    }
    return null;
  }

  LlmProviderConfig _buildProvider() {
    final models = _models
        .map((row) => widget.repository.modelsDevCatalog.annotate(
            _normalizedBaseUrlForSelectedStyle(), _selectedApiStyle, row.model))
        .where((item) => item.id.isNotEmpty)
        .toList(growable: false);

    return LlmProviderConfig(
      id: widget.initialProvider?.id ??
          _imageBaseline?.id ??
          DateTime.now().millisecondsSinceEpoch.toString(),
      name: _nameController.text.trim(),
      apiKey: _currentApiKeyValue(),
      baseUrl: _normalizedBaseUrlForSelectedStyle(),
      apiStyle: _selectedApiStyle,
      models: models,
      sideModelId: _resolveValidSideModelId(models),
    );
  }

  String? _resolveValidSideModelId(List<LlmProviderModel> models) {
    final candidate = _selectedSideModelId?.trim();
    if (candidate == null || candidate.isEmpty) {
      return null;
    }
    for (final model in models) {
      if (model.id == candidate) {
        return candidate;
      }
    }
    return null;
  }

  Iterable<LlmProviderModel> _chatModels(LlmProviderConfig provider) => provider
      .models
      .where((model) => widget.repository.canUseModelForChat(provider, model));

  void _showModels(List<LlmProviderModel> models) {
    _modelQuery = '';
    _catalogSearchKey = UniqueKey();
    for (final model in models) {
      final row = _EditableModelRow.fromModel(model);
      if (BuiltinModelCatalog.lookup(model.id)?.features.image?.generation ==
          true) {
        row.supportsImageGeneration = true;
      }
      _models.add(row);
    }
    _editing = _models.length == 1 ? _models.single : null;
  }

  void _revealEditor() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final editor = _editorKey.currentContext;
      if (!mounted || editor == null) return;
      Scrollable.ensureVisible(editor,
          alignment: .25,
          duration:
              context.motionDuration(context.appThemeSpec.core.motion.quick));
    });
  }

  // Collapsed fields are not part of Form.validate. Never silently drop a draft.
  bool _validate() {
    final visibleFieldsValid = _formKey.currentState!.validate();
    if (widget.imageModelOnly) {
      final row = _editing;
      if (!visibleFieldsValid || row == null) return false;
      final duplicate = _savedImageModelId == null &&
          _models.any((item) => item != row && item.model.id == row.model.id);
      if (duplicate || !row.hasCompatibleImagePreferences) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content:
              Text(duplicate ? '这个模型已存在，可以在供应商目录中开启生图。' : '透明背景需要 PNG 或 WebP。'),
        ));
        return false;
      }
      return true;
    }
    for (final row in _models) {
      final missingId = row.idController.text.trim().isEmpty;
      final invalidDetails =
          row.invalidLimitLabel != null || !row.hasCompatibleImagePreferences;
      if (missingId || invalidDetails) {
        setState(() {
          _editing = row;
          if (!matchesModel(row.model, _modelQuery)) {
            _modelQuery = '';
            _catalogSearchKey = UniqueKey();
          }
        });
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || _editing != row) return;
          if (missingId) {
            _formKey.currentState?.validate();
            _revealEditor();
            return;
          }
          row.capabilitiesController.expand();
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted || _editing != row) return;
            _formKey.currentState?.validate();
            final section = row.capabilitiesKey.currentContext;
            if (section != null) {
              Scrollable.ensureVisible(section,
                  alignment: .2,
                  duration: context
                      .motionDuration(context.appThemeSpec.core.motion.quick));
            }
          });
        });
        return false;
      }
    }
    return visibleFieldsValid;
  }

  Future<void> _save() async {
    if (_busy) return;
    if (!_validate()) {
      return;
    }

    final normalizedBaseUrl = _normalizedBaseUrlForSelectedStyle();
    if (normalizedBaseUrl != _baseUrlController.text.trim()) {
      _baseUrlController.value = _baseUrlController.value.copyWith(
        text: normalizedBaseUrl,
        selection: TextSelection.collapsed(offset: normalizedBaseUrl.length),
        composing: TextRange.empty,
      );
    }

    setState(() {
      _action = _FormAction.save;
    });

    var saved = false;
    try {
      var provider = _buildProvider();
      final shouldAutoDiscover = provider.models.isEmpty;
      if (shouldAutoDiscover) {
        final models = await widget.discoveryService.discoverModels(
          provider: provider,
        );
        if (models.isNotEmpty) {
          if (!mounted) {
            return;
          }
          setState(() {
            _showModels(models);
          });
          provider = _buildProvider();
        }
      }
      provider = await _saveFormProvider(provider);
      saved = true;
      final chatModel = _chatModels(provider).firstOrNull;
      if (shouldAutoDiscover && chatModel != null) {
        await widget.testService.speedTestModel(
          provider: provider,
          model: chatModel,
        );
      }
      if (!mounted) {
        return;
      }
      Navigator.of(context).pop(provider);
    } catch (_) {
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text(saved ? '已保存，测速失败，请检查网络、地址和密钥' : '保存失败，请检查连接配置后重试')),
      );
    } finally {
      if (mounted) {
        setState(() {
          _action = null;
        });
      }
    }
  }

  Future<LlmProviderConfig> _saveFormProvider(
      LlmProviderConfig provider) async {
    final baseline = _imageBaseline;
    if (baseline == null) {
      await widget.repository.saveProvider(provider);
      if (widget.imageModelOnly) {
        _imageBaseline = provider;
        _savedImageModelId = _editing?.model.id;
      }
      return provider;
    }
    final model = _editing!.model;
    final saved = await widget.repository.saveProviderModel(
      baseline: baseline,
      model: model,
      adding: _savedImageModelId == null,
    );
    _imageBaseline = saved;
    _savedImageModelId = model.id;
    return saved;
  }

  Future<void> _discoverModels() async {
    if (_busy) return;
    if (!_validate()) {
      return;
    }

    setState(() {
      _action = _FormAction.discover;
    });

    final List<LlmProviderModel> models;
    try {
      models = await widget.discoveryService.discoverModels(
        provider: _buildProvider(),
      );
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('模型探测失败，请检查地址和密钥，或手动新增模型')),
        );
      }
      return;
    } finally {
      if (mounted) setState(() => _action = null);
    }
    if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
    final byId = <String, LlmProviderModel>{};
    for (final model in models) {
      if (model.id.trim().isNotEmpty) byId.putIfAbsent(model.id, () => model);
    }
    if (byId.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('未探测到可用模型，可手动新增模型')),
      );
      return;
    }
    final additions = await showAppBottomSheet<List<LlmProviderModel>>(
      context: context,
      mode: byId.length >= modelSearchThreshold
          ? AppBottomSheetMode.fixed80
          : AppBottomSheetMode.adaptive,
      title: '探测结果 · ${byId.length}',
      body: ModelDiscoverySheet(
        models: byId.values.toList(growable: false),
        existingIds: {for (final row in _models) row.idController.text.trim()},
      ),
    );
    if (!mounted || additions == null || additions.isEmpty) return;
    setState(() => _showModels(additions));
  }

  Future<void> _applyModel(_EditableModelRow row,
      {required bool forImageGeneration}) async {
    if (_busy || !_validate()) return;
    if (!forImageGeneration &&
        !widget.repository.canUseModelForChat(_buildProvider(), row.model)) {
      return;
    }
    final modelId = row.idController.text.trim();
    final previous = row.supportsImageGeneration;
    setState(() {
      _action =
          forImageGeneration ? _FormAction.useImageModel : _FormAction.useModel;
      if (forImageGeneration) row.supportsImageGeneration = true;
    });
    var saved = false;
    try {
      final provider = _buildProvider();
      final repository = widget.repository;
      await _saveFormProvider(provider);
      saved = true;
      if (forImageGeneration) {
        await repository.saveImageGenerationSelection(
            providerId: provider.id, modelId: modelId);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('已设为全局生图模型')),
          );
        }
      } else {
        await repository.selectProviderAndModel(
            providerId: provider.id, modelId: modelId);
        if (mounted && ModalRoute.isCurrentOf(context) == true) {
          Navigator.of(context).pop(provider);
        }
      }
    } catch (_) {
      if (!mounted) return;
      if (!saved) row.supportsImageGeneration = previous;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(saved ? '已保存，模型切换失败，请重试' : '未能保存模型，请重试')),
      );
    } finally {
      if (mounted) setState(() => _action = null);
    }
  }

  Future<void> _speedTest() async {
    if (_busy) return;
    if (!_validate()) {
      return;
    }
    final provider = _buildProvider();
    final model = _chatModels(provider).firstOrNull;
    if (model == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('请先添加可用于对话的模型')),
      );
      return;
    }

    setState(() {
      _action = _FormAction.measure;
    });

    try {
      final result = await widget.testService.speedTestModel(
        provider: provider,
        model: model,
      );
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '测速完成，连接正常：首次响应 ${result.ping.latency.inMilliseconds}ms · 再次响应 ${result.pong.latency.inMilliseconds}ms',
          ),
        ),
      );
    } catch (_) {
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('测速失败，请检查网络、地址和密钥')),
      );
    } finally {
      if (mounted) {
        setState(() {
          _action = null;
        });
      }
    }
  }

  void _addModelRow() {
    if (_busy) return;
    setState(() {
      _modelQuery = '';
      _catalogSearchKey = UniqueKey();
      final row = _EditableModelRow.emptySynced();
      _models.add(row);
      _editing = row;
    });
    _revealEditor();
  }

  void _removeModelRow(int index) {
    final row = _models[index];
    setState(() {
      _models.removeAt(index);
      if (_editing == row) _editing = null;
      if (_models.length < modelSearchThreshold) _modelQuery = '';
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      row.dispose();
    });
  }

  Future<void> _testImageGenerationModel(
    _EditableModelRow row,
  ) async {
    if (_busy) {
      return;
    }
    if (!_validate()) {
      return;
    }
    final modelId = row.idController.text.trim();
    if (modelId.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('请先填写模型 ID')),
      );
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('确认测试生图'),
        content: const Text('生图测试会调用真实生图接口，可能较慢且产生费用。确认继续测试？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('确认测试'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted || _busy || !_models.contains(row)) {
      return;
    }

    setState(() {
      _action = _FormAction.testImage;
    });

    try {
      final result = await widget.testService.testImageGenerationModel(
        provider: _buildProvider(),
        model: LlmProviderModel(
          id: modelId,
          name: row.nameController.text.trim(),
          supportsImageGeneration: row.supportsImageGeneration,
        ),
      );
      if (!mounted) {
        return;
      }
      setState(() {
        row.supportsImageGeneration = true;
      });
      final provider = _buildProvider();
      await _saveFormProvider(provider);
      final additionalConfig = await widget.repository.getAdditionalConfig();
      final hasExplicitImageGenerationDefault =
          (additionalConfig['image_generation.default_provider_id'] as String?)
                      ?.trim()
                      .isNotEmpty ==
                  true &&
              (additionalConfig['image_generation.default_model_id'] as String?)
                      ?.trim()
                      .isNotEmpty ==
                  true;
      if (!hasExplicitImageGenerationDefault) {
        await widget.repository.saveImageGenerationSelection(
          providerId: provider.id,
          modelId: modelId,
        );
      }
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            hasExplicitImageGenerationDefault
                ? '生图测试完成：${result.latency.inMilliseconds}ms，已开启生图'
                : '生图测试完成：${result.latency.inMilliseconds}ms，已开启生图并设为全局生图模型',
          ),
        ),
      );
    } catch (_) {
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('生图测试失败，请检查模型能力和连接配置')),
      );
    } finally {
      if (mounted) {
        setState(() {
          _action = null;
        });
      }
    }
  }

  Future<void> _refreshCapabilities(_EditableModelRow row) async {
    if (_busy || !_validate()) return;
    setState(() => _action = _FormAction.refresh);
    try {
      final models = await widget.discoveryService.discoverModels(
        provider: _buildProvider(),
      );
      final matching =
          models.where((model) => model.id == row.idController.text.trim());
      if (matching.isEmpty) throw StateError('model_not_found');
      if (!mounted) return;
      setState(
          () => row.discoveredMetadata = matching.first.discoveredMetadata);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('模型资料已刷新，请保存配置')),
      );
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('刷新失败，请检查模型列表和连接配置')),
        );
      }
    } finally {
      if (mounted) setState(() => _action = null);
    }
  }

  Iterable<Widget> _catalogEntries(LlmProviderConfig provider) sync* {
    var found = false;
    for (final entry in _models.asMap().entries) {
      final index = entry.key;
      final row = entry.value;
      final model = row.model;
      if (model.id.isNotEmpty && !matchesModel(model, _modelQuery)) continue;
      found = true;
      final open = row == _editing;
      if (model.id.isNotEmpty && (_models.length > 1 || !open)) {
        yield ModelCatalogRow(
          key: ObjectKey(row),
          model: model,
          expanded: open,
          onTap: _busy
              ? null
              : () {
                  FocusScope.of(context).unfocus();
                  setState(() => _editing = open ? null : row);
                  if (!open) _revealEditor();
                },
        );
      }
      if (open) {
        yield _modelEditor(provider, index, row);
      }
    }
    if (!found) {
      yield Padding(
        padding: EdgeInsets.all(context.appThemeSpec.core.spacing.md),
        child: Center(child: Text('没有匹配的模型', style: context.captionStyle)),
      );
    }
  }

  Widget _modelEditor(
          LlmProviderConfig provider, int index, _EditableModelRow row) =>
      _ModelEditorSection(
        key: _editorKey,
        index: index,
        row: row,
        profile: widget.repository.resolveModelProfile(provider, row.model),
        imageOnly: widget.imageModelOnly,
        canEditId: !widget.imageModelOnly || _savedImageModelId == null,
        onUseModelNow: !widget.imageModelOnly &&
                widget.repository.canUseModelForChat(provider, row.model)
            ? () => _applyModel(row, forImageGeneration: false)
            : null,
        onDelete: widget.imageModelOnly ? null : () => _removeModelRow(index),
        onSetAsGlobalImageGenerationModel: () =>
            _applyModel(row, forImageGeneration: true),
        onImageGenerationChanged: (value) =>
            setState(() => row.supportsImageGeneration = value),
        onTestImageGeneration: () => _testImageGenerationModel(row),
        action: _action,
        onSettingsChanged: () => setState(() {}),
        onRefreshCapabilities: () => _refreshCapabilities(row),
      );

  Widget _imageModelForm(LlmProviderConfig provider, AppSpacing spacing) {
    final row = _editing;
    return AppPageScaffold(
      title: _savedImageModelId == null ? '添加生图模型' : '编辑生图模型',
      headerStyle: AppPageHeaderStyle.editor,
      bodyPadding: EdgeInsets.zero,
      body: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          spacing.lg,
          AppPageScaffold.contentStartPadding(context,
              headerStyle: AppPageHeaderStyle.editor),
          spacing.lg,
          spacing.lg + MediaQuery.paddingOf(context).bottom,
        ),
        child: Form(
          key: _formKey,
          child: AppSectionGroup(
            title: provider.name,
            child: row == null
                ? const Text('模型已从供应商目录移除。')
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _modelEditor(provider, _models.indexOf(row), row),
                      SizedBox(height: spacing.sm),
                      AppAsyncButton(
                        label: '保存',
                        busyLabel: '正在保存',
                        busy: _action == _FormAction.save,
                        onPressed: _busy ? null : _save,
                      ),
                    ],
                  ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final spacing = Theme.of(context).extension<AppSpacing>()!;
    final hasModels = _models.isNotEmpty;
    final provider = _buildProvider();
    if (widget.imageModelOnly && _isEdit) {
      return _imageModelForm(provider, spacing);
    }
    final sideModel = _chatModels(provider)
        .where((model) => model.id == provider.sideModelId)
        .firstOrNull;

    return AppPageScaffold(
      title: widget.imageModelOnly
          ? '新增生图供应商'
          : (_isEdit ? '编辑 Provider' : '新增 Provider'),
      headerStatus: _refreshStatus,
      headerStyle: AppPageHeaderStyle.editor,
      bodyPadding: EdgeInsets.zero,
      body: Form(
        key: _formKey,
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
            spacing.lg,
            AppPageScaffold.contentStartPadding(
              context,
              headerStyle: AppPageHeaderStyle.editor,
            ),
            spacing.lg,
            spacing.lg + MediaQuery.paddingOf(context).bottom,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AppSectionGroup(
                title: '连接与鉴权',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (!_isEdit) ...[
                      AppSelectField(
                        key: const ValueKey('provider-form-preset'),
                        label: '常用供应商',
                        placeholder: '选择供应商或手动填写',
                        valueText: ModelsDevCatalog.presets
                            .where((item) => item.id == _selectedPreset)
                            .firstOrNull
                            ?.name,
                        enabled: !_busy,
                        onTap: _selectProviderPreset,
                      ),
                      SizedBox(height: spacing.md),
                    ],
                    AppTextInputField(
                      key: const ValueKey('provider-form-name-field'),
                      inputKey: const ValueKey('provider-form-name-input'),
                      label: 'Provider 名称',
                      controller: _nameController,
                      hintText: '用于展示（例如：OpenAI）',
                      validator: (value) => (value?.trim().isEmpty ?? true)
                          ? '请输入 Provider 名称'
                          : null,
                      onChanged: (_) => setState(() {}),
                    ),
                    SizedBox(height: spacing.md),
                    AppTextInputField(
                      key: const ValueKey('provider-form-base-url-field'),
                      inputKey: const ValueKey('provider-form-base-url-input'),
                      label: 'Base URL',
                      controller: _baseUrlController,
                      hintText: 'https://api.example.com/v1',
                      validator: _validateBaseUrl,
                      keyboardType: TextInputType.url,
                    ),
                    SizedBox(height: spacing.sm),
                    AppSelectField(
                      key: const ValueKey('provider-form-api-style-select'),
                      label: 'API Style',
                      placeholder: '请选择 API Style',
                      valueText: _selectedApiStyle.displayTitle,
                      enabled: !_busy,
                      onTap: _selectApiStyle,
                    ),
                    SizedBox(height: spacing.md),
                    AppTextInputField(
                      key: const ValueKey('provider-form-api-key-field'),
                      inputKey: const ValueKey('provider-form-api-key-input'),
                      label: 'API Key',
                      controller: _apiKeyController,
                      focusNode: _apiKeyFocusNode,
                      hintText: 'sk-...',
                    ),
                    SizedBox(height: spacing.lg),
                    Row(
                      children: [
                        Expanded(
                          child: AppAsyncButton(
                            label: '保存',
                            busyLabel: '正在保存',
                            busy: _action == _FormAction.save,
                            onPressed: _busy ? null : _save,
                          ),
                        ),
                        if (!widget.imageModelOnly) ...[
                          SizedBox(width: spacing.sm),
                          Expanded(
                            child: AppAsyncButton(
                              variant: AppAsyncButtonVariant.outlined,
                              label: '测速',
                              busyLabel: '正在测速',
                              busy: _action == _FormAction.measure,
                              onPressed: _busy ? null : _speedTest,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
              SizedBox(height: spacing.lg),
              AppSectionGroup(
                title: '模型目录',
                summary: widget.imageModelOnly
                    ? null
                    : hasModels
                        ? '测速使用第一个可用于对话的模型。'
                        : '可自动探测模型，也可以手动添加。',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (!widget.imageModelOnly)
                      Wrap(
                        spacing: spacing.xs,
                        runSpacing: spacing.xs,
                        children: [
                          AppAsyncButton(
                            variant: AppAsyncButtonVariant.outlined,
                            label: '探测模型',
                            busyLabel: '正在探测模型',
                            busy: _action == _FormAction.discover,
                            onPressed: _busy ? null : _discoverModels,
                          ),
                          TextButton(
                            onPressed: _busy ? null : _addModelRow,
                            child: const Text('手动新增模型'),
                          ),
                        ],
                      ),
                    if (hasModels) ...[
                      SizedBox(height: spacing.sm),
                      if (_models.length >= modelSearchThreshold)
                        ModelSearchField(
                            key: _catalogSearchKey,
                            onChanged: (value) =>
                                setState(() => _modelQuery = value)),
                      ..._catalogEntries(provider),
                    ],
                  ],
                ),
              ),
              if (hasModels && !widget.imageModelOnly) ...[
                SizedBox(height: spacing.lg),
                AppSectionGroup(
                  title: '高级运行时',
                  summary: '辅助模型默认跟随主模型。',
                  child: AppSelectField(
                    key: const ValueKey('provider-form-side-model-select'),
                    label: '辅助模型（Side Model）',
                    placeholder: '与主模型一致',
                    valueText: sideModel?.displayName,
                    enabled: !_busy,
                    onTap: _selectSideModel,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Displays resolved capabilities and edits only the user's overrides.
class _ModelCapabilitiesEditor extends StatelessWidget {
  const _ModelCapabilitiesEditor({
    required this.row,
    required this.profile,
    required this.busy,
    required this.onChanged,
    required this.onRefresh,
    this.imageOnly = false,
  });

  final _EditableModelRow row;
  final ResolvedModelCapability profile;
  final bool busy;
  final VoidCallback onChanged;
  final VoidCallback onRefresh;
  final bool imageOnly;

  Future<void> _choose(
    BuildContext context, {
    required String title,
    String? subtitle,
    required List<String> values,
    required String? selected,
    required ValueChanged<String?> onSelect,
    String? Function(String)? unavailableReason,
  }) async {
    AppChoiceTile option(String item) {
      final reason = unavailableReason?.call(item);
      return AppChoiceTile(
        compact: true,
        title: item,
        selected: item == selected,
        detail: reason,
        onSelect: reason == null ? () => Navigator.of(context).pop(item) : null,
      );
    }

    final value = await showAppBottomSheet<String>(
      context: context,
      title: title,
      subtitle: subtitle,
      mode: AppBottomSheetMode.adaptive,
      bodyPadding: EdgeInsets.fromLTRB(
        context.appThemeSpec.core.spacing.lg,
        0,
        context.appThemeSpec.core.spacing.lg,
        context.appThemeSpec.core.spacing.md,
      ),
      body: ListView(
        shrinkWrap: true,
        children: [
          AppChoiceTile(
            compact: true,
            title: '自动',
            selected: selected == null,
            onSelect: () => Navigator.of(context).pop(''),
          ),
          for (final item in values) option(item),
        ],
      ),
    );
    if (value == null || !context.mounted) return;
    onSelect(value.isEmpty ? null : value);
    onChanged();
  }

  Future<void> _editReasoningLevels(BuildContext context) async {
    final local =
        row.capabilityOverride?.features?.toJson() ?? <String, dynamic>{};
    final selected = <String>{
      ...?row.capabilityOverride?.features?.reasoningLevels,
    };
    final result =
        await showAppBottomSheet<({bool automatic, List<String> levels})>(
      context: context,
      title: '推理档位覆盖',
      mode: AppBottomSheetMode.adaptive,
      bodyPadding: EdgeInsets.fromLTRB(
        context.appThemeSpec.core.spacing.lg,
        0,
        context.appThemeSpec.core.spacing.lg,
        context.appThemeSpec.core.spacing.md,
      ),
      body: StatefulBuilder(
        builder: (context, setSheetState) => ListView(
          shrinkWrap: true,
          children: [
            for (final level in const [
              'none',
              'minimal',
              'low',
              'medium',
              'high',
              'xhigh',
              'max'
            ])
              AppChoiceTile(
                compact: true,
                multiSelect: true,
                title: level,
                selected: selected.contains(level),
                onSelect: () => setSheetState(() {
                  if (!selected.contains(level)) {
                    selected.add(level);
                  } else {
                    selected.remove(level);
                  }
                }),
              ),
            TextButton(
              onPressed: () => Navigator.of(context)
                  .pop((automatic: true, levels: <String>[])),
              child: const Text('使用资料'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context)
                  .pop((automatic: false, levels: selected.toList())),
              child: const Text('应用档位'),
            ),
          ],
        ),
      ),
    );
    if (result == null) return;
    if (result.automatic) {
      local.remove('reasoningLevels');
    } else {
      local['reasoningLevels'] = result.levels;
    }
    if (!result.automatic && !result.levels.contains(row.reasoningEffort)) {
      row.reasoningEffort = null;
    }
    row.updateFeatures(ModelFeatures.fromJson(local));
    onChanged();
  }

  @override
  Widget build(BuildContext context) {
    final resolved = profile;
    final features = resolved.features;
    final levels = features.availableReasoningLevels;
    final source = resolved.fieldSources['contextWindowTotal'];
    String sourceLabel(ModelCapabilitySourceKind? kind) => switch (kind) {
          ModelCapabilitySourceKind.localOverride => '手动设置',
          ModelCapabilitySourceKind.providerMetadata => '供应商接口',
          ModelCapabilitySourceKind.builtinCatalog => '内置资料',
          ModelCapabilitySourceKind.catalog => '第三方目录',
          ModelCapabilitySourceKind.modelsDev => 'models.dev',
          ModelCapabilitySourceKind.builtInFallback => '保守预算',
          null => '未知',
        };
    final input = features.inputModalities;
    String modalityLabel(String value) =>
        const {
          'text': '文本',
          'image': '图片',
          'audio': '音频',
          'video': '视频',
        }[value] ??
        value;
    final imageInput = input?.contains('image');
    final image = features.image;
    final prefs = row.imagePreferences ?? const ImageGenerationPreferences();
    final invalidLimit = row.invalidLimitLabel;
    final detailsError = invalidLimit != null
        ? '$invalidLimit · 请输入正整数'
        : !row.hasCompatibleImagePreferences
            ? '透明背景需要 PNG 或 WebP'
            : null;
    void imageSetting(String key, String? value) {
      row.imagePreferences = ImageGenerationPreferences(
        quality: key == 'quality' ? value : prefs.quality,
        size: key == 'size' ? value : prefs.size,
        format: key == 'format' ? value : prefs.format,
        background: key == 'background' ? value : prefs.background,
      );
    }

    Widget booleanOverride(String title, String key, bool? effective) {
      final local =
          row.capabilityOverride?.features?.toJson() ?? <String, dynamic>{};
      return AppSettingsRow(
        title: title,
        trailing: Text(
          effective == null ? '未知' : (effective ? '支持' : '不支持'),
          style: context.captionStyle,
        ),
        onTap: busy
            ? null
            : () => _choose(
                  context,
                  title: '$title覆盖',
                  values: const ['支持', '不支持'],
                  selected: local[key] == null
                      ? null
                      : (local[key] == true ? '支持' : '不支持'),
                  onSelect: (value) {
                    if (value == null) {
                      local.remove(key);
                    } else {
                      local[key] = value == '支持';
                    }
                    row.updateFeatures(ModelFeatures.fromJson(local));
                  },
                ),
      );
    }

    Widget choice(
            String title, String key, List<String> values, String? selected,
            {String? Function(String)? unavailableReason}) =>
        AppSettingsRow(
          title: title,
          trailing: Text(selected ?? '自动', style: context.captionStyle),
          onTap: busy || values.isEmpty
              ? null
              : () => _choose(
                    context,
                    title: title,
                    values: values,
                    selected: selected,
                    unavailableReason: unavailableReason,
                    onSelect: (value) => imageSetting(key, value),
                  ),
        );
    Widget limit(String label, TextEditingController controller) => Padding(
          padding:
              EdgeInsets.only(bottom: context.appThemeSpec.core.spacing.sm),
          child: TextFormField(
            controller: controller,
            enabled: !busy,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(labelText: label, hintText: '自动'),
            validator: _EditableModelRow.validateLimit,
            onChanged: (_) {
              row.updateLimits();
              onChanged();
            },
          ),
        );
    Widget sectionHeading(String title) => Padding(
          padding: EdgeInsets.only(
              top: context.appThemeSpec.core.spacing.md,
              bottom: context.appThemeSpec.core.spacing.xs),
          child: Align(
            alignment: Alignment.centerLeft,
            child:
                Text(title, style: context.uiType(14, weight: FontWeight.w600)),
          ),
        );
    final imageFields = <Widget>[
      if (image?.qualities == null || image?.sizes == null)
        Align(
          alignment: Alignment.centerLeft,
          child: Text('部分生图参数未知，请核对供应商支持的选项。', style: context.captionStyle),
        ),
      choice(
          '生图质量',
          'quality',
          image?.qualities ?? const ['auto', 'low', 'medium', 'high'],
          prefs.quality),
      choice(
          '生图尺寸',
          'size',
          [
            ...(image?.sizes ?? const ['1024x1024', '1536x1024', '1024x1536']),
          ],
          prefs.size),
      choice('输出格式', 'format', image?.formats ?? const ['png', 'jpeg', 'webp'],
          prefs.format,
          unavailableReason: (format) =>
              ImageGenerationPreferences.allowsFormatAndBackground(
                      format, prefs.background)
                  ? null
                  : '透明背景需要 PNG 或 WebP'),
      choice(
          '背景',
          'background',
          image?.backgrounds ?? const ['auto', 'opaque', 'transparent'],
          prefs.background,
          unavailableReason: (background) =>
              ImageGenerationPreferences.allowsFormatAndBackground(
                      prefs.format, background)
                  ? null
                  : 'JPEG 不支持透明背景'),
    ];
    if (imageOnly) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: imageFields,
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppSettingsRow(
          title: '推理强度',
          description: levels == null ? '模型默认 · 档位支持情况未知' : '模型默认',
          trailing: Text(
            levels?.isEmpty == true ? '不支持' : row.reasoningEffort ?? '自动',
            style: context.captionStyle,
          ),
          disclosureIcon: LucideIcons.chevronDown,
          onTap: busy || levels?.isEmpty == true
              ? null
              : () => _choose(
                    context,
                    title: '模型默认推理强度',
                    subtitle:
                        levels == null ? '供应商尚未声明支持的档位，请选择已确认支持的值。' : null,
                    values: levels ?? ModelFeatures.standardReasoningLevels,
                    selected: row.reasoningEffort,
                    onSelect: (value) => row.reasoningEffort = value,
                  ),
        ),
        ExpansionTile(
          key: row.capabilitiesKey,
          controller: row.capabilitiesController,
          tilePadding: EdgeInsets.symmetric(
              horizontal: context.appThemeSpec.core.spacing.lg),
          childrenPadding: EdgeInsets.fromLTRB(
            context.appThemeSpec.core.spacing.lg,
            0,
            context.appThemeSpec.core.spacing.lg,
            context.appThemeSpec.core.spacing.md,
          ),
          shape: const Border(),
          collapsedShape: const Border(),
          title: Text('模型能力与参数', style: context.uiType(14)),
          subtitle: Text(
            detailsError ??
                (resolved.contextWindowTotal == null
                    ? '上下文未知'
                    : '上下文 ${resolved.contextWindowTotal} tokens · ${sourceLabel(source)}'),
            style: detailsError == null
                ? context.captionStyle
                : context.captionStyle
                    .copyWith(color: context.appThemeSpec.semantic.state.error),
          ),
          children: [
            sectionHeading('模态与工具'),
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                '输入模态 · ${features.inputModalities?.map(modalityLabel).join('、') ?? '未知'}',
                style: context.captionStyle,
              ),
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                '输出模态 · ${features.outputModalities?.map(modalityLabel).join('、') ?? '未知'}',
                style: context.captionStyle,
              ),
            ),
            AppSettingsRow(
              title: '图片输入',
              trailing: Text(
                  imageInput == null
                      ? '未知'
                      : imageInput
                          ? '支持'
                          : '不支持',
                  style: context.captionStyle),
              onTap: busy
                  ? null
                  : () => _choose(
                        context,
                        title: '图片输入覆盖',
                        values: const ['支持', '不支持'],
                        selected:
                            row.capabilityOverride?.features?.inputModalities ==
                                    null
                                ? null
                                : imageInput == true
                                    ? '支持'
                                    : '不支持',
                        onSelect: (value) {
                          final json =
                              row.capabilityOverride?.features?.toJson() ??
                                  <String, dynamic>{};
                          if (value == null) {
                            json.remove('inputModalities');
                          } else {
                            final modalities = <String>{...?(input), 'text'}
                              ..remove('image');
                            if (value == '支持') modalities.add('image');
                            json['inputModalities'] = modalities.toList();
                          }
                          row.updateFeatures(ModelFeatures.fromJson(json));
                        },
                      ),
            ),
            booleanOverride('工具调用', 'tools', features.tools),
            booleanOverride(
                '结构化输出', 'structuredOutput', features.structuredOutput),
            booleanOverride('并行工具调用', 'parallelTools', features.parallelTools),
            AppSettingsRow(
              title: '推理档位覆盖',
              trailing: Text(
                row.capabilityOverride?.features?.reasoningLevels == null
                    ? '使用资料'
                    : (row.capabilityOverride!.features!.reasoningLevels!
                            .isEmpty
                        ? '无档位'
                        : row.capabilityOverride!.features!.reasoningLevels!
                            .join('、')),
                style: context.captionStyle,
              ),
              onTap: busy ? null : () => _editReasoningLevels(context),
            ),
            if (row.supportsImageGeneration ||
                image?.generation == true ||
                !row.hasCompatibleImagePreferences) ...[
              sectionHeading('生图参数'),
              ...imageFields,
            ],
            sectionHeading('资料来源'),
            for (final entry in const {
              'maxInputTokens': '输入上限',
              'maxOutputTokens': '输出上限',
              'tools': '工具调用',
              'structuredOutput': '结构化输出',
              'reasoningLevels': '推理强度',
            }.entries)
              if (resolved.fieldSources[entry.key] != null)
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                      '${entry.value} · ${sourceLabel(resolved.fieldSources[entry.key])}',
                      style: context.captionStyle),
                ),
            if (BuiltinModelCatalog.lookup(resolved.modelId) case final spec?)
              Align(
                alignment: Alignment.centerLeft,
                child: Text('内置资料核对日期 ${spec.checkedOn}',
                    style: context.captionStyle),
              ),
            TextButton(
              onPressed: busy ? null : onRefresh,
              child: const Text('刷新供应商资料'),
            ),
            sectionHeading('上下文上限覆盖'),
            for (final field in row.limitFields.entries)
              limit(field.key, field.value),
          ],
        ),
      ],
    );
  }
}

class _ModelEditorSection extends StatelessWidget {
  const _ModelEditorSection({
    super.key,
    required this.index,
    required this.row,
    required this.profile,
    required this.imageOnly,
    required this.canEditId,
    required this.onUseModelNow,
    required this.onDelete,
    required this.onSetAsGlobalImageGenerationModel,
    required this.onImageGenerationChanged,
    required this.onTestImageGeneration,
    required this.onSettingsChanged,
    required this.onRefreshCapabilities,
    required this.action,
  });

  final int index;
  final _EditableModelRow row;
  final ResolvedModelCapability profile;
  final bool imageOnly;
  final bool canEditId;
  final VoidCallback? onUseModelNow;
  final VoidCallback? onDelete;
  final VoidCallback onSetAsGlobalImageGenerationModel;
  final ValueChanged<bool> onImageGenerationChanged;
  final VoidCallback onTestImageGeneration;
  final VoidCallback onSettingsChanged;
  final VoidCallback onRefreshCapabilities;
  final _FormAction? action;
  bool get busy => action != null;

  @override
  Widget build(BuildContext context) {
    final spacing = Theme.of(context).extension<AppSpacing>()!;
    final colors = context.appThemeSpec;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (!imageOnly) ...[
          Divider(height: spacing.xl),
          OverflowBar(
            alignment: MainAxisAlignment.spaceBetween,
            spacing: spacing.xs,
            children: [
              Text('模型 ${index + 1}', style: context.sectionTitle),
              if (onUseModelNow != null)
                AppAsyncButton(
                  variant: AppAsyncButtonVariant.text,
                  label: '用于当前会话',
                  busyLabel: '正在切换',
                  busy: action == _FormAction.useModel,
                  onPressed: busy ? null : onUseModelNow,
                ),
            ],
          ),
          SizedBox(height: spacing.sm),
        ],
        TextFormField(
          enabled: !busy,
          controller: row.nameController,
          decoration: InputDecoration(
            labelText: imageOnly ? '模型名称' : '模型名称 ${index + 1}',
            hintText: imageOnly ? null : 'GPT-4o mini',
          ),
        ),
        SizedBox(height: spacing.sm),
        TextFormField(
          enabled: !busy,
          readOnly: !canEditId,
          controller: row.idController,
          onChanged: (_) => onSettingsChanged(),
          decoration: InputDecoration(
            labelText: '模型 ID',
            hintText: imageOnly ? 'gpt-image-2' : 'gpt-4o-mini',
          ),
          validator: (value) =>
              (value?.trim().isEmpty ?? true) ? '请输入模型 ID' : null,
        ),
        SizedBox(height: spacing.sm),
        _ModelCapabilitiesEditor(
          row: row,
          profile: profile,
          busy: busy,
          onChanged: onSettingsChanged,
          onRefresh: onRefreshCapabilities,
          imageOnly: imageOnly,
        ),
        AppSettingsRow.toggle(
          title: '支持生图',
          trailing: AppCompactSwitch(
            value: row.supportsImageGeneration,
            onChanged: busy ? null : onImageGenerationChanged,
          ),
        ),
        Align(
          alignment: Alignment.centerRight,
          child: Wrap(
            spacing: spacing.sm,
            alignment: WrapAlignment.end,
            children: [
              AppAsyncButton(
                variant: AppAsyncButtonVariant.text,
                label: '设为全局生图模型',
                busyLabel: '正在设置',
                busy: action == _FormAction.useImageModel,
                onPressed: busy ? null : onSetAsGlobalImageGenerationModel,
              ),
              AppAsyncButton(
                variant: AppAsyncButtonVariant.outlined,
                label: '测试生图',
                busyLabel: '测试中',
                busy: action == _FormAction.testImage,
                onPressed: busy ? null : onTestImageGeneration,
              ),
              if (onDelete != null)
                TextButton(
                  onPressed: busy ? null : onDelete,
                  style: TextButton.styleFrom(
                      foregroundColor: colors.semantic.state.error),
                  child: const Text('删除'),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

extension on ApiStyle {
  String get displayTitle {
    switch (this) {
      case ApiStyle.responses:
        return 'OpenAI Responses';
      case ApiStyle.chatCompletions:
        return 'OpenAI Chat Completions';
      case ApiStyle.anthropicMessages:
        return 'Anthropic Messages';
      case ApiStyle.geminiGenerateContent:
        return 'Gemini';
    }
  }

  String get protocolStyle {
    switch (this) {
      case ApiStyle.responses:
        return 'responses';
      case ApiStyle.chatCompletions:
        return 'chat_completions';
      case ApiStyle.anthropicMessages:
        return 'anthropic_messages';
      case ApiStyle.geminiGenerateContent:
        return 'gemini_generate_content';
    }
  }
}

class _ApiStyleSelectionSheet extends StatelessWidget {
  const _ApiStyleSelectionSheet({required this.selectedStyle});

  final ApiStyle selectedStyle;

  @override
  Widget build(BuildContext context) {
    final spacing = Theme.of(context).extension<AppSpacing>()!;
    const styles = <ApiStyle>[
      ApiStyle.responses,
      ApiStyle.chatCompletions,
      ApiStyle.anthropicMessages,
      ApiStyle.geminiGenerateContent,
    ];

    return ListView.separated(
      shrinkWrap: true,
      itemCount: styles.length,
      separatorBuilder: (_, __) => SizedBox(height: spacing.xs),
      itemBuilder: (context, index) {
        final style = styles[index];
        return AppChoiceTile(
          title: style.displayTitle,
          detail: style.protocolStyle,
          selected: style == selectedStyle,
          onSelect: () => Navigator.of(context).pop(style),
        );
      },
    );
  }
}

class _SideModelSelectionSheet extends StatefulWidget {
  const _SideModelSelectionSheet({
    required this.models,
    required this.selectedModelId,
  });

  final List<LlmProviderModel> models;
  final String? selectedModelId;

  @override
  State<_SideModelSelectionSheet> createState() =>
      _SideModelSelectionSheetState();
}

class _SideModelSelectionSheetState extends State<_SideModelSelectionSheet> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final search = widget.models.length >= modelSearchThreshold;
    final models =
        widget.models.where((item) => matchesModel(item, _query)).toList();
    final showDefault = _query.trim().isEmpty;
    final selectedId = widget.selectedModelId;
    return Column(mainAxisSize: MainAxisSize.min, children: [
      if (search)
        ModelSearchField(onChanged: (value) => setState(() => _query = value)),
      if (!showDefault && models.isEmpty)
        Padding(
            padding: EdgeInsets.all(context.appThemeSpec.core.spacing.lg),
            child: Text('没有匹配的模型', style: context.captionStyle)),
      Flexible(
          child: ListView.builder(
        key: ValueKey(_query),
        shrinkWrap: true,
        itemCount: models.length + (showDefault ? 1 : 0),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        itemBuilder: (context, index) {
          if (showDefault && index == 0) {
            return AppChoiceTile(
              title: '与主模型一致',
              compact: true,
              selected: selectedId == null || selectedId.isEmpty,
              onSelect: () => Navigator.of(context).pop(''),
            );
          }
          final model = models[index - (showDefault ? 1 : 0)];
          return AppChoiceTile(
            title: model.displayName,
            compact: true,
            detail: model.id == model.displayName ? null : model.id,
            selected: model.id == selectedId,
            onSelect: () => Navigator.of(context).pop(model.id),
          );
        },
      )),
    ]);
  }
}

class _EditableModelRow {
  final LlmProviderModel? _source;
  final capabilitiesKey = GlobalKey();
  final capabilitiesController = ExpansibleController();
  final _metadataById = <String, ModelCapabilityOverride>{};
  final _settingsById = <String,
      ({
    ModelCapabilityOverride? override,
    String? effort,
    ImageGenerationPreferences? image,
    bool generatesImages,
    List<String> limits,
  })>{};

  ModelCapabilityOverride? get discoveredMetadata =>
      _metadataById[_lastModelId];

  set discoveredMetadata(ModelCapabilityOverride? value) {
    if (value == null) {
      _metadataById.remove(_lastModelId);
    } else {
      _metadataById[_lastModelId] = value;
    }
  }

  void clearDiscoveredMetadata() => _metadataById.clear();

  ModelCapabilityOverride? capabilityOverride;
  String? reasoningEffort;
  ImageGenerationPreferences? imagePreferences;
  late final TextEditingController contextController = TextEditingController(
      text: capabilityOverride?.contextWindowTotal?.toString() ?? '');
  late final TextEditingController inputController = TextEditingController(
      text: capabilityOverride?.maxInputTokens?.toString() ?? '');
  late final TextEditingController outputController = TextEditingController(
      text: capabilityOverride?.maxOutputTokens?.toString() ?? '');

  Map<String, TextEditingController> get limitFields => {
        '总上下文上限覆盖': contextController,
        '输入上限覆盖': inputController,
        '输出上限覆盖': outputController,
      };

  String? get invalidLimitLabel {
    for (final field in limitFields.entries) {
      if (validateLimit(field.value.text) != null) return field.key;
    }
    return null;
  }

  static String? validateLimit(String? text) {
    final value = text?.trim() ?? '';
    return value.isEmpty || (int.tryParse(value) ?? 0) > 0 ? null : '请输入正整数';
  }

  bool get hasCompatibleImagePreferences =>
      ImageGenerationPreferences.allowsFormatAndBackground(
          imagePreferences?.format, imagePreferences?.background);

  LlmProviderModel get model => LlmProviderModel(
        id: idController.text.trim(),
        name: nameController.text.trim(),
        supportsImageGeneration: supportsImageGeneration,
        supportsImageInput: _source?.id == idController.text.trim() &&
            _source!.supportsImageInput,
        capabilityOverride: capabilityOverride,
        discoveredMetadata: discoveredMetadata,
        reasoningEffort: reasoningEffort,
        imagePreferences: imagePreferences,
      );

  void updateLimits() {
    int? read(TextEditingController controller) {
      final value = int.tryParse(controller.text.trim());
      return value != null && value > 0 ? value : null;
    }

    final updated = ModelCapabilityOverride(
      contextWindowTotal: read(contextController),
      maxInputTokens: read(inputController),
      maxOutputTokens: read(outputController),
      features: capabilityOverride?.features,
    );
    capabilityOverride = updated.isEmpty ? null : updated;
  }

  void updateFeatures(ModelFeatures features) {
    capabilityOverride = ModelCapabilityOverride(
      contextWindowTotal: capabilityOverride?.contextWindowTotal,
      maxInputTokens: capabilityOverride?.maxInputTokens,
      maxOutputTokens: capabilityOverride?.maxOutputTokens,
      features: features,
    );
  }

  factory _EditableModelRow.fromModel(LlmProviderModel item) =>
      _EditableModelRow.synced(
        source: item,
        idController: TextEditingController(text: item.id),
        nameController: TextEditingController(text: item.displayName),
        syncNameWithId: item.name.isEmpty || item.name == item.id,
        supportsImageGeneration: item.supportsImageGeneration,
      );

  final TextEditingController idController;
  final TextEditingController nameController;
  bool supportsImageGeneration;
  final bool _defaultImageGeneration;
  bool _syncNameWithId;
  bool _isUpdatingNameFromId = false;
  late String _lastModelId;
  late final VoidCallback _idListener;
  late final VoidCallback _nameListener;

  _EditableModelRow.synced({
    LlmProviderModel? source,
    required this.idController,
    required this.nameController,
    required bool syncNameWithId,
    this.supportsImageGeneration = false,
    bool defaultImageGeneration = false,
  })  : _source = source,
        _defaultImageGeneration = defaultImageGeneration,
        capabilityOverride = source?.capabilityOverride,
        reasoningEffort = source?.reasoningEffort,
        imagePreferences = source?.imagePreferences,
        _syncNameWithId = syncNameWithId {
    _lastModelId = idController.text.trim();
    discoveredMetadata = source?.discoveredMetadata;
    _idListener = () {
      final id = idController.text.trim();
      if (id != _lastModelId) {
        final limits = limitFields.values.toList();
        // Keep settings attached to an ID while its spelling is being edited.
        _settingsById[_lastModelId] = (
          override: capabilityOverride,
          effort: reasoningEffort,
          image: imagePreferences,
          generatesImages: supportsImageGeneration,
          limits: limits.map((controller) => controller.text).toList(),
        );
        _lastModelId = id;
        final settings = _settingsById[id];
        capabilityOverride = settings?.override;
        reasoningEffort = settings?.effort;
        imagePreferences = settings?.image;
        for (var index = 0; index < limits.length; index++) {
          limits[index].text = settings?.limits[index] ?? '';
        }
        supportsImageGeneration = settings?.generatesImages ??
            (_defaultImageGeneration ||
                BuiltinModelCatalog.lookup(id)?.features.image?.generation ==
                    true);
      }
      if (!_syncNameWithId) {
        return;
      }
      final nextValue = idController.text;
      if (nameController.text == nextValue) {
        return;
      }
      _isUpdatingNameFromId = true;
      nameController.value = nameController.value.copyWith(
        text: nextValue,
        selection: TextSelection.collapsed(offset: nextValue.length),
        composing: TextRange.empty,
      );
      _isUpdatingNameFromId = false;
    };
    _nameListener = () {
      if (_isUpdatingNameFromId) {
        return;
      }
      final currentName = nameController.text;
      final currentId = idController.text;
      _syncNameWithId = currentName.isEmpty || currentName == currentId;
    };
    idController.addListener(_idListener);
    nameController.addListener(_nameListener);
  }

  factory _EditableModelRow.emptySynced({bool enableImageGeneration = false}) {
    return _EditableModelRow.synced(
      idController: TextEditingController(),
      nameController: TextEditingController(),
      syncNameWithId: true,
      supportsImageGeneration: enableImageGeneration,
      defaultImageGeneration: enableImageGeneration,
    );
  }

  void dispose() {
    capabilitiesController.dispose();
    idController.removeListener(_idListener);
    nameController.removeListener(_nameListener);
    idController.dispose();
    nameController.dispose();
    contextController.dispose();
    inputController.dispose();
    outputController.dispose();
  }
}
