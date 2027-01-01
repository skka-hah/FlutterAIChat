import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../models/llm/api_protocol_resolver.dart';
import '../../repositories/app_settings_repository.dart';
import '../../services/llm_model_discovery_service.dart';
import '../../services/llm_model_test_service.dart';
import '../../services/quick_provider_setup_service.dart';
import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import '../confirm_dialog.dart';
import '../shared/app_alert.dart';
import '../shared/app_async_button.dart';
import '../shared/app_choice_tile.dart';
import '../shared/app_fields.dart';
import '../shared/app_icon.dart';
import '../shared/app_page_scaffold.dart';
import '../shared/app_section_group.dart';

/// Opens [QuickProviderSetupPage] and resolves with the configured provider
/// summary when setup completes.
Future<QuickProviderSetupResult?> openQuickProviderSetupPage(
  BuildContext context, {
  required AppSettingsRepository repository,
  QuickProviderSetupService? setupService,
  LlmModelDiscoveryService? discoveryService,
  LlmModelTestService? testService,
  QuickProviderPreset initialPreset = QuickProviderPreset.openai,
  VoidCallback? onOpenAdvancedSetup,
}) {
  return Navigator.of(context).push<QuickProviderSetupResult>(
    MaterialPageRoute<QuickProviderSetupResult>(
      builder: (_) => QuickProviderSetupPage(
        repository: repository,
        setupService: setupService,
        discoveryService: discoveryService,
        testService: testService,
        initialPreset: initialPreset,
        onOpenAdvancedSetup: onOpenAdvancedSetup,
      ),
    ),
  );
}

/// Nested zero-friction provider onboarding page: choose a preset, paste one
/// API Key, verify connectivity, discover models, and enable sensible primary
/// + side defaults in one tap.
class QuickProviderSetupPage extends StatefulWidget {
  const QuickProviderSetupPage({
    super.key,
    required this.repository,
    this.setupService,
    this.discoveryService,
    this.testService,
    this.initialPreset = QuickProviderPreset.openai,
    this.onOpenAdvancedSetup,
  });

  final AppSettingsRepository repository;
  final QuickProviderSetupService? setupService;
  final LlmModelDiscoveryService? discoveryService;
  final LlmModelTestService? testService;
  final QuickProviderPreset initialPreset;
  final VoidCallback? onOpenAdvancedSetup;

  @override
  State<QuickProviderSetupPage> createState() => _QuickProviderSetupPageState();
}

class _QuickProviderSetupPageState extends State<QuickProviderSetupPage> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _apiKeyController;
  late final QuickProviderSetupService _setupService;
  late QuickProviderPreset _selectedPreset;

  bool _submitting = false;
  bool _allowPop = false;
  bool _hasDraft = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _selectedPreset = widget.initialPreset;
    _apiKeyController = TextEditingController();
    _setupService = widget.setupService ??
        QuickProviderSetupService(
          repository: widget.repository,
          discoveryService: widget.discoveryService,
          testService: widget.testService,
        );
  }

  @override
  void dispose() {
    _apiKeyController.dispose();
    super.dispose();
  }

  bool get _hasUnsavedDraft => _hasDraft;

  void _handleApiKeyChanged(String value) {
    final nextHasDraft = value.trim().isNotEmpty;
    if (nextHasDraft != _hasDraft || _errorMessage != null) {
      setState(() {
        _hasDraft = nextHasDraft;
        _errorMessage = null;
      });
    }
  }

  void _selectPreset(QuickProviderPreset preset) {
    if (_submitting || preset == _selectedPreset) return;
    setState(() {
      _selectedPreset = preset;
      _errorMessage = null;
    });
  }

  Future<void> _confirmDiscard() async {
    if (_submitting) return;
    if (!_hasUnsavedDraft) {
      if (mounted) {
        setState(() => _allowPop = true);
        Navigator.of(context).pop();
      }
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (_) => ConfirmDialog(
        title: '放弃未保存的配置？',
        content: '当前输入的 API Key 尚未验证保存，离开后将不会保留。',
        cancelText: '继续填写',
        confirmText: '放弃',
        onConfirm: () {
          if (!mounted) return;
          setState(() => _allowPop = true);
          Navigator.of(context).pop();
        },
      ),
    );
  }

  Future<void> _submit() async {
    if (_submitting) return;
    FocusScope.of(context).unfocus();
    setState(() => _errorMessage = null);
    if (_formKey.currentState?.validate() != true) {
      return;
    }
    setState(() => _submitting = true);
    try {
      final result = await _setupService.setupWithPreset(
        preset: _selectedPreset,
        apiKey: _apiKeyController.text,
      );
      if (!mounted) return;
      setState(() => _allowPop = true);
      Navigator.of(context).pop<QuickProviderSetupResult>(result);
    } on QuickProviderSetupException catch (error) {
      if (!mounted) return;
      setState(() => _errorMessage = error.safeUserMessage);
    } catch (_) {
      if (!mounted) return;
      setState(() => _errorMessage = '快捷配置失败，请检查网络和 API Key 后重试。');
    } finally {
      if (mounted) {
        setState(() => _submitting = false);
      }
    }
  }

  String _apiStyleLabel(ApiStyle style) => switch (style) {
        ApiStyle.responses => 'Responses',
        ApiStyle.anthropicMessages => 'Anthropic Messages',
        ApiStyle.chatCompletions => 'Chat Completions',
        ApiStyle.geminiGenerateContent => 'Gemini',
      };

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final spacing = spec.core.spacing;

    return PopScope(
      canPop: _allowPop || (!_hasUnsavedDraft && !_submitting),
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        unawaited(_confirmDiscard());
      },
      child: AppPageScaffold(
        title: '一键快捷配置模型',
        headerStyle: AppPageHeaderStyle.nested,
        bodyPadding: EdgeInsets.zero,
        body: Form(
          key: _formKey,
          child: ListView(
            padding: EdgeInsets.fromLTRB(
              spacing.lg,
              AppPageScaffold.contentStartPadding(
                context,
                headerStyle: AppPageHeaderStyle.nested,
              ),
              spacing.lg,
              spacing.xl + MediaQuery.paddingOf(context).bottom,
            ),
            children: [
              AppSectionGroup(
                title: '选择供应商',
                summary: '自动匹配官方地址与协议，验证后为您启用主力对话模型与辅助模型。',
                showDividers: true,
                contentPadding: EdgeInsets.symmetric(
                  horizontal: spacing.xs,
                  vertical: spacing.xs,
                ),
                children: [
                  for (final preset in QuickProviderPreset.values)
                    AppChoiceTile(
                      key: ValueKey('quick-provider-preset-${preset.id}'),
                      compact: true,
                      title: preset.name,
                      detail: '${preset.host} · ${_apiStyleLabel(preset.apiStyle)}',
                      selected: _selectedPreset == preset,
                      onSelect:
                          _submitting ? null : () => _selectPreset(preset),
                    ),
                ],
              ),
              SizedBox(height: spacing.lg),
              AppSectionGroup(
                title: '连接凭据',
                summary: '密钥仅保存在本机，仅用于向所选供应商发起请求。',
                child: AppTextInputField(
                  inputKey: const ValueKey('quick-provider-api-key'),
                  label: '${_selectedPreset.name} API Key',
                  hintText: '粘贴 API Key（例如 ${_selectedPreset.apiKeyHint}）',
                  controller: _apiKeyController,
                  obscureText: true,
                  enabled: !_submitting,
                  textInputAction: TextInputAction.done,
                  onChanged: _handleApiKeyChanged,
                  onFieldSubmitted: (_) => _submit(),
                  validator: (value) => (value == null || value.trim().isEmpty)
                      ? '请输入 API Key'
                      : null,
                ),
              ),
              if (_errorMessage case final message?) ...[
                SizedBox(height: spacing.md),
                AppAlert(
                  key: const ValueKey('quick-provider-error'),
                  message: message,
                ),
              ],
              SizedBox(height: spacing.lg),
              AppAsyncButton(
                key: const ValueKey('quick-provider-submit'),
                label: '验证并一键启用',
                busyLabel: '正在验证并发现模型…',
                busy: _submitting,
                onPressed: _submit,
              ),
              SizedBox(height: spacing.md),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: EdgeInsets.only(top: spacing.xxs / 2),
                    child: AppIcon(
                      LucideIcons.slidersHorizontal,
                      size: AppIconSize.sm,
                      color: spec.secondaryText,
                    ),
                  ),
                  SizedBox(width: spacing.xs),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '如需自定义 Base URL、接口协议或手动调整辅助模型，可随时在完整模型配置中编辑。',
                          style: context.uiText(
                            AppTextRole.caption,
                            color: spec.secondaryText,
                          ),
                        ),
                        if (widget.onOpenAdvancedSetup case final openAdvanced?) ...[
                          SizedBox(height: spacing.xxs),
                          TextButton(
                            key: const ValueKey('quick-provider-advanced'),
                            style: TextButton.styleFrom(
                              padding: EdgeInsets.zero,
                              minimumSize: const Size(44, 44),
                              tapTargetSize: MaterialTapTargetSize.padded,
                              alignment: Alignment.centerLeft,
                            ),
                            onPressed: _submitting ? null : openAdvanced,
                            child: const Text('前往完整供应商配置'),
                          ),
                        ],
                      ],
                    ),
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
