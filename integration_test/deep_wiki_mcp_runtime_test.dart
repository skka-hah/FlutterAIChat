import 'dart:async';
import 'dart:convert';

import 'package:ai_chat/models/tool/tool_invocation.dart';
import 'package:ai_chat/pages/skill_catalog_page.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/mcp/deep_wiki_connection.dart';
import 'package:ai_chat/services/mcp/deep_wiki_mcp_client.dart';
import 'package:ai_chat/services/skills/skill_installer_service.dart';
import 'package:ai_chat/services/tool_call_service.dart';
import 'package:ai_chat/services/tool_executor.dart';
import 'package:ai_chat/services/tool_policy_service.dart';
import 'package:ai_chat/storage/web_chat_storage.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/tools/core/tool_runtime_registry.dart';
import 'package:ai_chat/tools/handlers/deep_wiki_structure_tool_handler.dart';
import 'package:ai_chat/widgets/settings/deep_wiki_catalog_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _repositoryName = 'flutter/flutter';
const _repositorySource = 'https://deepwiki.com/flutter/flutter';
const _remoteTool = 'read_wiki_structure';
const _localTool = 'deepwiki_read_structure';
const _protocolVersion = '2025-03-26';
const _fakeTopics =
    'Mock Flutter pages\n- Repository Structure\n- Build System';
const _handshake = ['initialize', 'notifications/initialized', 'tools/list'];

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('mock DeepWiki discovery, bounded public read and revocation',
      (tester) async {
    final settings = await _isolatedSettings();
    final fixture = _DeepWikiProtocolFixture();
    final connection = DeepWikiConnection(
      settings: settings,
      createClient: () => DeepWikiMcpClient(client: fixture.createClient()),
    );
    addTearDown(connection.close);
    final catalog = find.byType(SkillCatalogPage);
    final status = find.byKey(const ValueKey('deep-wiki-connection-status'));
    final connect = find.byKey(const ValueKey('deep-wiki-connect'));
    final disconnect = find.byKey(const ValueKey('deep-wiki-disconnect'));
    final mcpTab = find.byKey(const ValueKey('skill-catalog-tab-mcp'));
    final skillsTab = find.byKey(const ValueKey('skill-catalog-tab-skills'));
    final deepWiki = find.byKey(const ValueKey('deep-wiki-entry'));
    final detail = find.byKey(const ValueKey('deep-wiki-catalog-detail'));

    Future<void> tap(Finder finder) async {
      await tester.ensureVisible(finder);
      expect(finder.hitTestable(), findsOneWidget);
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: TextButton(
              onPressed: () => Navigator.of(context).push<void>(
                MaterialPageRoute<void>(
                  builder: (_) => SkillCatalogPage(
                    loadState: (_) async => BundledSkillInstallState.available,
                    onInstall: (_) async =>
                        fail('Unexpected Skill installation'),
                    mcpPanel: DeepWikiCatalogPanel(
                      loadConnected: connection.isConnected,
                      onConnect: connection.connect,
                      onDisconnect: connection.disconnect,
                    ),
                  ),
                ),
              ),
              child: const Text('打开组件目录'),
            ),
          ),
        ),
      ),
    ));

    await tap(find.text('打开组件目录'));
    expect(catalog, findsOneWidget);
    expect(find.text('资料提纲'), findsOneWidget);
    await tap(mcpTab);
    expect(find.byType(DeepWikiCatalogPanel), findsOneWidget);
    expect(fixture.actions, isEmpty);
    await tap(deepWiki);
    expect(detail, findsOneWidget);
    expect(tester.widget<Text>(status).data, '未连接');
    expect(fixture.actions, isEmpty);

    fixture.malformedToolSchema = true;
    await tap(connect);
    expect(tester.widget<Text>(status).data, '未连接');
    expect(await connection.isConnected(), isFalse);
    expect(fixture.actions, _handshake);
    fixture.malformedToolSchema = false;
    await tap(connect);
    expect(tester.widget<Text>(status).data, '已连接');
    expect(await connection.isConnected(), isTrue);
    expect(fixture.actions, [..._handshake, ..._handshake]);
    final tool = _toolCallService(connection, settings);

    fixture.publicRepository = false;
    final privateResult = await _request(tool);
    expect(privateResult.toolResult?.status, ToolExecutionStatus.failure);
    expect(privateResult.toolResult?.errorMessage,
        'deepwiki_repository_unavailable');
    expect(
        fixture.actions, [..._handshake, ..._handshake, 'public_repository']);

    fixture.publicRepository = true;
    final response = await _request(tool);
    expect(response.toolResult?.status, ToolExecutionStatus.success);
    expect(response.toolResult?.data['sourceUrl'], _repositorySource);
    expect(response.toolResult?.data['content'], _fakeTopics);
    expect(fixture.actions, [
      ..._handshake,
      ..._handshake,
      'public_repository',
      'public_repository',
      ..._handshake,
      'tools/call',
    ]);

    final lateResponse = Completer<void>();
    addTearDown(() {
      if (!lateResponse.isCompleted) lateResponse.complete();
    });
    fixture.holdCall = lateResponse;
    final inFlight = _request(tool);
    await fixture.callHeld.future.timeout(const Duration(seconds: 5));
    await tap(disconnect);
    expect(tester.widget<Text>(status).data, '未连接');
    expect(await connection.isConnected(), isFalse);
    final actionsBeforeRetry = List<String>.of(fixture.actions);
    final blocked = await _request(tool);
    expect(blocked.toolResult?.status, ToolExecutionStatus.failure);
    expect(blocked.toolResult?.errorMessage, 'tool_blocked');
    expect(fixture.actions, actionsBeforeRetry);

    await tap(connect);
    expect(tester.widget<Text>(status).data, '已连接');
    expect(fixture.actions, [...actionsBeforeRetry, ..._handshake]);
    fixture.holdCall = null;
    lateResponse.complete();
    final revoked = await inFlight.timeout(const Duration(seconds: 5));
    expect(revoked.toolResult?.status, ToolExecutionStatus.failure);
    expect(revoked.toolResult?.errorMessage, 'deepwiki_revoked');
    expect(fixture.actions, [...actionsBeforeRetry, ..._handshake]);
    final stale = await _request(tool);
    expect(stale.toolResult?.errorMessage, 'tool_blocked');
    expect(fixture.actions, [...actionsBeforeRetry, ..._handshake]);
    final fresh = await _request(_toolCallService(connection, settings));
    expect(fresh.toolResult?.status, ToolExecutionStatus.success);
    await tap(disconnect);
    final actionsAfterDisconnect = List<String>.of(fixture.actions);

    await tap(find.byTooltip('返回').hitTestable());
    expect(deepWiki, findsOneWidget);
    expect(detail, findsNothing);
    await tap(skillsTab);
    expect(find.text('资料提纲'), findsOneWidget);
    await tap(mcpTab);
    await tap(deepWiki);
    expect(tester.widget<Text>(status).data, '未连接');
    expect(fixture.actions, actionsAfterDisconnect);
    (binding.reportData ??= {})['deepWikiMock'] = {'status': 'passed'};
    debugPrint('DEEPWIKI_MOCK status=passed');
  });

  testWidgets('live DeepWiki looks up the public Flutter repository',
      (tester) async {
    final settings = await _isolatedSettings();
    final connection = DeepWikiConnection(settings: settings);
    addTearDown(connection.close);
    final report = binding.reportData ??= {};
    const unavailableCodes = {
      'deepwiki_remote_error',
      'deepwiki_timeout',
      'deepwiki_repository_unavailable',
    };

    void reportUnavailable(String stage, String code) {
      report['deepWikiLive'] = {
        'status': 'unverified',
        'stage': stage,
        'error': code
      };
      debugPrint('DEEPWIKI_LIVE status=unverified stage=$stage error=$code');
      markTestSkipped('No live DeepWiki evidence at $stage ($code)');
    }

    try {
      await connection.connect();
    } on DeepWikiMcpException catch (error) {
      if (!unavailableCodes.contains(error.code)) rethrow;
      reportUnavailable('connect', error.code);
      return;
    }
    final execution = await _request(_toolCallService(connection, settings));
    final result = execution.toolResult!;
    if (result.status == ToolExecutionStatus.failure &&
        unavailableCodes.contains(result.errorMessage)) {
      reportUnavailable('read', result.errorMessage!);
      return;
    }
    expect(result.status, ToolExecutionStatus.success,
        reason: result.errorMessage);
    expect(result.data['sourceUrl'], _repositorySource);
    final content = result.data['content'] as String;
    expect(content, contains(_repositoryName));
    final topics = const LineSplitter()
        .convert(content)
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .skip(1);
    expect(topics, isNotEmpty);
    final firstTopic = String.fromCharCodes(topics.first.runes.take(96));
    report['deepWikiLive'] = {
      'status': 'passed',
      'source': _repositorySource,
      'topics': topics.length,
      'firstTopic': firstTopic,
    };
    debugPrint(
        'DEEPWIKI_LIVE status=passed source=$_repositorySource topics=${topics.length} first_topic=$firstTopic');
  });
}

Future<AppSettingsRepository> _isolatedSettings() async {
  SharedPreferences.setMockInitialValues({});
  return AppSettingsRepository(
    await SharedPreferences.getInstance(),
    localDefaultsLoader: () async => null,
  );
}

ToolCallService _toolCallService(
    DeepWikiConnection connection, AppSettingsRepository settings) {
  final handler = DeepWikiStructureToolHandler(connection: connection);
  return ToolCallService(
    runtimeRegistry: ToolRuntimeRegistry(handlers: [handler]),
    toolExecutor: ToolExecutor(chatStorage: WebChatStorage.inMemory()),
    toolPolicyService: ToolPolicyService(
      repository: settings,
      isDeepWikiAvailable: handler.isAvailable,
    ),
  );
}

Future<ToolPreparationResult> _request(ToolCallService tool) =>
    tool.executeToolInvocation(
      groupId: 1,
      invocation: const ToolInvocation(
        toolName: _localTool,
        arguments: {'repository': _repositoryName},
        status: ToolInvocationStatus.running,
        summary: '查询 Flutter 文档目录',
        requiresConfirmation: false,
      ),
    );

class _DeepWikiProtocolFixture {
  final actions = <String>[];
  bool malformedToolSchema = false;
  bool publicRepository = true;
  Completer<void>? holdCall;
  final callHeld = Completer<void>();

  http.Client createClient() => MockClient((request) async {
        expect(request.url.scheme, 'https');
        expect(request.headers['authorization'], isNull);
        if (request.url.host == 'api.github.com') {
          expect(request.method, 'GET');
          expect(request.url.path, '/repos/$_repositoryName');
          actions.add('public_repository');
          return _json({
            'full_name': _repositoryName,
            'private': !publicRepository,
            'visibility': publicRepository ? 'public' : 'private',
            'html_url': 'https://github.com/$_repositoryName',
          });
        }

        expect(request.url, Uri.parse('https://mcp.deepwiki.com/mcp'));
        expect(request.method, 'POST');
        expect(request.headers['accept'], contains('application/json'));
        expect(request.headers['accept'], contains('text/event-stream'));
        final message = jsonDecode(request.body) as Map<String, dynamic>;
        expect(message['jsonrpc'], '2.0');
        final method = message['method'] as String;
        final id = message['id'];
        actions.add(method);
        if (method != 'initialize') {
          expect(request.headers['mcp-protocol-version'], _protocolVersion);
        }
        switch (method) {
          case 'initialize':
            expect(message['params'], contains('protocolVersion'));
            return _event(id, {
              'protocolVersion': _protocolVersion,
              'capabilities': {'tools': <String, dynamic>{}},
              'serverInfo': {'name': 'DeepWiki', 'version': 'fixture'},
            });
          case 'notifications/initialized':
            expect(id, isNull);
            return http.Response('', 202);
          case 'tools/list':
            return _rpc(id, {
              'tools': [
                {
                  'name': _remoteTool,
                  'inputSchema': {
                    'type': 'object',
                    'properties': {
                      'repoName': {
                        'type': malformedToolSchema ? 'array' : 'string',
                      },
                    },
                    'required': ['repoName'],
                    'additionalProperties': false,
                  },
                },
                {
                  'name': 'ask_wiki_question',
                  'inputSchema': {'type': 'object'},
                },
              ],
            });
          case 'tools/call':
            expect(message['params'], {
              'name': _remoteTool,
              'arguments': {'repoName': _repositoryName},
            });
            if (holdCall case final gate?) {
              callHeld.complete();
              await gate.future;
            }
            return _event(id, {
              'content': [
                {'type': 'text', 'text': _fakeTopics},
              ],
              'isError': false,
              'structuredContent': {'result': _fakeTopics},
            });
          default:
            fail('Unexpected fixture request method $method');
        }
      });

  http.Response _json(Map<String, dynamic> body) => http.Response(
        jsonEncode(body),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );

  http.Response _rpc(Object? id, Map<String, dynamic> result) =>
      _json({'jsonrpc': '2.0', 'id': id, 'result': result});

  http.Response _event(Object? id, Map<String, dynamic> result) =>
      http.Response(
        'event: message\r\ndata: ${jsonEncode({
              'jsonrpc': '2.0',
              'id': id,
              'result': result
            })}\r\n\r\n',
        200,
        headers: {'content-type': 'text/event-stream; charset=utf-8'},
      );
}
