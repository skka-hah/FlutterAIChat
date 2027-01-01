import '../../models/mcp/remote_mcp_server.dart';

/// Category grouping for curated real-world remote MCP server presets.
enum CuratedMcpCategory {
  mapAndTravel('地图与出行');

  const CuratedMcpCategory(this.label);

  final String label;
}

/// Metadata template for a curated remote Streamable HTTP MCP server.
///
/// Presets never embed real API keys or private credentials; users supply their
/// own free or personal credentials in the configuration form.
class CuratedMcpPreset {
  const CuratedMcpPreset({
    required this.id,
    required this.name,
    required this.subtitle,
    required this.category,
    required this.providerLabel,
    required this.endpointUrl,
    required this.authMode,
    this.authQueryParamName,
    this.authHeaderName,
    required this.secretLabel,
    required this.setupHint,
    required this.freeTierNote,
    required this.iconName,
    this.defaultCoordSystem,
  });

  final String id;
  final String name;
  final String subtitle;
  final CuratedMcpCategory category;
  final String providerLabel;
  final String endpointUrl;
  final RemoteMcpAuthMode authMode;
  final String? authQueryParamName;
  final String? authHeaderName;
  final String secretLabel;
  final String setupHint;
  final String freeTierNote;
  final String iconName;
  final String? defaultCoordSystem;

  /// Safe origin-only preview (`scheme://host[:port]`) for UI and matching.
  String get originPreview =>
      RemoteMcpServerConfig.originPreviewForUrl(endpointUrl);

  /// Whether [server] targets this curated preset's endpoint.
  bool matchesServer(RemoteMcpServerConfig server) {
    if (originPreview != server.originPreview) return false;
    final presetUri = Uri.tryParse(endpointUrl.trim());
    final serverUri = Uri.tryParse(server.endpointUrl.trim());
    if (presetUri == null || serverUri == null) return true;
    return _normalizePath(presetUri.path) == _normalizePath(serverUri.path);
  }

  static String _normalizePath(String path) {
    final trimmed = path.trim();
    if (trimmed.isEmpty || trimmed == '/') return '/';
    return trimmed.endsWith('/')
        ? trimmed.substring(0, trimmed.length - 1)
        : trimmed;
  }
}

/// Curated catalog of high-value real-world remote MCP service presets.
class CuratedMcpPresets {
  CuratedMcpPresets._();

  static const CuratedMcpPreset amap = CuratedMcpPreset(
    id: 'amap_mcp',
    name: '高德地图 MCP',
    subtitle: '查询周边地点、天气与步行/公交/驾车路线（GCJ-02）。',
    category: CuratedMcpCategory.mapAndTravel,
    providerLabel: '高德开放平台',
    endpointUrl: 'https://mcp.amap.com/mcp',
    authMode: RemoteMcpAuthMode.queryParam,
    authQueryParamName: 'key',
    secretLabel: '高德 Web 服务 Key',
    setupHint:
        '前往高德开放平台控制台创建应用并添加「Web 服务」类型 Key，粘贴到下方即可连接；密钥仅保存在本机并在单次请求时附带。',
    freeTierNote: '支持高德开放平台个人免费 Web 服务额度',
    iconName: 'map_pin',
    defaultCoordSystem: 'gcj02',
  );

  static const CuratedMcpPreset baiduMap = CuratedMcpPreset(
    id: 'baidu_map_mcp',
    name: '百度地图 MCP',
    subtitle: '查询地点检索、地理编码、天气与出行路线（BD-09）。',
    category: CuratedMcpCategory.mapAndTravel,
    providerLabel: '百度地图开放平台',
    endpointUrl: 'https://mcp.map.baidu.com/mcp',
    authMode: RemoteMcpAuthMode.queryParam,
    authQueryParamName: 'ak',
    secretLabel: '百度地图服务端 AK',
    setupHint:
        '前往百度地图开放平台控制台创建「服务端」应用并获取 AK，粘贴到下方即可连接；密钥仅保存在本机并在单次请求时附带。',
    freeTierNote: '支持百度地图开放平台个人免费 AK 额度',
    iconName: 'compass',
    defaultCoordSystem: 'bd09',
  );

  static const List<CuratedMcpPreset> all = <CuratedMcpPreset>[
    amap,
    baiduMap,
  ];

  /// Looks up a curated preset by [id].
  static CuratedMcpPreset? findById(String id) {
    for (final preset in all) {
      if (preset.id == id) return preset;
    }
    return null;
  }

  /// Finds an already-configured server matching [preset], if any.
  static RemoteMcpServerConfig? findConfiguredServer(
    CuratedMcpPreset preset,
    Iterable<RemoteMcpServerConfig> servers,
  ) {
    for (final server in servers) {
      if (preset.matchesServer(server)) return server;
    }
    return null;
  }

  /// Finds the curated preset matching [server], if any.
  static CuratedMcpPreset? matchServer(RemoteMcpServerConfig server) {
    for (final preset in all) {
      if (preset.matchesServer(server)) return preset;
    }
    return null;
  }
}
