import 'package:flutter/material.dart';

import '../models/tool/tool_result.dart';
import '../repositories/app_settings_repository.dart';
import '../services/web_search/web_search_config_resolver.dart';
import '../services/web_search/web_search_router.dart';
import '../services/web_search/web_search_types.dart';
import '../theme/app_control_style.dart';
import '../theme/app_theme_context.dart';
import '../widgets/animations/action_mark.dart';
import '../widgets/confirm_dialog.dart';
import '../widgets/settings/immersive_settings_scaffold.dart';
import '../widgets/settings/settings_activity.dart';
import '../widgets/settings/settings_row.dart';
import '../widgets/settings/settings_summary_group.dart';
import '../widgets/shared/app_alert.dart';
import '../widgets/shared/app_async_button.dart';
import '../widgets/shared/app_bottom_sheet.dart';
import '../widgets/shared/app_choice_tile.dart';
import '../widgets/shared/app_compact_switch.dart';
import '../widgets/shared/app_fields.dart';

/// Configures multi-provider web search, failover, and zero-key domain sources.
class WebSearchSettingsPage extends StatefulWidget {
  const WebSearchSettingsPage({
    super.key,
    required this.repository,
    this.testProvider,
  });

  final AppSettingsRepository repository;

  /// Optional test hook for connectivity verification.
  final Future<ToolResult> Function(WebSearchProviderConfig config)?
      testProvider;

  @override
  State<WebSearchSettingsPage> createState() => _WebSearchSettingsPageState();
}

class _WebSearchSettingsPageState extends State<WebSearchSettingsPage> {
  static const _resolver = WebSearchConfigResolver();

  WebSearchRuntimeConfig? _config;
  bool _loading = true;
  bool _loadFailed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final raw = await widget.repository.getAdditionalConfig();
      if (!mounted) return;
      setState(() {
        _config = _resolver.resolve(raw);
        _loading = false;
        _loadFailed = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadFailed = true;
      });
    }
  }

  Future<void> _setPrimaryProvider(WebSearchProviderId provider) async {
    await widget.repository.saveAdditionalConfigValue(
      key: WebSearchConfigKeys.provider,
      value: provider.id,
    );
    await _load();
  }

  Future<void> _setBoolFlag(String key, bool value) async {
    await widget.repository.saveAdditionalConfigValue(
      key: key,
      value: value ? 'true' : 'false',
    );
    await _load();
  }

  Future<void> _openPrimaryPicker(WebSearchRuntimeConfig config) async {
    final gap = context.appThemeSpec.core.spacing;
    final selected = await showAppBottomSheet<WebSearchProviderId>(
      context: context,
      mode: AppBottomSheetMode.adaptive,
      title: '默认搜索引擎',
      bodyPadding: EdgeInsets.fromLTRB(gap.lg, gap.xs, gap.lg, gap.lg),
      body: ListView.separated(
        key: const ValueKey('web-search-primary-picker'),
        shrinkWrap: true,
        itemCount: WebSearchProviderId.generalProviders.length,
        itemBuilder: (context, index) {
          final id = WebSearchProviderId.generalProviders[index];
          final configured = config.configFor(id).isConfigured;
          return AppChoiceTile(
            selected: config.primaryProvider == id,
            title: id.displayName,
            detail: configured ? '已配置 · ${id.shortDescription}' : '未配置',
            onSelect: () => Navigator.of(context).pop(id),
          );
        },
        separatorBuilder: (_, __) => SizedBox(height: gap.xs),
      ),
    );
    if (selected == null || !mounted) return;
    await _setPrimaryProvider(selected);
  }

  Future<void> _openProviderEditor(
    WebSearchRuntimeConfig runtime,
    WebSearchProviderId providerId,
  ) async {
    final current = runtime.configFor(providerId);
    final isPrimary = runtime.primaryProvider == providerId &&
        runtime.unsupportedPrimaryProvider == null;
    final hadAnyConfigured = runtime.hasConfiguredGeneralSearch;
    final gap = context.appThemeSpec.core.spacing;

    final saved = await showAppBottomSheet<bool>(
      context: context,
      mode: AppBottomSheetMode.adaptive,
      title: providerId.displayName,
      subtitle: providerId.shortDescription,
      enableDrag: false,
      bodyPadding: EdgeInsets.fromLTRB(gap.lg, gap.xs, gap.lg, gap.lg),
      body: _ProviderEditorSheet(
        config: current,
        isPrimary: isPrimary,
        autoPromotePrimary: !hadAnyConfigured,
        onSave: ({
          required String? apiKey,
          required String? baseUrl,
          required bool makePrimary,
        }) async {
          final updates = <String, String?>{
            if (providerId.apiKeyConfigKey.isNotEmpty)
              providerId.apiKeyConfigKey: apiKey,
            if (providerId.baseUrlConfigKey.isNotEmpty)
              providerId.baseUrlConfigKey: baseUrl,
            if (makePrimary) WebSearchConfigKeys.provider: providerId.id,
          };
          await widget.repository.saveAdditionalConfigValues(updates);
        },
        onClear: () async {
          await widget.repository.saveAdditionalConfigValues({
            if (providerId.apiKeyConfigKey.isNotEmpty)
              providerId.apiKeyConfigKey: null,
            if (providerId.baseUrlConfigKey.isNotEmpty)
              providerId.baseUrlConfigKey: null,
          });
        },
        onTest: (draft) => _runConnectivityTest(draft),
      ),
    );
    if (saved == true && mounted) {
      await _load();
    }
  }

  Future<ToolResult> _runConnectivityTest(WebSearchProviderConfig config) {
    final custom = widget.testProvider;
    if (custom != null) return custom(config);
    final router = WebSearchRouter(
      loadAdditionalConfig: widget.repository.getAdditionalConfig,
    );
    return router.testProvider(config);
  }

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final config = _config;

    return ImmersiveSettingsScaffold(
      title: '联网搜索',
      headerStyle: SettingsHeaderStyle.nested,
      bodyPadding: EdgeInsets.zero,
      body: _loading
          ? const Center(child: SettingsActivity(label: '正在读取搜索设置'))
          : _loadFailed || config == null
              ? Center(
                  child: TextButton(
                    onPressed: _load,
                    child: const Text('重试读取搜索设置'),
                  ),
                )
              : SingleChildScrollView(
                  padding: EdgeInsets.fromLTRB(
                    gap.lg,
                    ImmersiveSettingsScaffold.contentStartPadding(
                      context,
                      headerStyle: SettingsHeaderStyle.nested,
                    ),
                    gap.lg,
                    gap.xl + MediaQuery.paddingOf(context).bottom,
                  ),
                  child: Column(
                    children: [
                      SettingsSummaryGroup(
                        title: '默认与降级',
                        children: [
                          SettingsRow(
                            key: const ValueKey('web-search-primary-row'),
                            title: '默认搜索引擎',
                            leading: const Icon(Icons.travel_explore_outlined),
                            disclosureIcon: Icons.keyboard_arrow_down_rounded,
                            onTap: () => _openPrimaryPicker(config),
                            trailing: _StatusLabel(
                              label: config.hasConfiguredGeneralSearch
                                  ? config.primaryProvider.displayName
                                  : '未配置',
                              tone: config.hasConfiguredGeneralSearch
                                  ? _StatusTone.normal
                                  : _StatusTone.warning,
                            ),
                          ),
                          SettingsRow.toggle(
                            title: '异常自动降级',
                            subtitle: '主引擎限流、超额或超时时自动切换到其他已配置引擎。',
                            leading: const Icon(Icons.swap_horiz_rounded),
                            trailing: AppCompactSwitch(
                              key: const ValueKey(
                                  'web-search-auto-fallback-switch'),
                              value: config.autoFallback,
                              onChanged: (enabled) => _setBoolFlag(
                                WebSearchConfigKeys.autoFallback,
                                enabled,
                              ),
                            ),
                          ),
                        ],
                      ),
                      SizedBox(height: gap.xl),
                      SettingsSummaryGroup(
                        title: '通用搜索引擎',
                        children: [
                          for (final id in WebSearchProviderId.generalProviders)
                            _buildGeneralProviderRow(config, id),
                        ],
                      ),
                      SizedBox(height: gap.xl),
                      SettingsSummaryGroup(
                        title: '垂类与免密钥增强',
                        children: [
                          SettingsRow.toggle(
                            title: 'OpenAlex 学术检索',
                            subtitle: '学术主题优先检索开放论文摘要与引用，无需 API Key。',
                            leading: const Icon(Icons.school_outlined),
                            trailing: AppCompactSwitch(
                              key: const ValueKey('web-search-openalex-switch'),
                              value: config.openAlexEnabled,
                              onChanged: (enabled) => _setBoolFlag(
                                WebSearchConfigKeys.openAlexEnabled,
                                enabled,
                              ),
                            ),
                          ),
                          SettingsRow.toggle(
                            title: 'Wikimedia Commons 图搜',
                            subtitle: '提供免密钥公开图库，未配置 Tavily 时也可使用搜图。',
                            leading: const Icon(Icons.photo_library_outlined),
                            trailing: AppCompactSwitch(
                              key:
                                  const ValueKey('web-search-wikimedia-switch'),
                              value: config.wikimediaImagesEnabled,
                              onChanged: (enabled) => _setBoolFlag(
                                WebSearchConfigKeys.wikimediaImagesEnabled,
                                enabled,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
    );
  }

  Widget _buildGeneralProviderRow(
    WebSearchRuntimeConfig runtime,
    WebSearchProviderId id,
  ) {
    final entry = runtime.configFor(id);
    final isPrimary = runtime.primaryProvider == id &&
        runtime.unsupportedPrimaryProvider == null &&
        entry.isConfigured;
    final hostSuffix =
        entry.hasCustomBaseUrl && entry.baseUrlHost != null
            ? ' · ${entry.baseUrlHost}'
            : '';
    return SettingsRow(
      key: ValueKey('web-search-provider-${id.id}'),
      title: id.displayName,
      subtitle: '${id.shortDescription}$hostSuffix',
      onTap: () => _openProviderEditor(runtime, id),
      trailing: _StatusLabel(
        label: isPrimary
            ? '默认'
            : entry.isConfigured
                ? '已配置'
                : '未配置',
        tone: isPrimary
            ? _StatusTone.active
            : entry.isConfigured
                ? _StatusTone.normal
                : _StatusTone.muted,
      ),
    );
  }
}

enum _StatusTone { active, normal, muted, warning }

class _StatusLabel extends StatelessWidget {
  const _StatusLabel({required this.label, required this.tone});

  final String label;
  final _StatusTone tone;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final color = switch (tone) {
      _StatusTone.active => spec.workflowRunning,
      _StatusTone.warning => spec.workflowWarning,
      _StatusTone.normal => spec.secondaryText,
      _StatusTone.muted => spec.semantic.text.tertiary,
    };
    return Text(
      label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      textAlign: TextAlign.right,
      style: context.uiType(
        13,
        color: color,
        weight:
            tone == _StatusTone.active ? FontWeight.w600 : FontWeight.w500,
      ),
    );
  }
}

class _ProviderEditorSheet extends StatefulWidget {
  const _ProviderEditorSheet({
    required this.config,
    required this.isPrimary,
    required this.autoPromotePrimary,
    required this.onSave,
    required this.onClear,
    required this.onTest,
  });

  final WebSearchProviderConfig config;
  final bool isPrimary;
  final bool autoPromotePrimary;
  final Future<void> Function({
    required String? apiKey,
    required String? baseUrl,
    required bool makePrimary,
  }) onSave;
  final Future<void> Function() onClear;
  final Future<ToolResult> Function(WebSearchProviderConfig draft) onTest;

  @override
  State<_ProviderEditorSheet> createState() => _ProviderEditorSheetState();
}

class _ProviderEditorSheetState extends State<_ProviderEditorSheet> {
  late final TextEditingController _apiKeyController =
      TextEditingController(text: widget.config.apiKey ?? '');
  late final TextEditingController _baseUrlController =
      TextEditingController(text: widget.config.baseUrl ?? '');
  late bool _makePrimary = widget.isPrimary || widget.autoPromotePrimary;
  bool _isSaving = false;
  bool _isTesting = false;
  String? _apiKeyError;
  String? _baseUrlError;
  String? _testMessage;
  bool? _testSucceeded;

  WebSearchProviderId get _provider => widget.config.provider;

  bool get _isDirty =>
      _apiKeyController.text.trim() != (widget.config.apiKey?.trim() ?? '') ||
      _baseUrlController.text.trim() != (widget.config.baseUrl?.trim() ?? '') ||
      (_makePrimary != (widget.isPrimary || widget.autoPromotePrimary));

  @override
  void dispose() {
    _apiKeyController.dispose();
    _baseUrlController.dispose();
    super.dispose();
  }

  WebSearchProviderConfig? _validateDraft() {
    final apiKey = _apiKeyController.text.trim();
    final baseUrl = _baseUrlController.text.trim();
    String? apiKeyError;
    String? baseUrlError;

    if (_provider.requiresApiKey && apiKey.isEmpty) {
      apiKeyError = '请填写 ${_provider.displayName} 的 API Key';
    }
    if (_provider.requiresBaseUrl && baseUrl.isEmpty) {
      baseUrlError = '请填写自托管实例地址（需以 http:// 或 https:// 开头）';
    } else if (baseUrl.isNotEmpty) {
      final uri = Uri.tryParse(baseUrl);
      if (uri == null ||
          (uri.scheme != 'http' && uri.scheme != 'https') ||
          uri.host.trim().isEmpty) {
        baseUrlError = '请输入有效的 http:// 或 https:// 地址';
      }
    }

    setState(() {
      _apiKeyError = apiKeyError;
      _baseUrlError = baseUrlError;
    });
    if (apiKeyError != null || baseUrlError != null) {
      return null;
    }
    return WebSearchProviderConfig(
      provider: _provider,
      apiKey: apiKey.isEmpty ? null : apiKey,
      baseUrl: baseUrl.isEmpty ? null : baseUrl,
    );
  }

  Future<void> _handleTest() async {
    if (_isTesting || _isSaving) return;
    final draft = _validateDraft();
    if (draft == null) return;
    setState(() {
      _isTesting = true;
      _testMessage = null;
      _testSucceeded = null;
    });
    try {
      final result = await widget.onTest(draft);
      if (!mounted) return;
      final ok = result.status == ToolExecutionStatus.success;
      final reason =
          result.errorMessage ?? result.data['reason']?.toString() ?? '';
      setState(() {
        _testSucceeded = ok;
        _testMessage = ok ? '连接正常，可以执行搜索。' : _friendlyError(reason);
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _testSucceeded = false;
        _testMessage = '测试失败，请检查网络与地址。';
      });
    } finally {
      if (mounted) {
        setState(() => _isTesting = false);
      }
    }
  }

  Future<void> _handleSave() async {
    if (_isSaving || _isTesting) return;
    final draft = _validateDraft();
    if (draft == null) return;
    setState(() => _isSaving = true);
    try {
      await widget.onSave(
        apiKey: draft.apiKey,
        baseUrl: draft.baseUrl,
        makePrimary: _makePrimary,
      );
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isSaving = false;
        _testSucceeded = false;
        _testMessage = '保存失败，请稍后重试。';
      });
    }
  }

  Future<void> _handleClear() async {
    if (_isSaving || _isTesting) return;
    var confirmed = false;
    await showDialog<void>(
      context: context,
      builder: (_) => ConfirmDialog(
        title: '清除 ${_provider.displayName} 配置',
        content: '将移除已保存的密钥与自定义地址，不会影响其他搜索引擎。',
        confirmText: '清除',
        onConfirm: () => confirmed = true,
      ),
    );
    if (!confirmed || !mounted) return;
    setState(() => _isSaving = true);
    try {
      await widget.onClear();
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isSaving = false;
        _testSucceeded = false;
        _testMessage = '清除失败，请稍后重试。';
      });
    }
  }

  Future<void> _confirmDiscard() async {
    var discard = false;
    await showDialog<void>(
      context: context,
      builder: (_) => ConfirmDialog(
        title: '放弃未保存修改',
        content: '当前编辑的配置尚未保存，离开后将丢失本次输入。',
        confirmText: '放弃',
        onConfirm: () => discard = true,
      ),
    );
    if (discard && mounted) {
      Navigator.of(context).pop(false);
    }
  }

  String _friendlyError(String reason) {
    return switch (reason) {
      'http_401' || 'http_403' => '鉴权失败（$reason），请检查 API Key。',
      'http_402' || 'http_429' || 'http_432' => '请求受限或额度不足（$reason）。',
      'search_timeout' => '请求超时，请检查网络或实例响应速度。',
      'invalid_response' => '返回格式无法解析，请确认接口地址正确。',
      'invalid_base_url' => '接口地址格式无效。',
      _ => reason.isEmpty ? '连接失败，请检查配置。' : '连接失败（$reason）。',
    };
  }

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final busy = _isSaving || _isTesting;

    return PopScope(
      canPop: !_isDirty || _isSaving,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _isDirty && !_isSaving) {
          _confirmDiscard();
        }
      },
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AppTextInputField(
              inputKey: ValueKey('web-search-apikey-${_provider.id}'),
              label: _provider.requiresApiKey ? 'API Key' : '访问令牌（可选）',
              hintText: _provider.requiresApiKey
                  ? '输入 ${_provider.displayName} API Key'
                  : '实例无需鉴权时留空',
              controller: _apiKeyController,
              obscureText: true,
              enabled: !busy,
              errorText: _apiKeyError,
              textInputAction: TextInputAction.next,
              onChanged: (_) {
                if (_apiKeyError != null || _testMessage != null) {
                  setState(() {
                    _apiKeyError = null;
                    _testMessage = null;
                    _testSucceeded = null;
                  });
                } else {
                  setState(() {});
                }
              },
            ),
            SizedBox(height: gap.md),
            AppTextInputField(
              inputKey: ValueKey('web-search-baseurl-${_provider.id}'),
              label: _provider.requiresBaseUrl ? '实例地址' : '自定义地址（可选）',
              hintText: _provider.defaultBaseUrl.isNotEmpty
                  ? _provider.defaultBaseUrl
                  : 'https://search.example.com/search',
              controller: _baseUrlController,
              keyboardType: TextInputType.url,
              enabled: !busy,
              errorText: _baseUrlError,
              textInputAction: TextInputAction.done,
              onChanged: (_) {
                if (_baseUrlError != null || _testMessage != null) {
                  setState(() {
                    _baseUrlError = null;
                    _testMessage = null;
                    _testSucceeded = null;
                  });
                } else {
                  setState(() {});
                }
              },
            ),
            if (!widget.isPrimary) ...[
              SizedBox(height: gap.sm),
              SettingsRow.toggle(
                title: '保存后设为默认引擎',
                trailing: AppCompactSwitch(
                  key: const ValueKey('web-search-make-primary-switch'),
                  value: _makePrimary,
                  onChanged: busy
                      ? null
                      : (value) => setState(() => _makePrimary = value),
                ),
              ),
            ],
            if (_testMessage != null) ...[
              SizedBox(height: gap.sm),
              if (_testSucceeded == true)
                Material(
                  color: spec.structuredSurface,
                  borderRadius: BorderRadius.circular(spec.core.radius.md),
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: gap.md,
                      vertical: gap.xs,
                    ),
                    child: Semantics(
                      liveRegion: true,
                      child: Text(
                        _testMessage!,
                        style: context.uiType(
                          14,
                          color: spec.semantic.state.success,
                        ),
                      ),
                    ),
                  ),
                )
              else
                AppAlert(message: _testMessage!),
            ],
            SizedBox(height: gap.lg),
            Row(
              children: [
                Expanded(
                  child: AppAsyncButton(
                    key: const ValueKey('web-search-test-button'),
                    label: '测试连接',
                    busyLabel: '测试中',
                    busy: _isTesting,
                    variant: AppAsyncButtonVariant.outlined,
                    glyph: ActionGlyph.webSearch,
                    onPressed: busy ? null : _handleTest,
                  ),
                ),
                SizedBox(width: gap.sm),
                Expanded(
                  child: AppAsyncButton(
                    key: const ValueKey('web-search-save-button'),
                    label: '保存配置',
                    busyLabel: '保存中',
                    busy: _isSaving,
                    variant: AppAsyncButtonVariant.filled,
                    onPressed: busy ? null : _handleSave,
                  ),
                ),
              ],
            ),
            if (widget.config.isConfigured) ...[
              SizedBox(height: gap.xs),
              Center(
                child: TextButton(
                  key: const ValueKey('web-search-clear-button'),
                  onPressed: busy ? null : _handleClear,
                  child: Text(
                    '清除配置',
                    style: context.uiType(
                      14,
                      color: spec.semantic.state.error,
                      weight: FontWeight.w500,
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
