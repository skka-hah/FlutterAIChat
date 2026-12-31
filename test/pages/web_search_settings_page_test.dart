import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/pages/web_search_settings_page.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/web_search/web_search_config_resolver.dart';
import 'package:ai_chat/services/web_search/web_search_types.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late AppSettingsRepository repository;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    repository = AppSettingsRepository(
      prefs,
      localDefaultsLoader: () async => null,
    );
  });

  Widget buildApp({
    Future<ToolResult> Function(WebSearchProviderConfig config)? testProvider,
  }) {
    return MaterialApp(
      theme: AppTheme.light(),
      home: WebSearchSettingsPage(
        repository: repository,
        testProvider: testProvider,
      ),
    );
  }

  testWidgets('configures Exa, tests connection, saves, and masks API key',
      (tester) async {
    WebSearchProviderConfig? testedConfig;
    await tester.pumpWidget(buildApp(
      testProvider: (config) async {
        testedConfig = config;
        return const ToolResult(
          toolName: 'web_search',
          status: ToolExecutionStatus.success,
          data: {'provider': 'exa', 'results': []},
        );
      },
    ));
    await tester.pumpAndSettle();

    expect(find.text('Exa'), findsOneWidget);
    expect(find.text('Tavily'), findsOneWidget);
    expect(find.text('SearXNG'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('web-search-provider-exa')));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('web-search-apikey-exa')),
      'exa-super-secret-token',
    );
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('web-search-test-button')));
    await tester.pumpAndSettle();
    expect(testedConfig?.provider, WebSearchProviderId.exa);
    expect(testedConfig?.apiKey, 'exa-super-secret-token');
    expect(find.text('连接正常，可以执行搜索。'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('web-search-save-button')));
    await tester.pumpAndSettle();

    // Overview shows Exa as primary and never leaks the raw secret.
    expect(find.textContaining('exa-super-secret-token'), findsNothing);
    expect(find.text('默认'), findsOneWidget);

    final stored = await repository.getAdditionalConfig();
    expect(stored['web_search.provider'], 'exa');
    expect(stored['web_search.exa_api_key'], 'exa-super-secret-token');
  });

  testWidgets('toggles failover, OpenAlex, and Wikimedia Commons persistence',
      (tester) async {
    await tester.pumpWidget(buildApp());
    await tester.pumpAndSettle();

    // Vertical zero-key enhancers start enabled by default.
    final initial = const WebSearchConfigResolver()
        .resolve(await repository.getAdditionalConfig());
    expect(initial.openAlexEnabled, isTrue);
    expect(initial.wikimediaImagesEnabled, isTrue);

    await tester.tap(
      find.byKey(const ValueKey('web-search-auto-fallback-switch')),
    );
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('web-search-wikimedia-switch')),
      200,
    );
    await tester.tap(find.byKey(const ValueKey('web-search-openalex-switch')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('web-search-wikimedia-switch')));
    await tester.pumpAndSettle();

    final config = const WebSearchConfigResolver()
        .resolve(await repository.getAdditionalConfig());
    expect(config.autoFallback, isFalse);
    expect(config.openAlexEnabled, isFalse);
    expect(config.wikimediaImagesEnabled, isFalse);
    expect(config.hasConfiguredImageSearch, isFalse);
  });

  testWidgets('validates SearXNG URL and shows host preview after saving',
      (tester) async {
    await tester.pumpWidget(buildApp());
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('web-search-provider-searxng')),
      200,
    );
    await tester.tap(find.byKey(const ValueKey('web-search-provider-searxng')));
    await tester.pumpAndSettle();

    // Saving without URL shows validation error.
    await tester.tap(find.byKey(const ValueKey('web-search-save-button')));
    await tester.pumpAndSettle();
    expect(find.textContaining('自托管实例地址'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('web-search-baseurl-searxng')),
      'https://search.myhost.example/search',
    );
    await tester.tap(find.byKey(const ValueKey('web-search-save-button')));
    await tester.pumpAndSettle();

    expect(find.textContaining('search.myhost.example'), findsOneWidget);
    final stored = await repository.getAdditionalConfig();
    expect(
      stored['web_search.searxng_base_url'],
      'https://search.myhost.example/search',
    );
  });
}
