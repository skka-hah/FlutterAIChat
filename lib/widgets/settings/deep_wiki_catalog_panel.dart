import 'dart:async';

import 'package:flutter/material.dart';

import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import '../animations/action_mark.dart';
import '../shared/app_surface.dart';
import 'immersive_settings_scaffold.dart';

const _purpose = '查询公开 GitHub 仓库的文档目录。';
const _detailPurpose = '查询公开仓库的文档目录';

/// The curated MCP directory. Opening DeepWiki does not enable its connection.
class DeepWikiCatalogPanel extends StatefulWidget {
  const DeepWikiCatalogPanel({
    super.key,
    required this.loadConnected,
    required this.onConnect,
    required this.onDisconnect,
  });

  /// Reads the saved connection state without starting a query.
  final Future<bool> Function() loadConnected;

  /// Enables the service after a tap on its detail page.
  final Future<void> Function() onConnect;

  /// Disables the service after a tap on its detail page.
  final Future<void> Function() onDisconnect;

  @override
  State<DeepWikiCatalogPanel> createState() => _DeepWikiCatalogPanelState();
}

class _DeepWikiCatalogPanelState extends State<DeepWikiCatalogPanel> {
  late final _connection = _ConnectionStatus(
    loadConnected: widget.loadConnected,
    onConnect: widget.onConnect,
    onDisconnect: widget.onDisconnect,
  );

  @override
  void initState() {
    super.initState();
    unawaited(_connection.load());
  }

  @override
  void dispose() {
    _connection.dispose();
    super.dispose();
  }

  void _openDetail() {
    if (ModalRoute.of(context)?.isCurrent != true) return;
    unawaited(Navigator.of(context).push<void>(MaterialPageRoute(
      builder: (_) => _DeepWikiDetailPage(
        key: const ValueKey('deep-wiki-catalog-detail'),
        connection: _connection,
      ),
    )));
  }

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final spacing = spec.core.spacing;
    return ListView(
      key: const PageStorageKey('deep-wiki-catalog'),
      padding:
          EdgeInsets.fromLTRB(spacing.lg, spacing.xxs, spacing.lg, spacing.lg),
      children: [
        Material(
          color: spec.paper,
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(spec.core.radius.lg),
            side: BorderSide(color: spec.divider),
          ),
          child: ListenableBuilder(
            listenable: _connection,
            builder: (context, _) => InkWell(
              key: const ValueKey('deep-wiki-entry'),
              onTap: _openDetail,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 64),
                child: Padding(
                  padding: EdgeInsets.symmetric(
                      horizontal: spacing.lg, vertical: spacing.sm),
                  child: Row(
                    children: [
                      const _DeepWikiEmblem(),
                      SizedBox(width: spacing.sm),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Wrap(
                              spacing: spacing.sm,
                              runSpacing: spacing.xxs,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text('DeepWiki',
                                    style: context.uiType(15,
                                        weight: FontWeight.w600)),
                                Text(_connection.status,
                                    style: context.uiType(12,
                                        color:
                                            _connection.statusColor(context))),
                              ],
                            ),
                            SizedBox(height: spacing.xxs),
                            Text(_purpose,
                                style: context.uiType(13,
                                    color: spec.secondaryText)),
                          ],
                        ),
                      ),
                      SizedBox(width: spacing.xs),
                      Icon(Icons.chevron_right_rounded,
                          size: 18, color: spec.secondaryText),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _DeepWikiDetailPage extends StatelessWidget {
  const _DeepWikiDetailPage({super.key, required this.connection});

  final _ConnectionStatus connection;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final spacing = spec.core.spacing;
    return ImmersiveSettingsScaffold(
      title: 'DeepWiki',
      headerStyle: SettingsHeaderStyle.nested,
      body: ListenableBuilder(
        listenable: connection,
        builder: (context, _) => ListView(
          padding: EdgeInsets.only(bottom: spacing.lg),
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                color: Color.alphaBlend(
                    spec.semantic.state.info.withValues(alpha: .1), spec.paper),
                borderRadius: BorderRadius.circular(spec.core.radius.lg),
              ),
              child: Padding(
                padding: EdgeInsets.all(spacing.lg),
                child: Row(
                  children: [
                    const _DeepWikiEmblem(prominent: true),
                    SizedBox(width: spacing.md),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(_detailPurpose,
                              style:
                                  context.uiType(17, weight: FontWeight.w600)),
                          SizedBox(height: spacing.xxs),
                          Semantics(
                            liveRegion: true,
                            child: Row(
                              children: [
                                if (connection.busy) ...[
                                  const ActionMark(
                                      glyph: ActionGlyph.process,
                                      size: 18,
                                      running: true),
                                  SizedBox(width: spacing.xs),
                                ],
                                Flexible(
                                  child: Text(
                                    connection.status,
                                    key: const ValueKey(
                                        'deep-wiki-connection-status'),
                                    style: context.uiType(13,
                                        color: connection.statusColor(context)),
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
                children: [
                  Semantics(
                    container: true,
                    header: true,
                    child: Text('查询使用的数据', style: context.sectionTitle),
                  ),
                  SizedBox(height: spacing.xs),
                  Text('连接时验证服务，查询时发送仓库名。',
                      style: context.uiType(13, color: spec.secondaryText)),
                  SizedBox(height: spacing.md),
                  for (final (recipient, purpose) in const [
                    ('GitHub', '核实仓库是否公开'),
                    ('DeepWiki', '接收已核实的公开仓库名称'),
                  ])
                    Padding(
                      padding: EdgeInsets.only(bottom: spacing.xs),
                      child: Wrap(
                        spacing: spacing.sm,
                        runSpacing: spacing.xxs,
                        children: [
                          Text(recipient,
                              style:
                                  context.uiType(14, weight: FontWeight.w600)),
                          Text(purpose,
                              style: context.uiType(14,
                                  color: spec.secondaryText)),
                        ],
                      ),
                    ),
                  if (connection.notice case final notice?) ...[
                    SizedBox(height: spacing.sm),
                    Semantics(
                      liveRegion: true,
                      child: Text(notice,
                          style: context.uiType(13,
                              color: spec.semantic.state.error)),
                    ),
                  ],
                  if (connection.connected != null || !connection.busy) ...[
                    SizedBox(height: spacing.sm),
                    _connectionAction(),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _connectionAction() {
    final onConnect = connection.busy ? null : () => connection.change(true);
    final onDisconnect =
        connection.busy ? null : () => connection.change(false);
    return switch ((
      connection.connected,
      connection.failedConnection,
      connection.pendingConnection
    )) {
      (true, _, _) || (false, false, _) || (false, _, false) => OutlinedButton(
          key: const ValueKey('deep-wiki-disconnect'),
          onPressed: onDisconnect,
          child: Text(connection.failedConnection == false ? '重试断开' : '断开'),
        ),
      (false, _, _) => FilledButton(
          key: const ValueKey('deep-wiki-connect'),
          onPressed: onConnect,
          child: Text(connection.failedConnection == true ? '重试连接' : '连接'),
        ),
      (null, _, _) => TextButton(
          key: const ValueKey('deep-wiki-retry-status'),
          onPressed: connection.load,
          child: const Text('重试读取状态'),
        ),
    };
  }
}

class _DeepWikiEmblem extends StatelessWidget {
  const _DeepWikiEmblem({this.prominent = false});

  final bool prominent;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final color = spec.semantic.state.info;
    return SizedBox.square(
      dimension: prominent ? 48 : 44,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: prominent
              ? color
              : Color.alphaBlend(color.withValues(alpha: .09), spec.paper),
          borderRadius: BorderRadius.circular(spec.core.radius.lg),
        ),
        child: Icon(Icons.menu_book_outlined,
            size: prominent ? 24 : 21, color: prominent ? spec.paper : color),
      ),
    );
  }
}

/// Keeps live state shared by the directory and detail while either is visible.
class _ConnectionStatus extends ChangeNotifier {
  _ConnectionStatus({
    required Future<bool> Function() loadConnected,
    required Future<void> Function() onConnect,
    required Future<void> Function() onDisconnect,
  })  : _loadConnected = loadConnected,
        _onConnect = onConnect,
        _onDisconnect = onDisconnect;

  final Future<bool> Function() _loadConnected;
  final Future<void> Function() _onConnect;
  final Future<void> Function() _onDisconnect;
  bool? connected;
  bool? pendingConnection;
  bool? failedConnection;
  bool _loading = false;
  bool _disposed = false;

  bool get busy => _loading || pendingConnection != null;

  Future<bool?> _read() async {
    try {
      return await _loadConnected();
    } catch (_) {
      return null;
    }
  }

  void _applyState(bool? current) {
    connected = current;
    // A failed disconnect can already block this process while the saved
    // preference still needs clearing. Clearing it requires another action.
    if (failedConnection == true && current == true) failedConnection = null;
  }

  Future<void> load() async {
    if (_disposed || busy) return;
    _loading = true;
    notifyListeners();
    final current = await _read();
    if (_disposed) return;
    _applyState(current);
    _loading = false;
    notifyListeners();
  }

  Future<void> change(bool connect) async {
    final retryDisconnect = !connect && failedConnection == false;
    if (_disposed ||
        busy ||
        connected == null ||
        (connected == connect && !retryDisconnect)) {
      return;
    }
    pendingConnection = connect;
    failedConnection = null;
    notifyListeners();
    var failed = false;
    try {
      await (connect ? _onConnect() : _onDisconnect());
    } catch (_) {
      failed = true;
    }
    if (_disposed) return;
    final current = await _read();
    if (_disposed) return;
    if (failed) failedConnection = connect;
    _applyState(current);
    pendingConnection = null;
    notifyListeners();
  }

  String get status => switch (pendingConnection) {
        true => '正在连接',
        false => '正在断开',
        null when _loading => '正在读取状态',
        null => switch (connected) {
            true => '已连接',
            false when failedConnection == false => '断开待保存',
            false => '未连接',
            null => '状态未知',
          },
      };

  String? get notice => busy
      ? null
      : switch ((connected, failedConnection)) {
          (null, _) => '暂时无法读取连接状态。',
          (_, true) => '未能连接 DeepWiki，请重试。',
          (false, false) => '已停止当前查询，断开设置未能保存。',
          (_, false) => '未能断开 DeepWiki，请重试。',
          _ => null,
        };

  Color statusColor(BuildContext context) {
    final spec = context.appThemeSpec;
    if (busy) return spec.secondaryText;
    if (failedConnection == false) return spec.workflowWarning;
    return connected == true ? spec.workflowSuccess : spec.secondaryText;
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
