import 'dart:async';

import 'package:flutter/material.dart';

import '../../models/mcp/remote_mcp_server.dart';
import '../../services/mcp/remote_mcp_client.dart';
import '../../services/mcp/remote_mcp_manager.dart';
import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import '../confirm_dialog.dart';
import '../shared/app_alert.dart';
import '../shared/app_async_button.dart';
import '../shared/app_choice_group.dart';
import '../shared/app_fields.dart';
import '../shared/app_page_scaffold.dart';
import '../shared/app_section_group.dart';

/// Nested form page for adding or editing a remote Streamable HTTP MCP server.
class RemoteMcpServerFormPage extends StatefulWidget {
  const RemoteMcpServerFormPage({
    super.key,
    required this.manager,
    this.existing,
  });

  final RemoteMcpManager manager;
  final RemoteMcpServerConfig? existing;

  @override
  State<RemoteMcpServerFormPage> createState() =>
      _RemoteMcpServerFormPageState();
}

class _RemoteMcpServerFormPageState extends State<RemoteMcpServerFormPage> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _nameController;
  late final TextEditingController _urlController;
  late final TextEditingController _headerNameController;
  late final TextEditingController _secretController;

  late RemoteMcpAuthMode _authMode;
  bool _submitting = false;
  bool _allowPop = false;
  String? _errorMessage;

  bool get _isEditing => widget.existing != null;

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    _nameController = TextEditingController(text: existing?.name ?? '');
    _urlController = TextEditingController(text: existing?.endpointUrl ?? '');
    _headerNameController =
        TextEditingController(text: existing?.authHeaderName ?? '');
    _secretController = TextEditingController();
    _authMode = existing?.authMode ?? RemoteMcpAuthMode.none;
    for (final controller in [
      _nameController,
      _urlController,
      _headerNameController,
      _secretController,
    ]) {
      controller.addListener(_onDraftChanged);
    }
  }

  void _onDraftChanged() {
    if (mounted) setState(() {});
  }

  bool get _canKeepStoredSecret {
    final existing = widget.existing;
    if (existing == null || !existing.hasStoredSecret) return false;
    if (existing.authMode != _authMode) return false;
    final currentOrigin =
        RemoteMcpServerConfig.originPreviewForUrl(_urlController.text);
    return currentOrigin == existing.originPreview;
  }

  @override
  void dispose() {
    for (final controller in [
      _nameController,
      _urlController,
      _headerNameController,
      _secretController,
    ]) {
      controller.removeListener(_onDraftChanged);
    }
    _nameController.dispose();
    _urlController.dispose();
    _headerNameController.dispose();
    _secretController.dispose();
    super.dispose();
  }

  bool get _hasUnsavedChanges {
    final existing = widget.existing;
    if (existing == null) {
      return _nameController.text.trim().isNotEmpty ||
          _urlController.text.trim().isNotEmpty ||
          _headerNameController.text.trim().isNotEmpty ||
          _secretController.text.trim().isNotEmpty ||
          _authMode != RemoteMcpAuthMode.none;
    }
    return _nameController.text.trim() != existing.name ||
        _urlController.text.trim() != existing.endpointUrl ||
        _authMode != existing.authMode ||
        (_authMode == RemoteMcpAuthMode.customHeader &&
            _headerNameController.text.trim() !=
                (existing.authHeaderName ?? '')) ||
        _secretController.text.trim().isNotEmpty;
  }

  Future<void> _confirmDiscard() async {
    if (!_hasUnsavedChanges || _submitting) {
      if (!_submitting && mounted) {
        setState(() => _allowPop = true);
        Navigator.of(context).pop();
      }
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (_) => ConfirmDialog(
        title: '放弃未保存的更改？',
        content: '当前输入的 MCP 服务配置尚未保存，离开后将不会保留。',
        cancelText: '继续编辑',
        confirmText: '放弃更改',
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
    if (_formKey.currentState?.validate() != true) return;
    setState(() => _submitting = true);
    try {
      final saved = await widget.manager.saveAndConnectServer(
        existingId: widget.existing?.id,
        name: _nameController.text,
        endpointUrl: _urlController.text,
        authMode: _authMode,
        authHeaderName: _authMode == RemoteMcpAuthMode.customHeader
            ? _headerNameController.text
            : null,
        authSecret:
            _authMode == RemoteMcpAuthMode.none ? null : _secretController.text,
        keepExistingSecret: _canKeepStoredSecret,
      );
      if (!mounted) return;
      setState(() => _allowPop = true);
      Navigator.of(context).pop<RemoteMcpServerConfig>(saved);
    } on RemoteMcpException catch (error) {
      if (!mounted) return;
      setState(() => _errorMessage = _localizedError(error));
    } catch (_) {
      if (!mounted) return;
      setState(() => _errorMessage = '未能连接该 MCP 服务，请检查地址和认证配置后重试。');
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  String _localizedError(RemoteMcpException error) => switch (error.code) {
        'mcp_auth_failed' => '认证失败（HTTP 401/403），请检查令牌或请求头配置。',
        'mcp_timeout' => '连接超时，请确认服务可达并支持 Streamable HTTP。',
        'mcp_protocol_error' => '服务端返回了不支持的 MCP 协议响应。',
        'mcp_response_too_large' => '服务端返回的工具目录体积超出限制。',
        'mcp_invalid_name' ||
        'mcp_invalid_url' ||
        'mcp_invalid_header' ||
        'mcp_invalid_secret' ||
        'mcp_missing_secret' =>
          error.message,
        _ => '未能连接该 MCP 服务（${error.code}），请稍后重试。',
      };

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final spacing = spec.core.spacing;
    final keepStoredSecret = _canKeepStoredSecret;

    return PopScope(
      canPop: _allowPop || (!_hasUnsavedChanges && !_submitting),
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        unawaited(_confirmDiscard());
      },
      child: AppPageScaffold(
        title: _isEditing ? '编辑 MCP 服务' : '添加远程 MCP 服务',
        headerStyle: AppPageHeaderStyle.nested,
        body: Form(
          key: _formKey,
          child: ListView(
            padding: EdgeInsets.only(bottom: spacing.xl),
            children: [
              AppSectionGroup(
                title: '连接信息',
                summary: '支持 MCP Streamable HTTP 端点，保存时会自动握手并发现可用工具。',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: spacing.md,
                  children: [
                    AppTextInputField(
                      inputKey: const ValueKey('mcp-form-name'),
                      label: '服务名称',
                      hintText: '例如 GitHub MCP 或我的工具箱',
                      controller: _nameController,
                      enabled: !_submitting,
                      textInputAction: TextInputAction.next,
                      validator: (value) =>
                          (value == null || value.trim().isEmpty)
                              ? '请输入服务名称。'
                              : null,
                    ),
                    AppTextInputField(
                      inputKey: const ValueKey('mcp-form-url'),
                      label: '服务地址',
                      hintText: 'https://example.com/mcp',
                      controller: _urlController,
                      enabled: !_submitting,
                      keyboardType: TextInputType.url,
                      textInputAction: TextInputAction.next,
                      validator: (value) =>
                          RemoteMcpServerConfig.validateEndpointUrl(
                              value ?? ''),
                    ),
                  ],
                ),
              ),
              SizedBox(height: spacing.lg),
              AppSectionGroup(
                title: '认证方式',
                summary: '认证凭据仅保存在本机并仅发往对应 MCP 端点，不会提交给语言模型。',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: spacing.md,
                  children: [
                    AppChoiceGroup<RemoteMcpAuthMode>(
                      value: _authMode,
                      options: const {
                        RemoteMcpAuthMode.none: '无认证',
                        RemoteMcpAuthMode.bearer: 'Bearer',
                        RemoteMcpAuthMode.customHeader: '自定义头',
                      },
                      onChanged: _submitting
                          ? null
                          : (mode) => setState(() {
                                _authMode = mode;
                                _errorMessage = null;
                              }),
                    ),
                    if (_authMode == RemoteMcpAuthMode.customHeader)
                      AppTextInputField(
                        inputKey: const ValueKey('mcp-form-header-name'),
                        label: '请求头名称',
                        hintText: 'X-API-Key',
                        controller: _headerNameController,
                        enabled: !_submitting,
                        textInputAction: TextInputAction.next,
                        validator: (value) =>
                            RemoteMcpServerConfig.validateAuthHeaderName(
                                value ?? ''),
                      ),
                    if (_authMode != RemoteMcpAuthMode.none)
                      AppTextInputField(
                        inputKey: const ValueKey('mcp-form-secret'),
                        label: _authMode == RemoteMcpAuthMode.bearer
                            ? 'Bearer Token'
                            : '请求头密钥',
                        hintText: keepStoredSecret
                            ? '留空则保留已保存的密钥'
                            : '输入访问令牌或密钥',
                        controller: _secretController,
                        obscureText: true,
                        enabled: !_submitting,
                        textInputAction: TextInputAction.done,
                        validator: (value) {
                          final trimmed = value?.trim() ?? '';
                          if (trimmed.isEmpty && keepStoredSecret) {
                            return null;
                          }
                          return RemoteMcpServerConfig.validateAuthSecret(
                            trimmed,
                          );
                        },
                      ),
                  ],
                ),
              ),
              if (_errorMessage case final message?) ...[
                SizedBox(height: spacing.md),
                AppAlert(message: message),
              ],
              SizedBox(height: spacing.lg),
              AppAsyncButton(
                key: const ValueKey('mcp-form-submit'),
                label: '保存并连接',
                busyLabel: '正在连接并发现工具…',
                busy: _submitting,
                onPressed: _submit,
              ),
              SizedBox(height: spacing.xs),
              Text(
                '未明确标注为只读的远程工具在调用前都会请求确认。',
                style: context.uiText(
                  AppTextRole.caption,
                  color: spec.secondaryText,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
