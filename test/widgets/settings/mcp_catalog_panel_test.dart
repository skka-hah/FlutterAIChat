import 'dart:convert';

import 'package:ai_chat/models/mcp/remote_mcp_server.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/mcp/curated_mcp_presets.dart';
import 'package:ai_chat/services/mcp/remote_mcp_client.dart';
import 'package:ai_chat/services/mcp/remote_mcp_manager.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/settings/mcp_catalog_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets(
      'adds a remote MCP server, hides secret, toggles tools, disconnects, and deletes via confirm dialog',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final settings =
        AppSettingsRepository(prefs, localDefaultsLoader: () async => null);
    final methods = <String>[];
    final manager = RemoteMcpManager(
      settings: settings,
      createClient: ({required endpoint, required authHeaders}) =>
          RemoteMcpClient(
        endpoint: endpoint,
        authHeaders: authHeaders,
        client: _stubMcpHttpClient(methods),
      ),
    );
    addTearDown(manager.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: McpCatalogPanel(
            loadDeepWikiConnected: () async => false,
            onConnectDeepWiki: () async {},
            onDisconnectDeepWiki: () async {},
            remoteMcpManager: manager,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('deep-wiki-entry')), findsOneWidget);
    expect(find.byKey(const ValueKey('mcp-add-server-empty-button')),
        findsOneWidget);

    // Open add server form.
    await tester.tap(find.byKey(const ValueKey('mcp-add-server-empty-button')));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('mcp-form-name')),
      'My Workspace MCP',
    );
    await tester.enterText(
      find.byKey(const ValueKey('mcp-form-url')),
      'https://mcp.workspace.example/api/v1?hidden=query',
    );
    await tester.tap(find.text('Bearer'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('mcp-form-secret')),
      'top-secret-bearer-token',
    );

    final submit = find.byKey(const ValueKey('mcp-form-submit'));
    await tester.ensureVisible(submit);
    await tester.pumpAndSettle();
    await tester.tap(submit);
    for (var i = 0; i < 10 && manager.servers.isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    await tester.pumpAndSettle();

    // Back on catalog: origin-only preview is shown, secret never appears.
    expect(methods, ['initialize', 'notifications/initialized', 'tools/list']);
    expect(manager.servers, hasLength(1));
    final server = manager.servers.single;
    expect(find.text('My Workspace MCP'), findsOneWidget);
    expect(find.textContaining('https://mcp.workspace.example'), findsOneWidget);
    expect(find.textContaining('top-secret-bearer-token'), findsNothing);
    expect(find.textContaining('hidden=query'), findsNothing);

    // Open server detail page.
    await tester.tap(find.byKey(ValueKey('remote-mcp-entry-${server.id}')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('remote-mcp-detail-status')),
        findsOneWidget);
    expect(find.text('已连接'), findsOneWidget);
    expect(find.text('Search Docs'), findsOneWidget);
    expect(find.text('Create Note'), findsOneWidget);
    expect(find.textContaining('top-secret-bearer-token'), findsNothing);

    // Toggle one discovered tool off.
    final toggleRow = find.byKey(const ValueKey('remote-mcp-tool-create_note'));
    await tester.ensureVisible(toggleRow);
    await tester.pumpAndSettle();
    await tester.tap(toggleRow);
    await tester.pumpAndSettle();
    final updated = manager.findServer(server.id)!;
    expect(
      updated.discoveredTools.firstWhere((t) => t.name == 'create_note').enabled,
      isFalse,
    );

    // Disconnect server.
    final disconnectButton = find.byKey(const ValueKey('remote-mcp-disconnect'));
    await tester.ensureVisible(disconnectButton);
    await tester.pumpAndSettle();
    await tester.tap(disconnectButton);
    await tester.pumpAndSettle();
    expect(manager.findServer(server.id)!.isConnected, isFalse);

    // Delete server through ConfirmDialog: cancel first, then confirm.
    final deleteButton = find.byKey(const ValueKey('remote-mcp-delete'));
    await tester.ensureVisible(deleteButton);
    await tester.pumpAndSettle();
    await tester.tap(deleteButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(manager.servers, hasLength(1));

    await tester.ensureVisible(deleteButton);
    await tester.pumpAndSettle();
    await tester.tap(deleteButton);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '删除服务'));
    await tester.pumpAndSettle();
    expect(manager.servers, isEmpty);
    expect(find.byKey(const ValueKey('mcp-add-server-empty-button')),
        findsOneWidget);
  });

  testWidgets(
      'prefills curated map preset form with queryParam auth and routes configured preset directly to detail',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final settings =
        AppSettingsRepository(prefs, localDefaultsLoader: () async => null);
    final methods = <String>[];
    final seenUris = <Uri>[];
    final manager = RemoteMcpManager(
      settings: settings,
      createClientWithAuth: ({
        required endpoint,
        required authHeaders,
        required authQueryParams,
      }) =>
          RemoteMcpClient(
        endpoint: endpoint,
        authHeaders: authHeaders,
        authQueryParams: authQueryParams,
        client: _stubMcpHttpClient(methods, onRequest: (req) {
          seenUris.add(req.url);
        }),
      ),
    );
    addTearDown(manager.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: McpCatalogPanel(
            loadDeepWikiConnected: () async => false,
            onConnectDeepWiki: () async {},
            onDisconnectDeepWiki: () async {},
            remoteMcpManager: manager,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Curated section shows DeepWiki alongside Amap and Baidu Map presets.
    expect(find.byKey(const ValueKey('deep-wiki-entry')), findsOneWidget);
    final amapEntry = find.byKey(const ValueKey('curated-mcp-preset-amap_mcp'));
    final baiduEntry =
        find.byKey(const ValueKey('curated-mcp-preset-baidu_map_mcp'));
    expect(amapEntry, findsOneWidget);
    expect(baiduEntry, findsOneWidget);
    expect(find.text('未配置'), findsNWidgets(2));

    // Tapping unconfigured Amap preset opens prefilled queryParam form.
    await tester.tap(amapEntry);
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('mcp-form-preset-hint-amap_mcp')),
      findsOneWidget,
    );
    expect(find.text(CuratedMcpPresets.amap.secretLabel), findsOneWidget);
    expect(find.text(CuratedMcpPresets.amap.setupHint), findsOneWidget);

    final nameField = tester.widget<TextFormField>(
      find.byKey(const ValueKey('mcp-form-name')),
    );
    final urlField = tester.widget<TextFormField>(
      find.byKey(const ValueKey('mcp-form-url')),
    );
    final queryParamField = tester.widget<TextFormField>(
      find.byKey(const ValueKey('mcp-form-query-param-name')),
    );
    expect(nameField.controller?.text, CuratedMcpPresets.amap.name);
    expect(urlField.controller?.text, CuratedMcpPresets.amap.endpointUrl);
    expect(queryParamField.controller?.text, 'key');

    // Enter secret and submit.
    const amapKey = 'test-amap-secret-key-42';
    final secretField = find.byKey(const ValueKey('mcp-form-secret'));
    await tester.ensureVisible(secretField);
    await tester.pumpAndSettle();
    await tester.enterText(secretField, amapKey);

    final submit = find.byKey(const ValueKey('mcp-form-submit'));
    await tester.ensureVisible(submit);
    await tester.pumpAndSettle();
    await tester.tap(submit);
    for (var i = 0; i < 10 && manager.servers.isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    await tester.pumpAndSettle();

    expect(manager.servers, hasLength(1));
    final saved = manager.servers.single;
    expect(saved.authMode, RemoteMcpAuthMode.queryParam);
    expect(saved.authQueryParamName, 'key');
    expect(seenUris, isNotEmpty);
    expect(seenUris.first.queryParameters['key'], amapKey);
    expect(find.textContaining(amapKey), findsNothing);
    expect(find.text('已连接'), findsWidgets);

    // Tapping configured Amap preset opens its detail page directly.
    await tester.ensureVisible(amapEntry);
    await tester.pumpAndSettle();
    await tester.tap(amapEntry);
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('remote-mcp-detail-status')),
      findsOneWidget,
    );
    expect(find.textContaining('查询参数 key（已安全隐藏）'), findsOneWidget);
    expect(find.textContaining(amapKey), findsNothing);

    // Opening edit form from detail never echoes the stored plaintext secret.
    final editButton = find.byKey(const ValueKey('remote-mcp-edit'));
    await tester.ensureVisible(editButton);
    await tester.pumpAndSettle();
    await tester.tap(editButton);
    await tester.pumpAndSettle();

    final editSecretField = tester.widget<TextFormField>(
      find.byKey(const ValueKey('mcp-form-secret')),
    );
    expect(editSecretField.controller?.text, isEmpty);
    expect(find.textContaining(amapKey), findsNothing);
  });
}

http.Client _stubMcpHttpClient(
  List<String> methods, {
  void Function(http.BaseRequest request)? onRequest,
}) {
  return MockClient.streaming((request, body) async {
    onRequest?.call(request);
    if (request.method == 'DELETE') {
      return http.StreamedResponse(const Stream.empty(), 204);
    }
    final payload =
        jsonDecode(await body.bytesToString()) as Map<String, dynamic>;
    final method = payload['method'] as String;
    methods.add(method);
    if (method == 'notifications/initialized') {
      return http.StreamedResponse(const Stream.empty(), 202);
    }
    final id = payload['id'] as int;
    if (method == 'initialize') {
      return http.StreamedResponse(
        Stream.value(utf8.encode(jsonEncode({
          'jsonrpc': '2.0',
          'id': id,
          'result': {
            'protocolVersion': '2025-03-26',
            'capabilities': {'tools': <String, Object?>{}},
          },
        }))),
        200,
        headers: const {
          'content-type': 'application/json',
          'mcp-session-id': 'ui-session',
        },
      );
    }
    if (method == 'tools/list') {
      return http.StreamedResponse(
        Stream.value(utf8.encode(jsonEncode({
          'jsonrpc': '2.0',
          'id': id,
          'result': {
            'tools': [
              {
                'name': 'search_docs',
                'title': 'Search Docs',
                'description': 'Searches documentation.',
                'inputSchema': {
                  'type': 'object',
                  'properties': {
                    'query': {'type': 'string'},
                  },
                  'required': ['query'],
                },
                'annotations': {'readOnlyHint': true},
              },
              {
                'name': 'create_note',
                'title': 'Create Note',
                'description': 'Creates a note in the workspace.',
                'inputSchema': {
                  'type': 'object',
                  'properties': {
                    'title': {'type': 'string'},
                  },
                  'required': ['title'],
                },
              },
            ],
          },
        }))),
        200,
        headers: const {'content-type': 'application/json'},
      );
    }
    return http.StreamedResponse(
      Stream.value(utf8.encode(jsonEncode({
        'jsonrpc': '2.0',
        'id': id,
        'result': <String, Object?>{},
      }))),
      200,
      headers: const {'content-type': 'application/json'},
    );
  });
}
