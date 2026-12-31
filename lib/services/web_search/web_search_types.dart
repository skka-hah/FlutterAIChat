/// Structured topic hint for web search providers and domain routing.
enum WebSearchTopic {
  general('general'),
  news('news'),
  academic('academic'),
  code('code');

  const WebSearchTopic(this.wireValue);

  final String wireValue;

  static WebSearchTopic? tryParse(Object? raw) {
    if (raw is! String) return null;
    final normalized = raw.trim().toLowerCase();
    for (final value in values) {
      if (value.wireValue == normalized) return value;
    }
    return null;
  }
}

/// Relative publication recency window supported across search providers.
enum WebSearchTimeRange {
  day('day', Duration(days: 1)),
  week('week', Duration(days: 7)),
  month('month', Duration(days: 30)),
  year('year', Duration(days: 365));

  const WebSearchTimeRange(this.wireValue, this.lookback);

  final String wireValue;
  final Duration lookback;

  static WebSearchTimeRange? tryParse(Object? raw) {
    if (raw is! String) return null;
    final normalized = raw.trim().toLowerCase();
    for (final value in values) {
      if (value.wireValue == normalized) return value;
    }
    return null;
  }
}

/// Optional structured filters forwarded from `web_search` to provider adapters.
class WebSearchOptions {
  const WebSearchOptions({
    this.topic,
    this.timeRange,
    this.includeDomains = const [],
    this.excludeDomains = const [],
  });

  static const int maxDomains = 5;

  final WebSearchTopic? topic;
  final WebSearchTimeRange? timeRange;
  final List<String> includeDomains;
  final List<String> excludeDomains;

  bool get isEmpty =>
      topic == null &&
      timeRange == null &&
      includeDomains.isEmpty &&
      excludeDomains.isEmpty;

  /// Canonical string suitable for cache keys.
  String get cacheKey {
    if (isEmpty) return '';
    final include = [...includeDomains]..sort();
    final exclude = [...excludeDomains]..sort();
    return [
      if (topic != null) 't=${topic!.wireValue}',
      if (timeRange != null) 'r=${timeRange!.wireValue}',
      if (include.isNotEmpty) 'in=${include.join(",")}',
      if (exclude.isNotEmpty) 'ex=${exclude.join(",")}',
    ].join('|');
  }

  /// Appends standard `site:` / `-site:` operators for engines without native
  /// domain filter parameters.
  String applyDomainOperatorsToQuery(String query) {
    final trimmed = query.trim();
    if (includeDomains.isEmpty && excludeDomains.isEmpty) {
      return trimmed;
    }
    final parts = <String>[trimmed];
    if (includeDomains.length == 1) {
      parts.add('site:${includeDomains.first}');
    } else if (includeDomains.length > 1) {
      parts.add('(${includeDomains.map((d) => 'site:$d').join(' OR ')})');
    }
    for (final domain in excludeDomains) {
      parts.add('-site:$domain');
    }
    return parts.join(' ');
  }
}

/// Built-in web search provider identifiers and static capabilities.
enum WebSearchProviderId {
  exa(
    id: 'exa',
    displayName: 'Exa',
    shortDescription: '语义检索、学术论文与新闻分类、精准摘录',
    defaultBaseUrl: 'https://api.exa.ai/search',
    apiKeyConfigKey: 'web_search.exa_api_key',
    baseUrlConfigKey: 'web_search.exa_base_url',
    requiresApiKey: true,
    requiresBaseUrl: false,
    supportsText: true,
    supportsImageDescriptions: false,
    isGeneral: true,
  ),
  tavily(
    id: 'tavily',
    displayName: 'Tavily',
    shortDescription: '通用 AI 搜索，支持带描述图搜',
    defaultBaseUrl: 'https://api.tavily.com/search',
    apiKeyConfigKey: 'web_search.tavily_api_key',
    baseUrlConfigKey: 'web_search.tavily_base_url',
    requiresApiKey: true,
    requiresBaseUrl: false,
    supportsText: true,
    supportsImageDescriptions: true,
    isGeneral: true,
  ),
  brave(
    id: 'brave',
    displayName: 'Brave Search',
    shortDescription: '独立索引，通用网页与近期资讯覆盖均衡',
    defaultBaseUrl: 'https://api.search.brave.com/res/v1/web/search',
    apiKeyConfigKey: 'web_search.brave_api_key',
    baseUrlConfigKey: 'web_search.brave_base_url',
    requiresApiKey: true,
    requiresBaseUrl: false,
    supportsText: true,
    supportsImageDescriptions: false,
    isGeneral: true,
  ),
  serper(
    id: 'serper',
    displayName: 'Serper',
    shortDescription: 'Google 搜索结果，中文与长尾覆盖强',
    defaultBaseUrl: 'https://google.serper.dev/search',
    apiKeyConfigKey: 'web_search.serper_api_key',
    baseUrlConfigKey: 'web_search.serper_base_url',
    requiresApiKey: true,
    requiresBaseUrl: false,
    supportsText: true,
    supportsImageDescriptions: false,
    isGeneral: true,
  ),
  searxng(
    id: 'searxng',
    displayName: 'SearXNG',
    shortDescription: '自托管元搜索引擎，无第三方额度限制',
    defaultBaseUrl: '',
    apiKeyConfigKey: 'web_search.searxng_api_key',
    baseUrlConfigKey: 'web_search.searxng_base_url',
    requiresApiKey: false,
    requiresBaseUrl: true,
    supportsText: true,
    supportsImageDescriptions: false,
    isGeneral: true,
  ),
  openalex(
    id: 'openalex',
    displayName: 'OpenAlex',
    shortDescription: '开放学术论文库，免密钥检索摘要与引用信息',
    defaultBaseUrl: 'https://api.openalex.org/works',
    apiKeyConfigKey: '',
    baseUrlConfigKey: 'web_search.openalex_base_url',
    requiresApiKey: false,
    requiresBaseUrl: false,
    supportsText: true,
    supportsImageDescriptions: false,
    isGeneral: false,
  ),
  wikimedia(
    id: 'wikimedia',
    displayName: 'Wikimedia Commons',
    shortDescription: '开放图库，免密钥提供带说明的公开图片',
    defaultBaseUrl: 'https://commons.wikimedia.org/w/api.php',
    apiKeyConfigKey: '',
    baseUrlConfigKey: 'web_search.wikimedia_base_url',
    requiresApiKey: false,
    requiresBaseUrl: false,
    supportsText: false,
    supportsImageDescriptions: true,
    isGeneral: false,
  );

  const WebSearchProviderId({
    required this.id,
    required this.displayName,
    required this.shortDescription,
    required this.defaultBaseUrl,
    required this.apiKeyConfigKey,
    required this.baseUrlConfigKey,
    required this.requiresApiKey,
    required this.requiresBaseUrl,
    required this.supportsText,
    required this.supportsImageDescriptions,
    required this.isGeneral,
  });

  final String id;
  final String displayName;
  final String shortDescription;
  final String defaultBaseUrl;
  final String apiKeyConfigKey;
  final String baseUrlConfigKey;
  final bool requiresApiKey;
  final bool requiresBaseUrl;
  final bool supportsText;
  final bool supportsImageDescriptions;
  final bool isGeneral;

  static const List<WebSearchProviderId> generalProviders = [
    WebSearchProviderId.exa,
    WebSearchProviderId.tavily,
    WebSearchProviderId.brave,
    WebSearchProviderId.serper,
    WebSearchProviderId.searxng,
  ];

  static WebSearchProviderId? tryParse(String? raw) {
    final normalized = raw?.trim().toLowerCase();
    if (normalized == null || normalized.isEmpty) return null;
    for (final value in values) {
      if (value.id == normalized) return value;
    }
    return null;
  }
}

/// Resolved credential and endpoint configuration for one provider.
class WebSearchProviderConfig {
  const WebSearchProviderConfig({
    required this.provider,
    this.apiKey,
    this.baseUrl,
    this.enabled = true,
  });

  final WebSearchProviderId provider;
  final String? apiKey;
  final String? baseUrl;
  final bool enabled;

  bool get hasApiKey => apiKey != null && apiKey!.trim().isNotEmpty;

  bool get hasCustomBaseUrl => baseUrl != null && baseUrl!.trim().isNotEmpty;

  String get effectiveBaseUrl =>
      hasCustomBaseUrl ? baseUrl!.trim() : provider.defaultBaseUrl;

  /// Safe host-only display label for settings summaries. Never exposes secrets.
  String? get baseUrlHost {
    final uri = Uri.tryParse(effectiveBaseUrl);
    if (uri == null || uri.host.trim().isEmpty) return null;
    return uri.host.trim();
  }

  /// Whether this provider has the minimum required configuration to run.
  bool get isConfigured {
    if (!enabled) return false;
    if (provider.requiresApiKey && !hasApiKey) return false;
    if (provider.requiresBaseUrl && !_hasValidHttpUrl(baseUrl)) return false;
    if (hasCustomBaseUrl && !_hasValidHttpUrl(baseUrl)) return false;
    return true;
  }

  static bool _hasValidHttpUrl(String? raw) {
    final trimmed = raw?.trim();
    if (trimmed == null || trimmed.isEmpty) return false;
    final uri = Uri.tryParse(trimmed);
    return uri != null &&
        (uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.host.trim().isNotEmpty;
  }
}
