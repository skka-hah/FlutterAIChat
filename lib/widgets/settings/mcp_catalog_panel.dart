import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../models/mcp/remote_mcp_server.dart';
import '../../services/mcp/curated_mcp_presets.dart';
import '../../services/mcp/remote_mcp_client.dart';
import '../../services/mcp/remote_mcp_manager.dart';
import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import '../animations/action_mark.dart';
import '../confirm_dialog.dart';
import '../shared/app_alert.dart';
import '../shared/app_compact_switch.dart';
import '../shared/app_icon.dart';
import '../shared/app_item.dart';
import '../shared/app_page_scaffold.dart';
import '../shared/app_section_group.dart';
import '../shared/app_settings_row.dart';
import '../shared/app_status_indicator.dart';
import '../shared/app_surface.dart';
import 'deep_wiki_catalog_panel.dart';
import 'remote_mcp_server_form_page.dart';

/// Unified MCP directory showing curated services and user-configured remote
/// Streamable HTTP MCP servers.
class McpCatalogPanel extends StatelessWidget {
  const McpCatalogPanel({
    super.key,
    required this.loadDeepWikiConnected,
    required this.onConnectDeepWiki,
    required this.onDisconnectDeepWiki,
    required this.remoteMcpManager,
  });

  final Future<bool> Function() loadDeepWikiConnected;
  final Future<void> Function() onConnectDeepWiki;
  final Future<void> Function() onDisconnectDeepWiki;
  final RemoteMcpManager remoteMcpManager;

  void _openAddServer(BuildContext context, {CuratedMcpPreset? preset}) {
    if (ModalRoute.of(context)?.isCurrent != true) return;
    unawaited(Navigator.of(context).push<RemoteMcpServerConfig>(
      MaterialPageRoute(
        builder: (_) => RemoteMcpServerFormPage(
          manager: remoteMcpManager,
          preset: preset,
        ),
      ),
    ));
  }

  void _openServerDetail(BuildContext context, String serverId) {
    if (ModalRoute.of(context)?.isCurrent != true) return;
    unawaited(Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => _RemoteMcpServerDetailPage(
          key: ValueKey('remote-mcp-detail-$serverId'),
          manager: remoteMcpManager,
          serverId: serverId,
        ),
      ),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final spacing = spec.core.spacing;

    return ListenableBuilder(
      listenable: remoteMcpManager,
      builder: (context, _) {
        final servers = remoteMcpManager.servers;
        return ListView(
          key: const PageStorageKey('mcp-catalog'),
          padding: EdgeInsets.fromLTRB(
            spacing.lg,
            spacing.xxs,
            spacing.lg,
            spacing.lg,
          ),
          children: [
            AppSectionGroup(
              title: '精选服务',
              framed: false,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: spacing.sm,
                children: [
                  DeepWikiCatalogCard(
                    loadConnected: loadDeepWikiConnected,
                    onConnect: onConnectDeepWiki,
                    onDisconnect: onDisconnectDeepWiki,
                  ),
                  AppSurface(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (var i = 0;
                            i < CuratedMcpPresets.all.length;
                            i++) ...[
                          if (i > 0)
                            Divider(
                              height: 1,
                              thickness: 1,
                              color: spec.divider,
                            ),
                          Builder(
                            builder: (context) {
                              final preset = CuratedMcpPresets.all[i];
                              final configured =
                                  CuratedMcpPresets.findConfiguredServer(
                                preset,
                                servers,
                              );
                              return _CuratedPresetRow(
                                preset: preset,
                                configured: configured,
                                busy: configured != null &&
                                    remoteMcpManager.isBusy(configured.id),
                                onTap: () {
                                  if (configured != null) {
                                    _openServerDetail(context, configured.id);
                                  } else {
                                    _openAddServer(context, preset: preset);
                                  }
                                },
                              );
                            },
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
            SizedBox(height: spacing.lg),
            AppSectionGroup(
              title: '自定义远程 MCP',
              framed: false,
              headerTrailing: servers.isEmpty
                  ? null
                  : TextButton.icon(
                      key: const ValueKey('mcp-add-server-button'),
                      onPressed: () => _openAddServer(context),
                      icon: const AppIcon(LucideIcons.plus,
                          size: AppIconSize.sm),
                      label: const Text('添加服务'),
                    ),
              child: servers.isEmpty
                  ? AppSurface(
                      padding: EdgeInsets.all(spacing.lg),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: spacing.sm,
                        children: [
                          Text(
                            '接入自定义远程 MCP',
                            style: context.uiText(AppTextRole.rowTitle),
                          ),
                          Text(
                            '连接支持 Streamable HTTP 的远程 MCP 服务，自动发现工具并在本地对话中按需授权调用。',
                            style: context.uiText(
                              AppTextRole.body,
                              color: spec.secondaryText,
                            ),
                          ),
                          SizedBox(height: spacing.xxs),
                          Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: FilledButton.icon(
                              key:
                                  const ValueKey('mcp-add-server-empty-button'),
                              onPressed: () => _openAddServer(context),
                              icon: const AppIcon(LucideIcons.plus,
                                  size: AppIconSize.sm),
                              label: const Text('添加远程服务'),
                            ),
                          ),
                        ],
                      ),
                    )
                  : AppSurface(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (var i = 0; i < servers.length; i++) ...[
                            if (i > 0)
                              Divider(
                                height: 1,
                                thickness: 1,
                                color: spec.divider,
                              ),
                            _RemoteMcpServerRow(
                              server: servers[i],
                              busy: remoteMcpManager.isBusy(servers[i].id),
                              onTap: () =>
                                  _openServerDetail(context, servers[i].id),
                            ),
                          ],
                        ],
                      ),
                    ),
            ),
          ],
        );
      },
    );
  }
}

class _CuratedPresetRow extends StatelessWidget {
  const _CuratedPresetRow({
    required this.preset,
    required this.configured,
    required this.busy,
    required this.onTap,
  });

  final CuratedMcpPreset preset;
  final RemoteMcpServerConfig? configured;
  final bool busy;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final server = configured;
    final Widget status;
    if (busy) {
      status = const AppStatusIndicator(
        phase: AppStatusPhase.running,
        label: '同步中',
      );
    } else if (server != null && server.isConnected) {
      status = const AppBadge(label: '已连接', tone: AppBadgeTone.success);
    } else if (server != null) {
      status = const AppBadge(label: '已配置');
    } else {
      status = const AppBadge(label: '未配置');
    }

    final description = server != null
        ? (server.isConnected
            ? '${server.originPreview} · 已启用 ${server.enabledTools.length}/${server.discoveredTools.length} 个工具'
            : '${server.originPreview} · 未连接，点击管理配置')
        : '${preset.subtitle}${preset.freeTierNote}。';

    return AppItem(
      key: ValueKey('curated-mcp-preset-${preset.id}'),
      onTap: onTap,
      leading: _CuratedPresetEmblem(
        iconName: preset.iconName,
        connected: server?.isConnected == true,
      ),
      title: preset.name,
      status: status,
      description: description,
    );
  }
}

class _CuratedPresetEmblem extends StatelessWidget {
  const _CuratedPresetEmblem({
    required this.iconName,
    required this.connected,
  });

  final String iconName;
  final bool connected;

  IconData get _icon => switch (iconName) {
        'map_pin' => LucideIcons.mapPin,
        'compass' => LucideIcons.compass,
        _ => LucideIcons.map,
      };

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final color = connected ? spec.workflowSuccess : spec.semantic.state.info;
    return SizedBox.square(
      dimension: 44,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: Color.alphaBlend(color.withValues(alpha: .09), spec.paper),
          borderRadius: BorderRadius.circular(spec.core.radius.lg),
        ),
        child: Center(
          child: AppIcon(
            _icon,
            size: AppIconSize.lg,
            color: color,
          ),
        ),
      ),
    );
  }
}

class _RemoteMcpServerRow extends StatelessWidget {
  const _RemoteMcpServerRow({
    required this.server,
    required this.busy,
    required this.onTap,
  });

  final RemoteMcpServerConfig server;
  final bool busy;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final total = server.discoveredTools.length;
    final enabled = server.enabledTools.length;
    final toolSummary = server.isConnected
        ? '已启用 $enabled/$total 个工具'
        : (total > 0 ? '已缓存 $total 个工具' : '尚未发现工具');
    return AppItem(
      key: ValueKey('remote-mcp-entry-${server.id}'),
      onTap: onTap,
      leading: _RemoteMcpEmblem(connected: server.isConnected),
      title: server.name,
      status: busy
          ? const AppStatusIndicator(
              phase: AppStatusPhase.running,
              label: '同步中',
            )
          : Text(
              server.isConnected ? '已连接' : '未连接',
              style: context.uiType(
                12,
                color: server.isConnected
                    ? spec.workflowSuccess
                    : spec.secondaryText,
              ),
            ),
      description: '${server.originPreview} · $toolSummary',
    );
  }
}

class _RemoteMcpServerDetailPage extends StatefulWidget {
  const _RemoteMcpServerDetailPage({
    super.key,
    required this.manager,
    required this.serverId,
  });

  final RemoteMcpManager manager;
  final String serverId;

  @override
  State<_RemoteMcpServerDetailPage> createState() =>
      _RemoteMcpServerDetailPageState();
}

class _RemoteMcpServerDetailPageState
    extends State<_RemoteMcpServerDetailPage> {
  String? _notice;

  Future<void> _connect() async {
    setState(() => _notice = null);
    try {
      await widget.manager.connectServer(widget.serverId);
    } on RemoteMcpException catch (error) {
      if (!mounted) return;
      setState(() => _notice = _formatError(error));
    } catch (_) {
      if (!mounted) return;
      setState(() => _notice = '连接失败，请稍后重试。');
    }
  }

  Future<void> _disconnect() async {
    setState(() => _notice = null);
    try {
      await widget.manager.disconnectServer(widget.serverId);
    } catch (_) {
      if (!mounted) return;
      setState(() => _notice = '断开失败，请稍后重试。');
    }
  }

  void _edit(RemoteMcpServerConfig server) {
    if (ModalRoute.of(context)?.isCurrent != true) return;
    unawaited(Navigator.of(context).push<RemoteMcpServerConfig>(
      MaterialPageRoute(
        builder: (_) => RemoteMcpServerFormPage(
          manager: widget.manager,
          existing: server,
          preset: CuratedMcpPresets.matchServer(server),
        ),
      ),
    ));
  }

  Future<void> _confirmDelete(RemoteMcpServerConfig server) async {
    await showDialog<void>(
      context: context,
      builder: (_) => ConfirmDialog(
        title: '删除「${server.name}」？',
        content: '删除后会立即停止该服务进行中的调用，并清除本地保存的连接与密钥配置。',
        cancelText: '取消',
        confirmText: '删除服务',
        onConfirm: () {
          unawaited(_deleteAndPop());
        },
      ),
    );
  }

  Future<void> _deleteAndPop() async {
    try {
      await widget.manager.deleteServer(widget.serverId);
      if (!mounted) return;
      Navigator.of(context).pop();
    } catch (_) {
      if (!mounted) return;
      setState(() => _notice = '删除服务失败，请稍后重试。');
    }
  }

  String _authSummary(RemoteMcpServerConfig server) => server.authSummary;

  String _toolPermissionLabel(RemoteMcpToolDescriptor tool) {
    if (tool.isReadOnly) return '只读';
    if (tool.isDestructive) return '高风险 · 每次确认';
    return '需确认';
  }

  String _formatError(RemoteMcpException error) => switch (error.code) {
        'mcp_auth_failed' => '认证失败（HTTP 401/403），请编辑配置检查密钥。',
        'mcp_timeout' => '连接超时，请检查网络或服务可用性。',
        'mcp_protocol_error' => '服务端返回了不支持的 MCP 协议响应。',
        'mcp_response_too_large' => '服务端返回的工具目录体积超出限制。',
        _ => '未能连接服务（${error.code}），请稍后重试。',
      };

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final spacing = spec.core.spacing;

    return ListenableBuilder(
      listenable: widget.manager,
      builder: (context, _) {
        final server = widget.manager.findServer(widget.serverId);
        if (server == null) {
          return AppPageScaffold(
            title: '远程 MCP',
            headerStyle: AppPageHeaderStyle.nested,
            body: Center(
              child: Text(
                '该 MCP 服务已移除。',
                style:
                    context.uiText(AppTextRole.body, color: spec.secondaryText),
              ),
            ),
          );
        }
        final busy = widget.manager.isBusy(server.id);
        final statusLabel = busy
            ? '正在同步'
            : (server.isConnected ? '已连接' : '未连接');
        final statusColor = busy
            ? spec.secondaryText
            : (server.isConnected ? spec.workflowSuccess : spec.secondaryText);

        return AppPageScaffold(
          title: server.name,
          headerStyle: AppPageHeaderStyle.nested,
          body: ListView(
            padding: EdgeInsets.only(bottom: spacing.xl),
            children: [
              DecoratedBox(
                decoration: BoxDecoration(
                  color: Color.alphaBlend(
                    (server.isConnected
                            ? spec.workflowSuccess
                            : spec.semantic.state.info)
                        .withValues(alpha: .08),
                    spec.paper,
                  ),
                  borderRadius: BorderRadius.circular(spec.core.radius.lg),
                ),
                child: Padding(
                  padding: EdgeInsets.all(spacing.lg),
                  child: Row(
                    children: [
                      _RemoteMcpEmblem(
                        connected: server.isConnected,
                        prominent: true,
                      ),
                      SizedBox(width: spacing.md),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          spacing: spacing.xxs,
                          children: [
                            Text(
                              server.originPreview,
                              style: context.uiText(AppTextRole.rowTitle),
                            ),
                            Semantics(
                              liveRegion: true,
                              child: Row(
                                children: [
                                  if (busy) ...[
                                    const ActionMark(
                                      glyph: ActionGlyph.process,
                                      size: 16,
                                      running: true,
                                    ),
                                    SizedBox(width: spacing.xs),
                                  ],
                                  Flexible(
                                    child: Text(
                                      statusLabel,
                                      key: const ValueKey(
                                          'remote-mcp-detail-status'),
                                      style: context.uiType(13,
                                          color: statusColor),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              SizedBox(height: spacing.lg),
              AppSurface(
                padding: EdgeInsets.all(spacing.md),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: spacing.sm,
                  children: [
                    Text('连接与授权', style: context.sectionTitle),
                    Text(
                      '认证方式：${_authSummary(server)}',
                      style: context.uiText(
                        AppTextRole.caption,
                        color: spec.secondaryText,
                      ),
                    ),
                    Text(
                      '仅已启用的工具会暴露给当前本地对话；未标注只读的工具在调用前会请求确认。',
                      style: context.uiText(
                        AppTextRole.caption,
                        color: spec.secondaryText,
                      ),
                    ),
                    if (_notice case final notice?) AppAlert(message: notice),
                    Wrap(
                      spacing: spacing.sm,
                      runSpacing: spacing.xs,
                      children: [
                        if (server.isConnected) ...[
                          OutlinedButton(
                            key: const ValueKey('remote-mcp-refresh'),
                            onPressed: busy ? null : _connect,
                            child: const Text('刷新工具'),
                          ),
                          OutlinedButton(
                            key: const ValueKey('remote-mcp-disconnect'),
                            onPressed: busy ? null : _disconnect,
                            child: const Text('断开连接'),
                          ),
                        ] else
                          FilledButton(
                            key: const ValueKey('remote-mcp-connect'),
                            onPressed: busy ? null : _connect,
                            child: const Text('连接并发现工具'),
                          ),
                        OutlinedButton(
                          key: const ValueKey('remote-mcp-edit'),
                          onPressed: busy ? null : () => _edit(server),
                          child: const Text('编辑配置'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              SizedBox(height: spacing.lg),
              AppSectionGroup(
                title:
                    '已发现工具（${server.enabledTools.length}/${server.discoveredTools.length}）',
                showDividers: true,
                children: server.discoveredTools.isEmpty
                    ? [
                        Padding(
                          padding: EdgeInsets.symmetric(vertical: spacing.md),
                          child: Text(
                            '当前尚未发现可用工具，请先连接服务。',
                            style: context.uiText(
                              AppTextRole.body,
                              color: spec.secondaryText,
                            ),
                          ),
                        ),
                      ]
                    : [
                        for (final tool in server.discoveredTools)
                          AppSettingsRow.toggle(
                            key: ValueKey('remote-mcp-tool-${tool.name}'),
                            title: tool.displayTitle,
                            description: [
                              _toolPermissionLabel(tool),
                              if (tool.displayTitle != tool.name) tool.name,
                              if (tool.description != null &&
                                  tool.description!.isNotEmpty)
                                tool.description!,
                            ].join(' · '),
                            trailing: AppCompactSwitch(
                              value: tool.enabled,
                              onChanged: busy
                                  ? null
                                  : (value) => unawaited(
                                        widget.manager.setToolEnabled(
                                          server.id,
                                          tool.name,
                                          value,
                                        ),
                                      ),
                            ),
                          ),
                      ],
              ),
              SizedBox(height: spacing.lg),
              OutlinedButton(
                key: const ValueKey('remote-mcp-delete'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: spec.semantic.state.error,
                  side: BorderSide(color: spec.semantic.state.error),
                ),
                onPressed: busy ? null : () => _confirmDelete(server),
                child: const Text('删除服务'),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _RemoteMcpEmblem extends StatelessWidget {
  const _RemoteMcpEmblem({
    required this.connected,
    this.prominent = false,
  });

  final bool connected;
  final bool prominent;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final color = connected ? spec.workflowSuccess : spec.semantic.state.info;
    return SizedBox.square(
      dimension: prominent ? 48 : 44,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: prominent
              ? color
              : Color.alphaBlend(color.withValues(alpha: .09), spec.paper),
          borderRadius: BorderRadius.circular(spec.core.radius.lg),
        ),
        child: Center(
          child: AppIcon(
            LucideIcons.plug,
            size: prominent ? AppIconSize.xl : AppIconSize.lg,
            color: prominent ? spec.paper : color,
          ),
        ),
      ),
    );
  }
}
